#!/usr/bin/env bash
# browser-policies.sh: root. Managed policies for LibreWolf and Chrome:
#   * extensions: everything blocked except an allowlist
#   * proxy locked to "none", DNS-over-HTTPS off (both would bypass dnsmasq)
#   * the permanent blocklist as a URL filter too (second layer)
#   * LibreWolf: local SearXNG as the default search engine, if installed
#
# Installs /usr/local/sbin/spellfree-browser-policies and runs it after every
# apt/dpkg run, because a browser update can replace the policy file.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "run as root" >&2; exit 1; }

BIN=/usr/local/sbin/spellfree-browser-policies
cat > "$BIN" <<'PYEOF'
#!/usr/bin/python3
"""Write spellfree's browser policies. Idempotent; safe to run any time."""
import json, os, re, urllib.request

BLOCKS = "/etc/spellfree/blocks.conf"
SEARXNG = "http://127.0.0.1:8888"

def blocked_domains():
    try:
        with open(BLOCKS) as fh:
            return sorted({m.group(1) for m in (re.match(r"^local=/([a-z0-9_.-]+)/$", l.strip()) for l in fh) if m})
    except OSError:
        return []

def write(path, data):
    os.makedirs(os.path.dirname(path), mode=0o755, exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w") as fh:
        json.dump(data, fh, indent=2)
        fh.write("\n")
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)
    print("wrote", path)

def searxng_up():
    try:
        urllib.request.urlopen(SEARXNG + "/", timeout=3)
        return True
    except Exception:
        return os.path.exists("/etc/systemd/system/searxng.service")

domains = blocked_domains()

# ---------------------------------------------------------------- LibreWolf --
lw_dir = next((d for d in ("/usr/share/librewolf", "/usr/lib/librewolf", "/opt/librewolf")
               if os.path.isfile(os.path.join(d, "application.ini"))), None)
if lw_dir:
    dist = os.path.join(lw_dir, "distribution", "policies.json")
    try:
        with open(dist) as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        data = {}
    p = data.setdefault("policies", {})
    amo = "https://addons.mozilla.org/firefox/downloads/latest/{}/latest.xpi"
    p["ExtensionSettings"] = {
        "*": {"installation_mode": "blocked",
              "blocked_install_message": "Extensions are disabled on this machine."},
        "uBlock0@raymondhill.net": {"installation_mode": "force_installed",
                                    "install_url": amo.format("ublock-origin")},
        "keepassxc-browser@keepassxc.org": {"installation_mode": "force_installed",
                                            "install_url": amo.format("keepassxc-browser")},
    }
    p["DNSOverHTTPS"] = {"Enabled": False, "Locked": True}
    p["Proxy"] = {"Mode": "none", "Locked": True}
    p["WebsiteFilter"] = {"Block": [pat for d in domains for pat in
                                    (f"*://{d}/*", f"*://*.{d}/*")]}
    if searxng_up():
        se = p.setdefault("SearchEngines", {})
        se["Add"] = [e for e in se.get("Add", []) if e.get("Name") != "SearXNG"] + [{
            "Name": "SearXNG", "Description": "Local SearXNG instance", "Alias": "sx",
            "Method": "GET", "URLTemplate": SEARXNG + "/search?q={searchTerms}",
            "IconURL": SEARXNG + "/favicon.ico"}]
        se["Default"] = "SearXNG"
    write(dist, data)
    write("/etc/librewolf/policies/policies.json", data)

# ------------------------------------------------------------------- Chrome --
if os.path.isdir("/opt/google/chrome"):
    store = "https://clients2.google.com/service/update2/crx"
    allowed = {
        "fcoeoabgfenejglbffodgkkbkcdhcgfn": "Claude",
        "oboonakemofpalcgghocfoadofidjkkk": "KeePassXC-Browser",
    }
    write("/etc/opt/chrome/policies/managed/spellfree.json", {
        "ExtensionInstallBlocklist": ["*"],
        "ExtensionInstallAllowlist": list(allowed),
        "ExtensionInstallForcelist": [f"{i};{store}" for i in allowed],
        "DnsOverHttpsMode": "off",
        "BuiltInDnsClientEnabled": False,
        "ProxySettings": {"ProxyMode": "direct"},
        "URLBlocklist": domains,
    })
PYEOF
chmod 755 "$BIN"

# Re-apply after every package operation (browser updates rewrite policies).
cat > /etc/apt/apt.conf.d/99spellfree-browser-policies <<EOF
DPkg::Post-Invoke { "if [ -x $BIN ]; then $BIN >/dev/null 2>&1 || true; fi"; };
EOF

# Also re-apply at every boot.
cat > /etc/systemd/system/spellfree-browser-policies.service <<EOF
[Unit]
Description=Re-apply spellfree browser policies
After=local-fs.target
[Service]
Type=oneshot
ExecStart=$BIN
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable spellfree-browser-policies.service >/dev/null 2>&1

"$BIN"
echo "browser-policies done"
