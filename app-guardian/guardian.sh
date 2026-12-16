#!/data/data/com.termux/files/usr/bin/bash
# app-guardian: watch one app you only partly trust, from Termux.
#
# Termux on its own cannot see other apps (Android's sandbox blocks it).
# So this script talks to your phone through ADB over "Wireless debugging",
# which gives it the same view as a USB-connected computer: permissions,
# app-ops access history, accessibility services, overlays, foreground app.
# No root needed.
#
# Usage:
#   guardian.sh connect                 # find + connect wireless debugging
#   guardian.sh scan     <package>      # one full audit, prints a report
#   guardian.sh baseline <package>      # save "known good" state
#   guardian.sh watch    <package> [s]  # loop forever, alert on risk (default 30 s)
#   guardian.sh find     <word>         # find a package name by keyword
set -u

DIR="${GUARDIAN_HOME:-$HOME/.app-guardian}"
BANKS_FILE="$DIR/banking_apps.txt"   # one package per line, your bank apps
LOG="$DIR/guardian.log"
mkdir -p "$DIR"
touch "$BANKS_FILE"

# App-ops that matter for stealing money or data.
SENSITIVE_OPS="CAMERA RECORD_AUDIO READ_CLIPBOARD WRITE_CLIPBOARD READ_SMS RECEIVE_SMS SEND_SMS \
RECEIVE_MMS READ_ICC_SMS READ_CONTACTS READ_CALL_LOG READ_PHONE_STATE READ_PHONE_NUMBERS \
FINE_LOCATION COARSE_LOCATION PROJECT_MEDIA SYSTEM_ALERT_WINDOW GET_ACCOUNTS GET_USAGE_STATS \
READ_EXTERNAL_STORAGE MANAGE_EXTERNAL_STORAGE READ_MEDIA_IMAGES REQUEST_INSTALL_PACKAGES \
WRITE_SETTINGS ACCESS_NOTIFICATIONS ACCESS_ACCESSIBILITY CALL_PHONE PROCESS_OUTGOING_CALLS"

# Permissions that are a red flag in a non-banking, non-system app.
DANGER_PERMS="BIND_ACCESSIBILITY_SERVICE SYSTEM_ALERT_WINDOW READ_SMS RECEIVE_SMS SEND_SMS \
BIND_NOTIFICATION_LISTENER_SERVICE BIND_DEVICE_ADMIN REQUEST_INSTALL_PACKAGES QUERY_ALL_PACKAGES \
READ_CALL_LOG CALL_PHONE RECORD_AUDIO CAMERA READ_CONTACTS GET_ACCOUNTS PACKAGE_USAGE_STATS \
MANAGE_EXTERNAL_STORAGE BIND_INPUT_METHOD FOREGROUND_SERVICE_MEDIA_PROJECTION \
RECEIVE_BOOT_COMPLETED REQUEST_IGNORE_BATTERY_OPTIMIZATIONS WRITE_SECURE_SETTINGS"

C_RED=$'\e[31m'; C_YEL=$'\e[33m'; C_GRN=$'\e[32m'; C_DIM=$'\e[2m'; C_OFF=$'\e[0m'
ALERTS=()

say()   { printf '%s\n' "$*"; }
ok()    { printf '%s[ ok ]%s %s\n' "$C_GRN" "$C_OFF" "$*"; }
warn()  { printf '%s[warn]%s %s\n' "$C_YEL" "$C_OFF" "$*"; ALERTS+=("WARN: $*"); }
bad()   { printf '%s[RISK]%s %s\n' "$C_RED" "$C_OFF" "$*"; ALERTS+=("RISK: $*"); }
info()  { printf '%s       %s%s\n' "$C_DIM" "$*" "$C_OFF"; }
stamp() { date '+%Y-%m-%d %H:%M:%S'; }
die()   { printf '%s\n' "$*" >&2; exit 1; }

ADB=(adb)
[ -n "${ADB_SERIAL:-}" ] && ADB=(adb -s "$ADB_SERIAL")
sh_()   { "${ADB[@]}" shell "$@" 2>/dev/null | tr -d '\r'; }

notify() {  # title, text
  local title="$1" text="$2"
  printf '%s %s | %s\n' "$(stamp)" "$title" "$text" >> "$LOG"
  if command -v termux-notification >/dev/null 2>&1; then
    termux-notification --id "guardian-$RANDOM" --title "$title" --content "$text" \
      --priority high --vibrate 300,150,300 >/dev/null 2>&1 &
  fi
}

# ---------------------------------------------------------------- connection
device_ready() { "${ADB[@]}" get-state 2>/dev/null | grep -q '^device$'; }

connect() {
  command -v adb >/dev/null || die "adb missing. Run: pkg install android-tools"
  device_ready && { ok "ADB already connected"; return 0; }
  "${ADB[@]}" start-server >/dev/null 2>&1
  # Wireless debugging advertises its (changing) port over mDNS.
  local target
  for _ in 1 2 3; do
    target=$(adb mdns services 2>/dev/null | awk '/_adb-tls-connect/ {print $NF}' | head -n1)
    [ -n "$target" ] && break
    sleep 2
  done
  if [ -n "$target" ]; then
    adb connect "$target" >/dev/null 2>&1
    ADB_SERIAL="$target"; ADB=(adb -s "$target")
  else
    # Fallback: user put the port in a file (Settings > Wireless debugging shows it).
    [ -f "$DIR/port" ] && adb connect "localhost:$(cat "$DIR/port")" >/dev/null 2>&1
  fi
  device_ready && { ok "Connected via wireless debugging"; return 0; }
  die "Could not reach ADB. Turn on Developer options > Wireless debugging (see README).
If it is on, write its port to $DIR/port, e.g.:  echo 37123 > $DIR/port"
}

# ---------------------------------------------------------------- helpers
pkg_installed() { sh_ pm list packages | grep -qx "package:$1"; }

# Convert Android durations like +1d2h3m4s567ms / -5m10s123ms to seconds.
to_secs() {
  awk -v s="$1" 'BEGIN{
    gsub(/[+-]/,"",s); t=0
    while (match(s,/^[0-9]+(ms|d|h|m|s)/)) {
      tok=substr(s,1,RLENGTH); s=substr(s,RLENGTH+1)
      n=tok+0; u=tok; gsub(/[0-9]/,"",u)
      if(u=="d")t+=n*86400; else if(u=="h")t+=n*3600; else if(u=="m")t+=n*60; else if(u=="s")t+=n
    }
    print t }'
}

# Print "OP<TAB>mode<TAB>seconds_since_last_access" for each op (-1 = never/unknown).
appops_table() {
  sh_ appops get "$1" | awk '
    function flush(){ if(op!="") printf "%s\t%s\t%s\n", op, mode, (age==""?"-1":age) }
    /^[A-Z_]+: / {
      flush(); op=$1; sub(/:$/,"",op); mode=$2; sub(/;$/,"",mode); age=""
      if (match($0,/time=\+[0-9dhms]+/)) age=substr($0,RSTART+6,RLENGTH-6)
      next }
    /Access:/ && age=="" { if (match($0,/\(-[0-9dhms]+\)/)) age=substr($0,RSTART+2,RLENGTH-3) }
    END{ flush() }' |
  while IFS=$'\t' read -r op mode age; do
    if [ "$age" = "-1" ]; then printf '%s\t%s\t-1\n' "$op" "$mode"
    else printf '%s\t%s\t%s\n' "$op" "$mode" "$(to_secs "$age")"; fi
  done
}

human() { local s=$1; ((s<60)) && { echo "${s}s ago"; return; }
  ((s<3600)) && { echo "$((s/60))m ago"; return; }
  ((s<86400)) && { echo "$((s/3600))h ago"; return; }; echo "$((s/86400))d ago"; }

foreground_pkg() {
  sh_ dumpsys activity activities |
    grep -m1 -E 'topResumedActivity|mResumedActivity|ResumedActivity:' |
    grep -oE '[a-zA-Z0-9_.]+/' | head -n1 | tr -d '/'
}

is_bank() { [ -n "$1" ] && grep -qxF "$1" "$BANKS_FILE"; }

overlay_windows() {  # windows the app is drawing on top of others
  sh_ dumpsys window windows | awk -v p="$1" '
    /Window #[0-9]+ Window\{/ { cur=$0 }
    index($0,"package="p) || index(cur,p"/") || index(cur," "p"}") { if (cur!="") hit[cur]=1 }
    /ty=APPLICATION_OVERLAY|TYPE_APPLICATION_OVERLAY|ty=SYSTEM_ALERT|ty=PHONE/ { if (cur in hit || index(cur,p)) print cur }' |
    sort -u
}

# ---------------------------------------------------------------- snapshot
# Stable facts about the app, used for baseline diffs.
snapshot() {
  local p="$1" dp
  dp=$(sh_ dumpsys package "$p")
  echo "version=$(grep -m1 -oE 'versionName=[^ ]+' <<<"$dp" | cut -d= -f2)"
  echo "lastUpdate=$(grep -m1 -oE 'lastUpdateTime=.*' <<<"$dp" | cut -d= -f2)"
  echo "installer=$(sh_ pm list packages -i "$p" | grep -m1 "package:$p " | sed 's/.*installer=//')"
  echo "signature=$(grep -m1 -oE 'signatures=.*|PackageSignatures\{[^}]*\}' <<<"$dp" | head -n1)"
  grep -E 'android.permission.[A-Z_]+: granted=true' <<<"$dp" |
    sed -E 's/^ *//; s/: granted=true.*//' | sort -u | sed 's/^/perm=/'
  appops_table "$p" | awk -F'\t' '{print "op="$1":"$2}' | sort -u
  local s
  s=$(sh_ settings get secure enabled_accessibility_services); [[ "$s" == *"$p/"* ]] && echo "accessibility=ON"
  s=$(sh_ settings get secure enabled_notification_listeners); [[ "$s" == *"$p/"* ]] && echo "notification_listener=ON"
  s=$(sh_ settings get secure enabled_input_methods);          [[ "$s" == *"$p/"* ]] && echo "keyboard=ENABLED"
  s=$(sh_ settings get secure sms_default_application);        [ "$s" = "$p" ] && echo "default_sms=YES"
  sh_ dumpsys device_policy | grep -q "$p" && echo "device_admin=YES"
}

# ---------------------------------------------------------------- scan
scan() {
  local p="$1" quiet="${2:-}"
  ALERTS=()
  pkg_installed "$p" || die "Package $p is not installed. Try: guardian.sh find <word>"
  [ -z "$quiet" ] && say "=== app-guardian scan of $p  ($(stamp)) ==="

  # 1. Accessibility = can read your screen, type for you, click "Confirm transfer".
  local acc; acc=$(sh_ settings get secure enabled_accessibility_services)
  if [[ "$acc" == *"$p/"* ]]; then bad "Accessibility service is ON. It can read every screen (incl. bank PINs/OTPs) and tap for you."
  else ok "No accessibility service enabled"; fi
  # Any other unknown accessibility services?
  tr ':' '\n' <<<"$acc" | grep -v '^null$' | grep -v "^$p/" | grep . | while read -r svc; do
    info "other accessibility service on: $svc"; done

  # 2. Notification listener = reads OTP / bank SMS notifications.
  local nl; nl=$(sh_ settings get secure enabled_notification_listeners)
  [[ "$nl" == *"$p/"* ]] && bad "Notification access is ON. It can read OTP codes and bank alerts." || ok "No notification access"

  # 3. Keyboard = keylogger risk.
  local ime cur_ime; ime=$(sh_ settings get secure enabled_input_methods); cur_ime=$(sh_ settings get secure default_input_method)
  [[ "$cur_ime" == "$p/"* ]] && bad "It is your CURRENT keyboard. It sees everything you type, including passwords."
  [[ "$ime" == *"$p/"* && "$cur_ime" != "$p/"* ]] && warn "It is installed as an enabled keyboard (not current)."

  # 4. Device admin = hard to uninstall, can lock/wipe.
  sh_ dumpsys device_policy | grep -q "$p" && bad "It is a device administrator (can lock phone / resist uninstall)." || ok "Not a device admin"

  # 5. Default SMS app = full SMS / OTP access.
  [ "$(sh_ settings get secure sms_default_application)" = "$p" ] && bad "It is your default SMS app (reads all OTP SMS)."

  # 6. Granted dangerous permissions.
  local dp granted; dp=$(sh_ dumpsys package "$p")
  granted=$(grep -E 'android.permission.[A-Z_]+: granted=true' <<<"$dp" | sed -E 's/^ *android.permission.//; s/: granted=true.*//' | sort -u)
  local hits=() perm
  for perm in $DANGER_PERMS; do grep -qx "$perm" <<<"$granted" && hits+=("$perm"); done
  if ((${#hits[@]})); then warn "Risky permissions granted: ${hits[*]}"; else ok "No high-risk permissions granted"; fi

  # 7. Install source (sideloaded apps are higher risk).
  local inst; inst=$(sh_ pm list packages -i "$p" | grep -m1 "package:$p " | sed 's/.*installer=//')
  case "$inst" in
    com.android.vending) ok "Installed from Google Play" ;;
    null|"") warn "Sideloaded (no store installer recorded)" ;;
    *) info "Installer: $inst" ;;
  esac

  # 8. App-ops: what it ACTUALLY used, and when.
  local window="${WATCH_WINDOW:-3600}" op mode age used=0
  while IFS=$'\t' read -r op mode age; do
    [[ " $SENSITIVE_OPS " == *" $op "* ]] || continue
    [ "$age" = "-1" ] && continue
    ((used++))
    if ((age <= window)); then warn "Used $op $(human "$age") (mode: $mode)"
    else [ -z "$quiet" ] && info "used $op $(human "$age")"; fi
  done < <(appops_table "$p")
  ((used == 0)) && ok "No recorded use of sensitive app-ops"

  # 9. Is it running in the background, and is it drawing over other apps?
  local pid fg ov
  pid=$(sh_ pidof "$p")
  fg=$(foreground_pkg)
  if [ -n "$pid" ]; then
    local svcs; svcs=$(sh_ dumpsys activity services "$p" | grep -c 'ServiceRecord{')
    [ "$fg" != "$p" ] && info "Running in background (pid $pid, $svcs service(s))" || info "Running in foreground (pid $pid)"
  else ok "Not running right now"; fi
  ov=$(overlay_windows "$p")
  if [ -n "$ov" ]; then
    if is_bank "$fg"; then bad "Drawing an OVERLAY on top of your banking app $fg! Possible fake login screen."
    else warn "Has an overlay window on screen"; fi
  fi

  # 10. Activity while a bank app is open (the key signal).
  if is_bank "$fg" && [ -n "$pid" ]; then
    while IFS=$'\t' read -r op mode age; do
      [[ " $SENSITIVE_OPS " == *" $op "* ]] || continue
      [ "$age" != "-1" ] && ((age <= 120)) && bad "Used $op $(human "$age") while bank app $fg is open"
    done < <(appops_table "$p")
  fi

  # 11. Changes since baseline.
  local base="$DIR/baseline-$p.txt"
  if [ -f "$base" ]; then
    local d; d=$(diff <(sort "$base") <(snapshot "$p" | sort) | grep -E '^[<>]')
    if [ -n "$d" ]; then
      warn "Changed since your baseline:"
      sed -e 's/^>/   added:  /' -e 's/^</   removed:/' <<<"$d"
    else ok "Matches baseline"; fi
  else info "No baseline yet. Run: guardian.sh baseline $p"; fi

  [ -z "$quiet" ] && { say "---"; say "${#ALERTS[@]} finding(s). Log: $LOG"; }
  printf '%s scan %s: %d finding(s)\n' "$(stamp)" "$p" "${#ALERTS[@]}" >> "$LOG"
}

# ---------------------------------------------------------------- watch
watch_loop() {
  local p="$1" every="${2:-30}"
  command -v termux-wake-lock >/dev/null && termux-wake-lock
  say "Watching $p every ${every}s. Ctrl+C to stop. Alerts go to notifications + $LOG"
  declare -A seen=()
  WATCH_WINDOW=$((every * 2))
  while true; do
    if ! device_ready; then connect >/dev/null 2>&1 || { sleep 60; continue; }; fi
    scan "$p" quiet >/dev/null
    local a key
    for a in "${ALERTS[@]}"; do
      key=$(sed -E 's/[0-9]+[smhd] ago//' <<<"$a")   # don't re-alert the same thing every loop
      [ -n "${seen[$key]:-}" ] && continue
      seen[$key]=1
      notify "app-guardian: $p" "$a"
      printf '%s %s\n' "$(stamp)" "$a"
    done
    # Forget old alerts every hour so a repeat later is reported again.
    (( $(date +%s) % 3600 < every )) && seen=()
    sleep "$every"
  done
}

# ---------------------------------------------------------------- main
cmd="${1:-}"; arg="${2:-}"
case "$cmd" in
  connect)  connect ;;
  find)     [ -n "$arg" ] || die "usage: guardian.sh find <word>"; connect >/dev/null; sh_ pm list packages | sed 's/package://' | grep -i "$arg" ;;
  scan)     [ -n "$arg" ] || die "usage: guardian.sh scan <package>"; connect >/dev/null; scan "$arg" ;;
  baseline) [ -n "$arg" ] || die "usage: guardian.sh baseline <package>"; connect >/dev/null
            snapshot "$arg" > "$DIR/baseline-$arg.txt"; ok "Baseline saved: $DIR/baseline-$arg.txt" ;;
  watch)    [ -n "$arg" ] || die "usage: guardian.sh watch <package> [seconds]"; connect >/dev/null; watch_loop "$arg" "${3:-30}" ;;
  *) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//' ;;
esac
