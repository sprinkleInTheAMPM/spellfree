#!/usr/bin/env bash
# drop-sudo.sh: root. THE POINT OF NO RETURN.
#
# Removes TARGET_USER from every root-equivalent group, locks the root
# account and clears cached sudo credentials. Afterwards the only way back is
# reinstalling from external boot media.
#
# Refuses to run unless GRUB is locked with every boot entry unrestricted
# (a GRUB that demands its unknown password just to boot = unbootable).
#
# Env:
#   TARGET_USER   the desktop user
#   CONFIRM       must be exactly "LOCK ME OUT" (the GUI asks for it)
set -euo pipefail

die()  { printf '\n[FAIL] %s\n' "$*" >&2; exit 1; }
info() { printf '[*] %s\n' "$*"; }

[[ $EUID -eq 0 ]] || die "run as root"
TARGET="${TARGET_USER:-}"
[[ -n $TARGET ]] || die "TARGET_USER not set"
id "$TARGET" >/dev/null 2>&1 || die "no such user: $TARGET"
[[ $TARGET != root ]] || die "refusing to operate on root"
[[ "${CONFIRM:-}" == "LOCK ME OUT" ]] || die "not confirmed; nothing changed"

# ------------------------------------------------------------ gates
CFG=/boot/grub/grub.cfg
grep -q '^set superusers=' "$CFG" 2>/dev/null || die "GRUB is not locked (no superusers in $CFG)"
grep -q 'password_pbkdf2' "$CFG"            || die "GRUB is not locked (no password hash in $CFG)"
# The firmware-settings entry may stay password-protected; it boots nothing.
LOCKED=$(grep -E '^[[:space:]]*(menuentry|submenu) ' "$CFG" | grep -v -- '--unrestricted' \
         | grep -v "'uefi-firmware'" || true)
[[ -z $LOCKED ]] || die "these GRUB entries would need the password to BOOT:
$LOCKED"
grep -qE '^[[:space:]]*menuentry .*--unrestricted' "$CFG" || die "no bootable GRUB entry found"
info "GRUB: locked, every entry boots without a password"

# sudoers: the only rule allowed to name the user is spellfree-block.
HITS=$(grep -rHnE "^[^#]*(^|[[:space:]])${TARGET}([[:space:]]|$)" /etc/sudoers /etc/sudoers.d/ 2>/dev/null \
       | grep -vE "^/etc/sudoers\.d/spellfree-block:[0-9]+:${TARGET} ALL=\(root\) NOPASSWD: /usr/local/sbin/spellfree-block$" || true)
[[ -z $HITS ]] || die "sudoers grants $TARGET rights outside group membership:
$HITS"

OTHERS=$(getent group sudo | cut -d: -f4 | tr ',' '\n' | grep -vx "$TARGET" | grep -v '^$' || true)
[[ -z $OTHERS ]] || die "other accounts in the sudo group (a way back in): $OTHERS"

# ------------------------------------------------------------ execute
ESCALATION=(sudo admin wheel disk docker lxd incus libvirt kvm)
for g in "${ESCALATION[@]}"; do
    if id -nG "$TARGET" | tr ' ' '\n' | grep -qx "$g"; then
        gpasswd -d "$TARGET" "$g" >/dev/null && info "removed from $g"
    fi
done

if [[ "$(passwd -S root | awk '{print $2}')" == "P" ]]; then
    passwd -l root >/dev/null && info "locked the root account"
else
    info "root has no usable password"
fi

rm -rf "/run/sudo/ts/$TARGET" "/var/lib/sudo/ts/$TARGET" 2>/dev/null || true
info "cleared cached sudo credentials"

# ------------------------------------------------------------ verify
for g in "${ESCALATION[@]}"; do
    id -nG "$TARGET" | tr ' ' '\n' | grep -qx "$g" && die "$TARGET is still in $g"
done
info "sudo rights for $TARGET now:"
sudo -l -U "$TARGET" 2>&1 | sed 's/^/      /' || true
echo
echo "DONE. Reboot now: the current session still holds the old group list."
