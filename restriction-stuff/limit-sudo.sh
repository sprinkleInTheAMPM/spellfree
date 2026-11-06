#!/usr/bin/env bash
#
# 02-drop-sudo.sh  --  Debian 13 (trixie)
#
# Removes your account from every root-equivalent group, locks the root
# account, and audits what is left. THIS IS THE POINT OF NO RETURN: after it,
# the only way back is external boot media.
#
# Run 01-grub-lockdown.sh first, reboot, and verify before running this.
#
# Usage: sudo ./02-drop-sudo.sh [username]      (defaults to $SUDO_USER)

set -euo pipefail

die()  { printf '\n[FAIL] %s\n' "$*" >&2; exit 1; }
info() { printf '[*] %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }

[[ ${EUID} -eq 0 ]] || die "Run with sudo."

TARGET="${1:-${SUDO_USER:-}}"
[[ -n "${TARGET}" ]] || die "Cannot determine target user; pass it as an argument."
id "${TARGET}" >/dev/null 2>&1 || die "No such user: ${TARGET}"
[[ "${TARGET}" != "root" ]] || die "Refusing to operate on root."

# ------------------------------------------------------- 0. sanity gates

grep -q 'password_pbkdf2' /boot/grub/grub.cfg 2>/dev/null \
    || die "GRUB is not locked down. Run 01-grub-lockdown.sh first."

BOOT_EPOCH=$(date -d "$(uptime -s)" +%s)
CFG_EPOCH=$(stat -c %Y /boot/grub/grub.cfg)
if (( CFG_EPOCH > BOOT_EPOCH )); then
    warn "grub.cfg was written after this boot -- you have not yet rebooted and"
    warn "verified the GRUB lock. Do that first. Aborting."
    exit 1
fi

# ----------------------------------------------------------- 1. audit

echo
info "Current groups for ${TARGET}:"
id -nG "${TARGET}" | tr ' ' '\n' | sed 's/^/      /'

ESCALATION=(sudo admin wheel disk docker lxd incus libvirt kvm)
FOUND=()
for g in "${ESCALATION[@]}"; do
    if id -nG "${TARGET}" | tr ' ' '\n' | grep -qx "${g}"; then FOUND+=("${g}"); fi
done

echo
info "Root-equivalent memberships to be removed: ${FOUND[*]:-none}"

echo
info "sudoers entries mentioning ${TARGET}:"
SUDOERS_HITS=$(grep -rHnE "^[^#]*(^|[[:space:]])${TARGET}([[:space:]]|$)" \
               /etc/sudoers /etc/sudoers.d/ 2>/dev/null || true)
if [[ -n "${SUDOERS_HITS}" ]]; then
    printf '%s\n' "${SUDOERS_HITS}" | sed 's/^/      /'
    warn "These grant sudo independently of group membership."
    warn "Remove or edit them (visudo / visudo -f <file>) and re-run. Aborting."
    exit 1
else
    echo "      (none)"
fi

echo
info "Other accounts currently in the sudo group:"
OTHERS=$(getent group sudo | cut -d: -f4 | tr ',' '\n' | grep -vx "${TARGET}" | grep -v '^$' || true)
if [[ -n "${OTHERS}" ]]; then
    printf '%s\n' "${OTHERS}" | sed 's/^/      /'
    warn "Any of these is a way back in. Handle them before continuing."
else
    echo "      (none)"
fi

echo
info "Root account status:  $(passwd -S root | awk '{print $2}')  (P=usable password, L=locked, NP=none)"

echo
info "Interactive-shell accounts on this system:"
awk -F: '$7 !~ /(nologin|false|sync)$/ {printf "      %s (uid %s, shell %s)\n", $1, $3, $7}' /etc/passwd

# ------------------------------------------------------- 2. confirmation

cat <<EOS

--------------------------------------------------------------------
About to, for user '${TARGET}':
  * remove membership of: ${FOUND[*]:-none}
  * lock the root account (no 'su' fallback)
  * clear any cached sudo credentials

After this you can still: reboot/shutdown, use NetworkManager and Wi-Fi,
mount removable drives, and install software per-user (flatpak --user,
pip --user, ~/.local/bin). You cannot: run apt, edit anything under /etc
(including /etc/hosts), load kernel modules, or change firmware settings.

Recovery requires the install USB you are leaving in another town.
--------------------------------------------------------------------
EOS

read -r -p "Type exactly:  LOCK ME OUT   > " CONFIRM
[[ "${CONFIRM}" == "LOCK ME OUT" ]] || die "Not confirmed. Nothing changed."

# ------------------------------------------------------------ 3. execute

for g in "${FOUND[@]:-}"; do
    [[ -n "${g}" ]] || continue
    gpasswd -d "${TARGET}" "${g}" >/dev/null && info "Removed from ${g}"
done

if [[ "$(passwd -S root | awk '{print $2}')" == "P" ]]; then
    passwd -l root >/dev/null && info "Locked root account."
else
    info "Root already has no usable password."
fi

rm -rf "/run/sudo/ts/${TARGET}" 2>/dev/null || true
rm -rf "/var/lib/sudo/ts/${TARGET}" 2>/dev/null || true
info "Cleared cached sudo credentials."

# ------------------------------------------------------------- 4. verify

echo
info "Post-change groups for ${TARGET}:"
id -nG "${TARGET}" | tr ' ' '\n' | sed 's/^/      /'

echo
info "sudo -l -U ${TARGET}:"
sudo -l -U "${TARGET}" 2>&1 | sed 's/^/      /' || true

cat <<'EOS'

--------------------------------------------------------------------
DONE. Group changes apply at your next login -- your current session may
still hold privileges until you log out.

Log out now (or reboot) and confirm `sudo -v` fails. If it does not, you
still have a session-level escape and should reboot.
--------------------------------------------------------------------
EOS
