# app-guardian — watch an app you only half-trust (Termux, no root)

## Why it needs "Wireless debugging"
Android sandboxes every app, Termux included. A plain Termux script **cannot**
see what other apps are doing. But Android's own *Wireless debugging* (ADB)
can, and Termux can connect to it on the phone itself. Through it this script
reads what Android already records about the app:

| Check | Why it matters for your bank |
|---|---|
| Accessibility service ON | #1 way banking trojans work: reads the screen, types, taps "confirm" |
| Notification access | Reads OTP codes and bank alerts |
| Current keyboard | Sees every password you type |
| Device admin / default SMS app | Locks you out / reads all SMS |
| Overlay over your bank app | Fake login screen on top of the real one |
| App-ops history | When it *actually* used SMS, clipboard, camera, mic, screen capture, location… |
| Activity while bank app is open | The strongest warning sign |
| Changes since baseline | New permissions, update, different installer/signature |

## Setup (once, about 5 minutes)
1. Install **Termux**, **Termux:API** and **Termux:Boot** from F-Droid (not Play Store; all three from the same source).
2. Settings → About phone → tap *Build number* 7× → Developer options → turn on **Wireless debugging** (Android 11+; needs Wi-Fi).
3. Pair Termux with it (split screen: Settings on one half, Termux on the other):
   tap *Pair device with pairing code*, then in Termux:
   ```bash
   pkg install android-tools
   adb pair localhost:PAIR_PORT PAIR_CODE     # numbers shown in that dialog
   ```
4. Get this folder onto the phone and run setup:
   ```bash
   pkg install git && git clone -b ccr-3c3bb0ed-eqr3qr https://github.com/jw5295612-cloud/my-code && cd my-code/app-guardian
   # (private repo: git asks for your GitHub username + a personal access token)
   bash guardian.sh connect
   bash guardian.sh find  partofappname       # get the exact package name
   ```
5. Install, list your bank apps, and turn on auto-start:
   ```bash
   bash setup.sh com.the.app.you.watch com.your.bank com.your.otherbank
   ```

## Daily use
```bash
guardian scan     com.the.app      # full report now
guardian baseline com.the.app      # save today's state as "known good"
guardian watch    com.the.app 30   # check every 30 s, phone notification on risk
```
Log: `~/.app-guardian/guardian.log`. Bank list: `~/.app-guardian/banking_apps.txt`.

## Limits — read this
- **Wireless debugging turns off when Wi-Fi drops or after reboot** on many phones. When it's off, the watcher waits and retries; you'll need to switch it back on. If the port can't be auto-found, put it in `~/.app-guardian/port`.
- It sees what Android *records*. It cannot read the app's network traffic or what it sends. Apps can also hide behaviour inside permissions you already granted.
- It's a warning system, not antivirus. Keep Google Play Protect on.

## If it reports RISK
1. Settings → Accessibility → turn the app **off**. Same for Notification access, Device admin apps, Display over other apps, and SMS permission.
2. If you don't truly need the app: uninstall it.
3. If you saw RISK while a bank app was open: change bank password/PIN from another device and call your bank.
