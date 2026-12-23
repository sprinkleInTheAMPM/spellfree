#!/usr/bin/env bash
# system-tweaks.sh: root. Small system-wide settings.
#
# Env:
#   USB_WRITER=1    let the desktop user write images to removable drives
#                   without admin (so an install USB can still be made after
#                   sudo is gone). Internal disks use a separate polkit action
#                   (open-device-system) and stay admin-only.
#   KWALLET_OFF=1   disable KWallet for everyone (it can't be uninstalled:
#                   plasma-workspace depends on it)
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "run as root" >&2; exit 1; }

if [[ "${USB_WRITER:-0}" == 1 ]]; then
    echo "==> polkit: removable drives can be written without admin"
    install -d -m 755 /etc/polkit-1/rules.d
    cat > /etc/polkit-1/rules.d/50-spellfree-usb-writer.rules <<'EOF'
// Written by spellfree. Lets the logged-in user open removable drives for
// raw writing (ISO writers). Internal disks are a different action
// (org.freedesktop.udisks2.open-device-system) and are not affected.
polkit.addRule(function(action, subject) {
    if (action.id == "org.freedesktop.udisks2.open-device" &&
        subject.local && subject.active) {
        return polkit.Result.YES;
    }
});
EOF
    chmod 644 /etc/polkit-1/rules.d/50-spellfree-usb-writer.rules
fi

if [[ "${KWALLET_OFF:-0}" == 1 ]]; then
    echo "==> KWallet: disabled system-wide"
    install -d -m 755 /etc/xdg
    touch /etc/xdg/kwalletrc
    kwriteconfig6 --file /etc/xdg/kwalletrc --group Wallet --key Enabled false
    kwriteconfig6 --file /etc/xdg/kwalletrc --group Wallet --key "First Use" false
fi
echo "system-tweaks done"
