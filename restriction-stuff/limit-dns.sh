#!/bin/sh
# lock-dns.sh — point /etc/resolv.conf at CleanBrowsing and make it immutable
#
# Usage:  sudo ./lock-dns.sh [family|adult|security]     (default: family)
# Undo:   sudo chattr -i /etc/resolv.conf

set -eu

RESOLV=/etc/resolv.conf
FILTER="${1:-family}"

case "$FILTER" in
  family)
    V4_1=185.228.168.168; V4_2=185.228.169.168
    V6_1=2a0d:2a00:1::;   V6_2=2a0d:2a00:2::
    ;;
  adult)
    V4_1=185.228.168.10;  V4_2=185.228.169.11
    V6_1=2a0d:2a00:1::1;  V6_2=2a0d:2a00:2::1
    ;;
  security)
    V4_1=185.228.168.9;   V4_2=185.228.169.9
    V6_1=2a0d:2a00:1::2;  V6_2=2a0d:2a00:2::2
    ;;
  *)
    echo "usage: $0 [family|adult|security]" >&2
    exit 1
    ;;
esac

[ "$(id -u)" -eq 0 ] || { echo "must run as root" >&2; exit 1; }

# Clear immutability from a previous run, otherwise every write below fails.
chattr -i "$RESOLV" 2>/dev/null || true

if [ -L "$RESOLV" ]; then
  # systemd-resolved / resolvconf symlink it into /run, which is tmpfs.
  # chattr can't lock a symlink and tmpfs has no immutable flag, so replace it.
  echo "resolv.conf -> $(readlink -f "$RESOLV"); replacing with a regular file"
  rm -f "$RESOLV"
elif [ -f "$RESOLV" ]; then
  cp -a "$RESOLV" "$RESOLV.bak.$(date +%Y%m%d%H%M%S)"
fi

cat > "$RESOLV" <<EOF
# CleanBrowsing $FILTER filter — written by lock-dns.sh $(date -Is)
# File is immutable. To change it: chattr -i $RESOLV
nameserver $V4_1
nameserver $V4_2
nameserver $V6_1
nameserver $V6_2
options edns0
EOF

chmod 644 "$RESOLV"

if chattr +i "$RESOLV"; then
  echo "locked:"
  lsattr "$RESOLV"
else
  echo "chattr +i failed (filesystem may not support the immutable flag)" >&2
  exit 1
fi
