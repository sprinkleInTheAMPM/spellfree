#!/usr/bin/env bash
#
# searxng-on-librewolf.sh
#
# Installs a local-only SearXNG instance as a system service with strict
# safe search enabled and locked, then sets it as LibreWolf's default
# search engine system-wide via policies.json.
#
# Usage:  sudo ./searxng-on-librewolf.sh
#
# Safe to re-run: updates the checkout, rewrites config, re-applies policy.

set -euo pipefail

# ---------------------------------------------------------------- settings --

SEARXNG_HOST="127.0.0.1"
SEARXNG_PORT="8888"
SEARXNG_URL="http://${SEARXNG_HOST}:${SEARXNG_PORT}"

SERVICE_USER="searxng"
SERVICE_HOME="/usr/local/searxng"
SRC_DIR="${SERVICE_HOME}/searxng-src"
VENV_DIR="${SERVICE_HOME}/searx-pyenv"
SETTINGS_DIR="/etc/searxng"
SETTINGS_FILE="${SETTINGS_DIR}/settings.yml"
UNIT_FILE="/etc/systemd/system/searxng.service"

ENGINE_NAME="SearXNG"
ENGINE_ALIAS="sx"
ETC_POLICIES="/etc/librewolf/policies/policies.json"

REPO_URL="https://github.com/searxng/searxng.git"
STAMP="$(date +%Y%m%d-%H%M%S)"

# ----------------------------------------------------------------- helpers --

c_red()  { printf '\033[1;31m%s\033[0m\n' "$*"; }
c_grn()  { printf '\033[1;32m%s\033[0m\n' "$*"; }
c_ylw()  { printf '\033[1;33m%s\033[0m\n' "$*"; }
info()   { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die()    { c_red "ERROR: $*" >&2; exit 1; }

backup_if_exists() {
    [ -f "$1" ] && cp -a "$1" "$1.bak.${STAMP}" && info "backed up $1 -> $1.bak.${STAMP}"
    return 0
}

# ------------------------------------------------------------ preflight: root

[ "$(id -u)" -eq 0 ] || die "this script must be run as root (use: sudo $0)"

command -v systemctl >/dev/null 2>&1 || die "systemd not found; this script targets systemd distros"

# ------------------------------------------------- preflight: librewolf check

info "looking for LibreWolf..."

LW_DIR=""
LW_BIN="$(command -v librewolf 2>/dev/null || true)"

if [ -n "$LW_BIN" ]; then
    RESOLVED="$(readlink -f "$LW_BIN")"
    CAND="$(dirname "$RESOLVED")"
    [ -f "${CAND}/application.ini" ] && LW_DIR="$CAND"
fi

if [ -z "$LW_DIR" ]; then
    for d in /usr/lib/librewolf /usr/lib64/librewolf /opt/librewolf \
             /usr/local/lib/librewolf /usr/share/librewolf; do
        if [ -f "${d}/application.ini" ] || [ -x "${d}/librewolf" ]; then
            LW_DIR="$d"
            break
        fi
    done
fi

if [ -z "$LW_DIR" ]; then
    if command -v flatpak >/dev/null 2>&1 && \
       flatpak info io.gitlab.librewolf-community >/dev/null 2>&1; then
        c_red "Found a Flatpak LibreWolf, but no native installation."
        echo
        echo "This script only configures native (system package) installs."
        echo "The Flatpak build keeps its policies inside the sandboxed app"
        echo "directory, which is replaced on every update, so a system-wide"
        echo "policies.json would not survive."
        echo
        echo "Install the native package (or the LibreWolf .deb/.rpm repo) and"
        echo "re-run this script."
        exit 1
    fi

    c_red "LibreWolf does not appear to be installed on this system."
    echo
    echo "Nothing has been changed. Install LibreWolf first:"
    echo "  https://librewolf.net/installation/"
    echo
    echo "Then re-run:  sudo $0"
    exit 1
fi

c_grn "Found LibreWolf at: ${LW_DIR}"
DIST_POLICIES="${LW_DIR}/distribution/policies.json"

# --------------------------------------------------------- distro detection --

info "detecting package manager..."

if   command -v apt-get >/dev/null 2>&1; then PKG=apt
elif command -v dnf     >/dev/null 2>&1; then PKG=dnf
elif command -v pacman  >/dev/null 2>&1; then PKG=pacman
elif command -v zypper  >/dev/null 2>&1; then PKG=zypper
else die "unsupported distro: need apt, dnf, pacman or zypper"
fi

info "installing build dependencies via ${PKG}..."

case "$PKG" in
    apt)
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq
        apt-get install -y --no-install-recommends \
            git ca-certificates curl \
            python3 python3-dev python3-venv \
            build-essential libxslt1-dev zlib1g-dev libffi-dev libssl-dev
        ;;
    dnf)
        dnf install -y \
            git ca-certificates curl \
            python3 python3-devel \
            gcc gcc-c++ make libxslt-devel zlib-devel libffi-devel openssl-devel
        ;;
    pacman)
        pacman -Sy --needed --noconfirm \
            git ca-certificates curl python base-devel libxslt zlib libffi openssl
        ;;
    zypper)
        zypper --non-interactive install -y \
            git ca-certificates curl python3 python3-devel \
            gcc gcc-c++ make libxslt-devel zlib-devel libffi-devel libopenssl-devel
        ;;
esac

# ------------------------------------------------------------- service user --

if id -u "$SERVICE_USER" >/dev/null 2>&1; then
    info "service user '${SERVICE_USER}' already exists"
else
    info "creating system user '${SERVICE_USER}' (no login shell)"
    useradd --system \
            --home-dir "$SERVICE_HOME" \
            --shell /usr/sbin/nologin \
            --comment 'SearXNG metasearch service' \
            "$SERVICE_USER" 2>/dev/null \
    || useradd --system --home-dir "$SERVICE_HOME" --shell /sbin/nologin \
               --comment 'SearXNG metasearch service' "$SERVICE_USER"
fi

mkdir -p "$SERVICE_HOME"

# ---------------------------------------------------------- source checkout --

if [ -d "${SRC_DIR}/.git" ]; then
    info "updating existing SearXNG checkout..."
    git -C "$SRC_DIR" fetch --depth 1 origin master
    git -C "$SRC_DIR" reset --hard origin/master
else
    info "cloning SearXNG..."
    rm -rf "$SRC_DIR"
    git clone --depth 1 "$REPO_URL" "$SRC_DIR"
fi

# ------------------------------------------------------------- python venv ---

info "building the Python environment (this takes a few minutes)..."

export HOME="$SERVICE_HOME"

if [ ! -x "${VENV_DIR}/bin/python" ]; then
    python3 -m venv "$VENV_DIR"
fi

PIP="${VENV_DIR}/bin/pip"

"$PIP" install --quiet --upgrade pip setuptools wheel
"$PIP" install --quiet --upgrade pyyaml msgspec typing-extensions pybind11
"$PIP" install --quiet --use-pep517 --no-build-isolation -e "$SRC_DIR"
"$PIP" install --quiet --upgrade waitress

# ------------------------------------------------------------- settings.yml --

info "writing ${SETTINGS_FILE} (safe search: strict, locked)"

mkdir -p "$SETTINGS_DIR"
backup_if_exists "$SETTINGS_FILE"

SECRET="$("${VENV_DIR}/bin/python" -c 'import secrets; print(secrets.token_hex(32))')"

cat > "$SETTINGS_FILE" <<EOF
# Managed by searxng-on-librewolf.sh - regenerated on re-run.
use_default_settings: true

general:
  debug: false
  instance_name: "SearXNG"

search:
  # 0 = off, 1 = moderate, 2 = strict
  safe_search: 2
  autocomplete: "duckduckgo"
  formats:
    - html

server:
  bind_address: "${SEARXNG_HOST}"
  port: ${SEARXNG_PORT}
  base_url: "${SEARXNG_URL}/"
  secret_key: "${SECRET}"
  # No rate limiter: this instance only listens on loopback.
  limiter: false
  image_proxy: true

preferences:
  # Users cannot override these from the Preferences page, a cookie,
  # or a URL parameter.
  lock:
    - safesearch

ui:
  static_use_hash: true
EOF

chown root:"$SERVICE_USER" "$SETTINGS_FILE"
chmod 640 "$SETTINGS_FILE"

chown -R "${SERVICE_USER}:${SERVICE_USER}" "$SERVICE_HOME"

# ---------------------------------------------------------- systemd service --

info "installing systemd unit..."

cat > "$UNIT_FILE" <<EOF
[Unit]
Description=SearXNG (local metasearch engine)
After=network-online.target
Wants=network-online.target

[Service]
Type=exec
User=${SERVICE_USER}
Group=${SERVICE_USER}
Environment=SEARXNG_SETTINGS_PATH=${SETTINGS_FILE}
WorkingDirectory=${SRC_DIR}
ExecStart=${VENV_DIR}/bin/waitress-serve --listen=${SEARXNG_HOST}:${SEARXNG_PORT} --threads=8 searx.webapp:app
Restart=on-failure
RestartSec=5

NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=strict
ReadWritePaths=${SERVICE_HOME}
ProtectKernelTunables=true
ProtectControlGroups=true
RestrictSUIDSGID=true
RestrictRealtime=true
LockPersonality=true

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now searxng.service
systemctl restart searxng.service

info "waiting for SearXNG to come up..."
UP=0
for _ in $(seq 1 45); do
    if curl -fsS -o /dev/null "${SEARXNG_URL}/"; then UP=1; break; fi
    sleep 1
done

if [ "$UP" -ne 1 ]; then
    c_red "SearXNG did not respond on ${SEARXNG_URL} within 45s."
    echo "Check the logs with:  journalctl -u searxng -n 50 --no-pager"
    exit 1
fi

c_grn "SearXNG is running at ${SEARXNG_URL}"

# -------------------------------------------------------- librewolf policy ---

info "applying LibreWolf search engine policy..."

backup_if_exists "$DIST_POLICIES"
backup_if_exists "$ETC_POLICIES"

mkdir -p "$(dirname "$ETC_POLICIES")"

"${VENV_DIR}/bin/python" - "$DIST_POLICIES" "$ETC_POLICIES" "$SEARXNG_URL" \
                            "$ENGINE_NAME" "$ENGINE_ALIAS" <<'PYEOF'
import json, os, sys

dist_path, etc_path, url, name, alias = sys.argv[1:6]

engine = {
    "Name": name,
    "Description": "Local SearXNG instance",
    "Alias": alias,
    "Method": "GET",
    "URLTemplate": url + "/search?q={searchTerms}",
    "IconURL": url + "/favicon.ico",
}

# Start from LibreWolf's shipped policies so its own privacy settings
# are preserved in whichever file the browser ends up reading.
data = {}
if os.path.exists(dist_path):
    try:
        with open(dist_path, encoding="utf-8") as fh:
            data = json.load(fh)
    except (ValueError, OSError) as exc:
        print("  warning: could not parse %s (%s); starting fresh"
              % (dist_path, exc))
        data = {}

policies = data.setdefault("policies", {})
search = policies.setdefault("SearchEngines", {})

added = [e for e in search.get("Add", []) if e.get("Name") != name]
added.append(engine)
search["Add"] = added
search["Default"] = name

blob = json.dumps(data, indent=2) + "\n"

for target in (dist_path, etc_path):
    if target == dist_path and not os.path.isdir(os.path.dirname(dist_path)):
        os.makedirs(os.path.dirname(dist_path), exist_ok=True)
    with open(target, "w", encoding="utf-8") as fh:
        fh.write(blob)
    os.chmod(target, 0o644)
    print("  wrote %s" % target)
PYEOF

chmod 755 "$(dirname "$ETC_POLICIES")"

# ------------------------------------------------------------------ summary --

echo
c_grn "Done."
echo
echo "  SearXNG URL      : ${SEARXNG_URL}"
echo "  Safe search      : strict (2), locked against user override"
echo "  Config           : ${SETTINGS_FILE}  (root:${SERVICE_USER}, 0640)"
echo "  Service          : systemctl status searxng"
echo "  LibreWolf policy : ${ETC_POLICIES}"
echo "                     ${DIST_POLICIES}"
echo
c_ylw "Next steps"
echo "  1. Fully quit and reopen LibreWolf (policies load at startup)."
echo "  2. Check about:policies -> Active, and confirm SearchEngines is listed."
echo "  3. Search bar should now default to ${ENGINE_NAME}; '${ENGINE_ALIAS} query'"
echo "     works as a keyword search from the address bar."
echo
c_ylw "Notes"
echo "  * A LibreWolf major upgrade rewrites its bundled policies file."
echo "    Re-run this script afterwards if the default engine reverts."
echo "  * Safe search filters at the upstream-engine level; it is not a"
echo "    content wall. Pair it with DNS filtering if that is the real goal."
echo "  * To also stop users adding their own engines, add"
echo "    \"PreventInstalls\": true inside the SearchEngines block."
