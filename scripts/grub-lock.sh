#!/usr/bin/env bash
#
# grub-lock.sh: root. Debian 13 (trixie)
#
# Password-protects the GRUB menu editor ('e') and command line ('c') so kernel
# parameters cannot be altered at boot, while leaving normal boot unattended.
#
# The password is generated randomly and NEVER displayed. That is deliberate:
# a GRUB password you know is a root shell you know how to get.
#
# Verifies the result and rolls back on any problem; drop-sudo.sh refuses to
# run unless this succeeded.

set -euo pipefail

die()  { printf '\n[FAIL] %s\n' "$*" >&2; exit 1; }
info() { printf '[*] %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }

[[ ${EUID} -eq 0 ]]            || die "Run with sudo."
command -v grub-mkconfig >/dev/null || die "grub-mkconfig not found."
[[ -f /etc/default/grub ]]     || die "/etc/default/grub missing."
[[ -f /etc/grub.d/10_linux ]]  || die "/etc/grub.d/10_linux missing."
[[ -d /boot/grub ]]            || die "/boot/grub missing."

STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP="/root/grub-lockdown-backup-${STAMP}"
mkdir -p "${BACKUP}"
cp -a /etc/default/grub /etc/grub.d/10_linux "${BACKUP}/"
[[ -f /boot/grub/grub.cfg ]] && cp -a /boot/grub/grub.cfg "${BACKUP}/"
info "Backups: ${BACKUP}  (root-owned -- unreadable to you after phase 2)"

# ---------------------------------------------------------------- 1. password

# 32 random bytes as hex. `od` reads a fixed count and exits cleanly, so no
# SIGPIPE weirdness under `set -o pipefail`.
PW=$(od -An -tx1 -N32 /dev/urandom | tr -d ' \n')
[[ ${#PW} -eq 64 ]] || die "Could not generate a password."

HASH=$(printf '%s\n%s\n' "${PW}" "${PW}" \
       | grub-mkpasswd-pbkdf2 2>/dev/null \
       | grep -oE 'grub\.pbkdf2\.sha512\.[0-9]+\.[0-9A-Fa-f]+\.[0-9A-Fa-f]+' \
       || true)

if [[ -z "${HASH}" ]]; then
    info "grub-mkpasswd-pbkdf2 wanted a tty; deriving the hash directly."
    command -v python3 >/dev/null || die "Need python3 for the fallback path."
    HASH=$(GRUBPW="${PW}" python3 - <<'PY'
import binascii, hashlib, os
pw    = os.environ["GRUBPW"].encode()
salt  = os.urandom(64)
iters = 10000
dk    = hashlib.pbkdf2_hmac("sha512", pw, salt, iters, 64)
print("grub.pbkdf2.sha512.%d.%s.%s" % (
    iters,
    binascii.hexlify(salt).decode().upper(),
    binascii.hexlify(dk).decode().upper()))
PY
)
fi

unset PW
[[ -n "${HASH}" ]] || die "Hash generation failed."
info "Password generated and discarded. It exists nowhere on this system."

# --------------------------------------------------------------- 2. superuser

cat > /etc/grub.d/01_superusers <<EOF
#!/bin/sh
exec tail -n +3 \$0
set superusers="lockout"
password_pbkdf2 lockout ${HASH}
EOF
chmod 0755 /etc/grub.d/01_superusers
unset HASH
info "Wrote /etc/grub.d/01_superusers"

# ------------------------------------------------------- 3. keep boot unattended

# Without --unrestricted, a superuser is required to BOOT, not just to edit.
if grep -q -- '--unrestricted' /etc/grub.d/10_linux; then
    info "10_linux already marks entries --unrestricted."
else
    sed -i 's/^CLASS="\(.*\)"$/CLASS="\1 --unrestricted"/' /etc/grub.d/10_linux
    grep -q -- '--unrestricted' /etc/grub.d/10_linux \
        || die "Could not patch CLASS= in /etc/grub.d/10_linux; inspect it by hand."
    info "Patched CLASS= in /etc/grub.d/10_linux."
fi

set_grub_var() {
    local key="$1" val="$2"
    if grep -qE "^[#[:space:]]*${key}=" /etc/default/grub; then
        sed -i -E "s|^[#[:space:]]*${key}=.*|${key}=${val}|" /etc/default/grub
    else
        printf '%s=%s\n' "${key}" "${val}" >> /etc/default/grub
    fi
}

# Recovery entries drop to a root shell -- remove them entirely.
set_grub_var GRUB_DISABLE_RECOVERY true
# Flatten "Advanced options" so older kernels inherit --unrestricted too.
# (A locked submenu means a failed kernel upgrade = unbootable machine.)
set_grub_var GRUB_DISABLE_SUBMENU y
info "GRUB_DISABLE_RECOVERY=true, GRUB_DISABLE_SUBMENU=y"

# ------------------------------------------------------------ 4. regenerate

grub-mkconfig -o /boot/grub/grub.cfg

# ---------------------------------------------------------------- 5. verify
# Any failure here rolls everything back: a GRUB that wants its (unknown)
# password just to boot would leave the machine unbootable.

rollback() {
    warn "$1"
    warn "Rolling back to ${BACKUP}."
    rm -f /etc/grub.d/01_superusers
    cp -a "${BACKUP}/grub" /etc/default/grub
    cp -a "${BACKUP}/10_linux" /etc/grub.d/10_linux
    grub-mkconfig -o /boot/grub/grub.cfg >/dev/null 2>&1
    die "GRUB lock failed and was undone. Nothing is locked."
}

grep -q '^set superusers=' /boot/grub/grub.cfg || rollback "superusers missing from grub.cfg"
grep -q 'password_pbkdf2'  /boot/grub/grub.cfg || rollback "password hash missing from grub.cfg"
# "UEFI Firmware Settings" only opens the firmware setup; needing the
# password for it is fine. Everything that boots Debian must be unrestricted.
LOCKED=$(grep -nE "^[[:space:]]*(menuentry|submenu) " /boot/grub/grub.cfg \
         | grep -v -- '--unrestricted' | grep -v "'uefi-firmware'" || true)
[[ -z "${LOCKED}" ]] || rollback "These entries would demand a password to BOOT:
${LOCKED}"
grep -qE '^[[:space:]]*menuentry .*--unrestricted' /boot/grub/grub.cfg \
    || rollback "no bootable menu entry found"

info "GRUB locked. Every entry boots without a password; 'e' and 'c' need one."
