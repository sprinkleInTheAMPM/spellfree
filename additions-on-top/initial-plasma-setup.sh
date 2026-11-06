#!/usr/bin/env bash
# Debian 13 + KDE Plasma 6 post-install tweaks:
#  - AC & Battery power profiles: never sleep, dim, turn off screen or lock (Low Battery untouched)
#  - Screen locker: never auto-lock
#  - Taskbar: remove all pinned apps
#  - Start menu (Kickoff): remove all Favorites
#  - Night Light: always on
#
# Run as your NORMAL user, from inside a logged-in Plasma session:
#   chmod +x plasma-setup.sh && ./plasma-setup.sh

set -euo pipefail

NIGHT_TEMP=4500   # Night Light color temperature in Kelvin (lower = warmer)

# ---------- sanity checks ----------
if [[ $EUID -eq 0 ]]; then
  echo "Run this as your normal user, not root/sudo."; exit 1
fi
if [[ "${XDG_CURRENT_DESKTOP:-}" != *KDE* ]]; then
  echo "This script is for KDE Plasma (detected: ${XDG_CURRENT_DESKTOP:-unknown})."; exit 1
fi
command -v kwriteconfig6 >/dev/null || { echo "kwriteconfig6 not found."; exit 1; }
if ! command -v sqlite3 >/dev/null; then
  echo "==> Installing sqlite3 (needed to clear start menu favorites)"
  sudo apt-get update && sudo apt-get install -y sqlite3
fi

KW=kwriteconfig6

dbus_call() {  # dest path method [args...]
  dbus-send --session --type=method_call --dest="$1" "$2" "$3" "${@:4}" 2>/dev/null || true
}

# ---------- 1. Power management (AC + Battery only) ----------
echo "==> Power: AC and Battery profiles -> stay fully on"
for profile in AC Battery; do
  $KW --file powerdevilrc --group "$profile" --group SuspendAndShutdown --key AutoSuspendAction 0
  $KW --file powerdevilrc --group "$profile" --group Display --key DimDisplayWhenIdle false
  $KW --file powerdevilrc --group "$profile" --group Display --key TurnOffDisplayWhenIdle false
  $KW --file powerdevilrc --group "$profile" --group Display --key LockBeforeTurnOffDisplay false
  # Optional: also ignore closing the laptop lid (0 = do nothing). Uncomment if wanted.
  # $KW --file powerdevilrc --group "$profile" --group SuspendAndShutdown --key LidAction 0
done

# ---------- 2. Screen locking ----------
echo "==> Screen locker: never auto-lock"
$KW --file kscreenlockerrc --group Daemon --key Autolock false
$KW --file kscreenlockerrc --group Daemon --key LockOnResume false

# ---------- 3. Night Light always on ----------
echo "==> Night Light: always on (${NIGHT_TEMP}K)"
$KW --file kwinrc --group NightColor --key Active true
$KW --file kwinrc --group NightColor --key Mode Constant
$KW --file kwinrc --group NightColor --key NightTemperature "$NIGHT_TEMP"

# ---------- 4. Start menu favorites ----------
echo "==> Start menu: removing all Favorites"
DB="$HOME/.local/share/kactivitymanagerd/resources/database"
systemctl --user stop plasma-plasmashell.service || true
systemctl --user stop plasma-kactivitymanagerd.service || true
if [[ -f "$DB" ]]; then
  sqlite3 "$DB" "DELETE FROM ResourceLink WHERE initiatingAgent LIKE 'org.kde.plasma.favorites%';"
fi
systemctl --user start plasma-kactivitymanagerd.service || true
systemctl --user start plasma-plasmashell.service || true

# wait for plasmashell to come back
for _ in {1..30}; do
  if dbus-send --session --print-reply --dest=org.freedesktop.DBus / \
       org.freedesktop.DBus.NameHasOwner string:org.kde.plasmashell 2>/dev/null | grep -q true; then
    break
  fi
  sleep 1
done
sleep 3

# ---------- 5. Taskbar pinned apps ----------
echo "==> Taskbar: removing all pinned apps"
JS='
panels().forEach(function (p) {
  p.widgets().forEach(function (w) {
    if (w.type === "org.kde.plasma.icontasks" || w.type === "org.kde.plasma.taskmanager") {
      w.currentConfigGroup = ["General"];
      w.writeConfig("launchers", []);
      w.reloadConfig();
    }
  });
});'
dbus_call org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "string:$JS"

# ---------- apply live where possible ----------
dbus_call org.kde.KWin /KWin org.kde.KWin.reconfigure
dbus_call org.kde.Solid.PowerManagement /org/kde/Solid/PowerManagement org.kde.Solid.PowerManagement.refreshStatus

echo
echo "Done. Log out and back in to make sure every setting is fully applied."
