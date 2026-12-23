#!/usr/bin/env bash
# domain-block.sh: root. Install `spellfree-block`, which TARGET_USER may run
# through sudo without a password, even after sudo itself is dropped.
#
# It can only ever ADD domains to the append-only dnsmasq blocklist, so it
# can't be used to loosen anything. Needs dns-block.sh to have run first.
#
# Env: TARGET_USER
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "run as root" >&2; exit 1; }
: "${TARGET_USER:?TARGET_USER not set}"
id "$TARGET_USER" >/dev/null
[[ -f /etc/spellfree/blocks.conf ]] || { echo "run the DNS block first" >&2; exit 1; }

BIN=/usr/local/sbin/spellfree-block
cat > "$BIN.tmp" <<'EOF'
#!/usr/bin/env bash
# spellfree-block <domain>...: permanently block domains (and subdomains).
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
BLOCKS=/etc/spellfree/blocks.conf
(( $# > 0 && $# <= 100 )) || { echo "usage: spellfree-block <domain>..." >&2; exit 2; }
lines=()
for raw in "$@"; do
    d=${raw,,}
    d=${d#http://}; d=${d#https://}; d=${d%%/*}; d=${d#www.}
    if [[ ${#d} -le 253 && $d =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]]; then
        if grep -qxF "local=/$d/" "$BLOCKS"; then echo "already blocked: $d"
        else lines+=("local=/$d/"); echo "blocking: $d"; fi
    else
        echo "not a domain, skipped: $raw" >&2
    fi
done
(( ${#lines[@]} )) || exit 0
printf '%s\n' "${lines[@]}" >> "$BLOCKS"
systemctl restart dnsmasq
# Mirror into the browsers' URL filters as well.
if [[ -x /usr/local/sbin/spellfree-browser-policies ]]; then
    /usr/local/sbin/spellfree-browser-policies >/dev/null || true
fi
EOF
install -o root -g root -m 0755 "$BIN.tmp" "$BIN"
rm -f "$BIN.tmp"

tmp=$(mktemp)
printf '# Written by spellfree domain-block.sh\n%s ALL=(root) NOPASSWD: %s\n' "$TARGET_USER" "$BIN" > "$tmp"
visudo -cf "$tmp" >/dev/null || { rm -f "$tmp"; echo "sudoers rule failed validation" >&2; exit 1; }
install -o root -g root -m 0440 "$tmp" /etc/sudoers.d/spellfree-block
rm -f "$tmp"
echo "domain-block done: $TARGET_USER can run 'sudo spellfree-block example.com'"
