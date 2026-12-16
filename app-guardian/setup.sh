#!/data/data/com.termux/files/usr/bin/bash
# One-time setup: installs tools, and (optionally) auto-starts the watcher at boot.
# Usage: bash setup.sh <package-to-watch> [bank.package another.bank ...]
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
DIR="$HOME/.app-guardian"
PKG="${1:-}"; shift || true

pkg install -y android-tools termux-api >/dev/null
mkdir -p "$DIR"
for b in "$@"; do grep -qxF "$b" "$DIR/banking_apps.txt" 2>/dev/null || echo "$b" >> "$DIR/banking_apps.txt"; done
ln -sf "$HERE/guardian.sh" "$PREFIX/bin/guardian"
chmod +x "$HERE/guardian.sh"
echo "Installed. Command: guardian"

if [ -n "$PKG" ]; then
  mkdir -p "$HOME/.termux/boot"
  cat > "$HOME/.termux/boot/app-guardian.sh" <<BOOT
#!/data/data/com.termux/files/usr/bin/bash
termux-wake-lock
sleep 45   # give Wi-Fi and wireless debugging time to come up
nohup "$HERE/guardian.sh" watch "$PKG" 30 >> "$DIR/watch.out" 2>&1 &
BOOT
  chmod +x "$HOME/.termux/boot/app-guardian.sh"
  echo "Boot autostart set for $PKG (needs the Termux:Boot app, opened once)."
fi
