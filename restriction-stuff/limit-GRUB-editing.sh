#!/usr/bin/env bash
#
# 01-grub-lockdown.sh  --  Debian 13 (trixie)
#
# Password-protects the GRUB menu editor ('e') and command line ('c') so kernel
# parameters cannot be altered at boot, while leaving normal boot unattended.
#
# The password is generated randomly and NEVER displayed. That is deliberate:
# a GRUB password you know is a root shell you know how to get.
#
# Run this FIRST, reboot, verify, and only then run 02-drop-sudo.sh.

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

grep -q '^set superusers=' /boot/grub/grub.cfg || die "superusers missing from grub.cfg"
grep -q 'password_pbkdf2'  /boot/grub/grub.cfg || die "password hash missing from grub.cfg"

LOCKED=$(grep -nE "^[[:space:]]*(menuentry|submenu) " /boot/grub/grub.cfg \
         | grep -v -- '--unrestricted' || true)
if [[ -n "${LOCKED}" ]]; then
    warn "These entries will demand a password to BOOT (you cannot supply one):"
    printf '%s\n' "${LOCKED}" >&2
    warn "Usually 30_os-prober (other OSes) or memtest. If your normal Debian"
    warn "entry is in that list, STOP and restore from ${BACKUP}."
else
    info "Every menu entry is --unrestricted. Normal boot needs no password."
fi

# ------------------------------------------------- 6. keep patches flowing

if command -v unattended-upgrade >/dev/null 2>&1; then
    cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
    systemctl enable --now unattended-upgrades.service >/dev/null 2>&1 || true
    systemctl enable --now apt-daily.timer apt-daily-upgrade.timer >/dev/null 2>&1 || true
    info "unattended-upgrades enabled (security updates continue without you)."
else
    warn "unattended-upgrades is NOT installed. Install it NOW, while you still"
    warn "have sudo:   sudo apt install unattended-upgrades   then re-run this."
fi

cat <<'EOS'

--------------------------------------------------------------------
PHASE 1 DONE.  Do not run phase 2 yet.

  1. Reboot.
  2. At the menu, confirm it boots on its own with no prompt.
  3. Press 'e' and 'c'. Both must ask for a username/password.
  4. In your firmware setup: set a supervisor/setup password and
     disable booting from USB/removable media. Without this step,
     any live USB undoes everything above.

Then run 02-drop-sudo.sh.
--------------------------------------------------------------------
EOS
