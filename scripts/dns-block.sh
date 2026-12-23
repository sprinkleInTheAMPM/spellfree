#!/usr/bin/env bash
# dns-block.sh: root. Local DNS filter with dnsmasq.
#
#   * dnsmasq on 127.0.0.1, upstream Quad9 (plain resolver, malware filtering)
#   * Hagezi lists, refreshed daily by a root timer
#   * your own lists (YouTube, music, games...), permanent, subdomains included
#   * SafeSearch forced on Google and Bing
#   * /etc/resolv.conf -> 127.0.0.1, immutable; NetworkManager hands off DNS
#   * nftables: only dnsmasq may talk DNS (53/853) to the outside, and the
#     big public DoH resolvers are unreachable, so apps can't route around it
#
# Env:
#   HAGEZI_LISTS   e.g. "ultimate nsfw doh-vpn-proxy-bypass"
#   BLOCK_DOMAINS  newline/space-separated domains to block permanently
#   ALLOW_HOSTS    exact hostnames to strip from the Hagezi lists
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "run as root" >&2; exit 1; }
export DEBIAN_FRONTEND=noninteractive

ETC=/etc/spellfree
VAR=/var/lib/spellfree
BLOCKS=$ETC/blocks.conf          # append-only once written (domain-block.sh appends)
UPDATER=/usr/local/sbin/spellfree-dns-update

valid_domain() { [[ $1 =~ ^[a-z0-9_]([a-z0-9_-]*[a-z0-9_])?(\.[a-z0-9_]([a-z0-9_-]*[a-z0-9_])?)+$ ]]; }

echo "==> packages"
apt-get install -y -qq dnsmasq nftables curl e2fsprogs >/dev/null

install -d -m 755 "$ETC" "$VAR"

# ---------------------------------------------------------------- settings --
{
    echo "# Read by $UPDATER. Written by dns-block.sh."
    echo "HAGEZI_LISTS=\"${HAGEZI_LISTS:-ultimate}\""
    echo "ALLOW_HOSTS=\"$(echo ${ALLOW_HOSTS:-} | tr 'A-Z' 'a-z')\""
} > $ETC/dns.env
chmod 644 $ETC/dns.env

# ------------------------------------------------------- permanent blocks --
echo "==> permanent blocklist"
chattr -a "$BLOCKS" 2>/dev/null || true
{
    echo "# Permanent blocks. Append-only (chattr +a): lines can be added, never removed."
    declare -A seen=()
    for d in ${BLOCK_DOMAINS:-}; do
        d=${d,,}; d=${d#www.}
        valid_domain "$d" || { echo "skipping invalid: $d" >&2; continue; }
        [[ -n ${seen[$d]:-} ]] && continue
        seen[$d]=1
        echo "local=/$d/"
    done
} > "$BLOCKS"
chmod 644 "$BLOCKS"
chattr +a "$BLOCKS"
echo "    $(grep -c '^local=' "$BLOCKS") domains (+ all their subdomains)"

# ----------------------------------------------------------------- updater --
cat > "$UPDATER" <<'UPD'
#!/usr/bin/env bash
# spellfree-dns-update: refresh the Hagezi lists for dnsmasq. Runs daily as root.
set -euo pipefail
. /etc/spellfree/dns.env
OUT=/var/lib/spellfree/hagezi.conf
SAFE=/var/lib/spellfree/safesearch.conf
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

ok=1
for l in $HAGEZI_LISTS; do
    for base in https://raw.githubusercontent.com/hagezi/dns-blocklists/main/dnsmasq \
                https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/dnsmasq; do
        curl -fsSL --retry 2 --max-time 120 -o "$tmp/$l.txt" "$base/$l.txt" && break
    done
    [[ -s $tmp/$l.txt ]] || { echo "download failed: $l" >&2; ok=0; }
done
if (( ok )); then
    # Only ever accept plain "local=/domain/" lines: this file is read by a
    # root daemon, and other dnsmasq options can run commands.
    cat "$tmp"/*.txt | tr -d '\r' | grep -E '^local=/[a-z0-9_.-]+/$' | sort -u > "$tmp/all"
    for h in $ALLOW_HOSTS; do
        grep -vxF "local=/$h/" "$tmp/all" > "$tmp/all2" || true; mv "$tmp/all2" "$tmp/all"
    done
    n=$(wc -l < "$tmp/all")
    if (( n > 1000 )); then
        install -m 644 "$tmp/all" "$OUT.new"
    else
        echo "suspiciously short list ($n lines), keeping the old one" >&2
    fi
else
    echo "keeping the previous lists" >&2
fi
[[ -f $OUT || -f $OUT.new ]] || : > "$OUT"

# SafeSearch: pin the search hosts to the providers' safe-search addresses.
resolve() { getent ahostsv4 "$1" 2>/dev/null | awk 'NR==1{print $1}'; }
g=$(resolve forcesafesearch.google.com); g=${g:-216.239.38.120}
b=$(resolve strict.bing.com);            b=${b:-204.79.197.220}
{
    for h in www.google.com www.google.rs; do
        echo "address=/$h/$g"; echo "address=/$h/::"   # no IPv6 bypass
    done
    echo "address=/www.bing.com/$b"; echo "address=/www.bing.com/::"
} > "$SAFE.new"

# Swap in only if dnsmasq accepts the result.
for f in "$OUT" "$SAFE"; do [[ -f $f.new ]] && { cp -a "$f" "$f.old" 2>/dev/null || true; mv "$f.new" "$f"; }; done
if dnsmasq --test >/dev/null 2>&1; then
    systemctl restart dnsmasq
    echo "dns lists updated: $(wc -l < "$OUT") hagezi domains"
else
    echo "new config rejected by dnsmasq, rolling back" >&2
    for f in "$OUT" "$SAFE"; do [[ -f $f.old ]] && mv "$f.old" "$f"; done
    systemctl restart dnsmasq
    exit 1
fi
UPD
chmod 755 "$UPDATER"

cat > /etc/systemd/system/spellfree-dns-update.service <<EOF
[Unit]
Description=Refresh spellfree DNS blocklists
After=network-online.target dnsmasq.service
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=$UPDATER
EOF
cat > /etc/systemd/system/spellfree-dns-update.timer <<'EOF'
[Unit]
Description=Refresh spellfree DNS blocklists daily
[Timer]
OnBootSec=3min
OnUnitActiveSec=1d
Persistent=true
RandomizedDelaySec=15min
[Install]
WantedBy=timers.target
EOF

# ----------------------------------------------------------------- dnsmasq --
echo "==> dnsmasq config"
touch $VAR/hagezi.conf $VAR/safesearch.conf
cat > /etc/dnsmasq.d/spellfree.conf <<EOF
# Written by spellfree dns-block.sh
listen-address=127.0.0.1
bind-interfaces
no-resolv
domain-needed
bogus-priv
cache-size=10000
server=9.9.9.9
server=149.112.112.112
conf-file=$VAR/safesearch.conf
conf-file=$BLOCKS
conf-file=$VAR/hagezi.conf
EOF
dnsmasq --test
systemctl enable dnsmasq >/dev/null 2>&1
systemctl restart dnsmasq

# ------------------------------------------------------------- resolv.conf --
echo "==> pointing the system at dnsmasq"
install -d -m 755 /etc/NetworkManager/conf.d
printf '[main]\ndns=none\nrc-manager=unmanaged\n' > /etc/NetworkManager/conf.d/90-spellfree-dns.conf
chattr -i /etc/resolv.conf 2>/dev/null || true
[[ -L /etc/resolv.conf ]] && rm -f /etc/resolv.conf
printf '# Written by spellfree. Immutable (chattr +i).\nnameserver 127.0.0.1\noptions edns0 trust-ad\n' > /etc/resolv.conf
chmod 644 /etc/resolv.conf
chattr +i /etc/resolv.conf
systemctl reload NetworkManager 2>/dev/null || true

# ---------------------------------------------------------------- nftables --
echo "==> nftables: only dnsmasq may resolve names externally"
install -d -m 755 /etc/nftables.d
if ! grep -q 'include "/etc/nftables.d/\*.nft"' /etc/nftables.conf 2>/dev/null; then
    printf '#!/usr/sbin/nft -f\n# Written by spellfree. Rules live in /etc/nftables.d/.\nflush ruleset\ninclude "/etc/nftables.d/*.nft"\n' > /etc/nftables.conf
fi
DOH4="1.1.1.1, 1.0.0.1, 8.8.8.8, 8.8.4.4, 9.9.9.9, 149.112.112.112, 9.9.9.11, 149.112.112.11, 94.140.14.14, 94.140.15.15, 208.67.222.222, 208.67.220.220, 45.90.28.0/24, 45.90.30.0/24, 185.228.168.0/24, 185.228.169.0/24, 76.76.2.0/24, 76.76.10.0/24, 194.242.2.0/24"
DOH6="2606:4700:4700::1111, 2606:4700:4700::1001, 2001:4860:4860::8888, 2001:4860:4860::8844, 2620:fe::fe, 2620:fe::9, 2620:fe::11, 2a10:50c0::ad1:ff, 2a10:50c0::ad2:ff"
cat > /etc/nftables.d/20-spellfree-dns.nft <<EOF
# Written by spellfree dns-block.sh
table inet spellfree_dns {
    chain output {
        type filter hook output priority filter; policy accept;
        oif "lo" accept
        meta skuid "dnsmasq" accept
        udp dport { 53, 853 } reject
        tcp dport { 53, 853 } reject
        ip daddr { $DOH4 } tcp dport 443 reject
        ip daddr { $DOH4 } udp dport 443 reject
        ip6 daddr { $DOH6 } tcp dport 443 reject
        ip6 daddr { $DOH6 } udp dport 443 reject
    }
}
EOF
nft -c -f /etc/nftables.conf
systemctl enable nftables >/dev/null 2>&1
nft -f /etc/nftables.conf

# ------------------------------------------------------------- first fetch --
echo "==> downloading Hagezi lists (${HAGEZI_LISTS:-ultimate})"
systemctl daemon-reload
"$UPDATER"
systemctl enable --now spellfree-dns-update.timer >/dev/null
echo "dns-block done"
