#!/usr/bin/env bash
#
# searxng.sh: root. A local-only SearXNG instance as a system service, with
# strict safe search enabled and locked. A weekly timer keeps it updated (its
# engine scrapers break as sites change, and nobody can update it by hand
# after sudo is dropped). LibreWolf's default-engine policy is written by
# browser-policies.sh.
#
# Safe to re-run: updates the checkout and rewrites config.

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

info "installing build dependencies..."

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends \
    git ca-certificates curl \
    python3 python3-dev python3-venv \
    build-essential libxslt1-dev zlib1g-dev libffi-dev libssl-dev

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
    runuser -u "$SERVICE_USER" -- git -C "$SRC_DIR" fetch --depth 1 origin master
    runuser -u "$SERVICE_USER" -- git -C "$SRC_DIR" reset --hard origin/master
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
# Managed by spellfree searxng.sh - regenerated on re-run.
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

# ------------------------------------------------------------ weekly update --
info "installing weekly self-update..."
cat > /usr/local/sbin/spellfree-searxng-update <<UPDATER
#!/usr/bin/env bash
# Pull the latest SearXNG and reinstall it into its venv. Runs weekly as root.
set -euo pipefail
cd "${SRC_DIR}"
runuser -u ${SERVICE_USER} -- git fetch --depth 1 origin master
runuser -u ${SERVICE_USER} -- git reset --hard origin/master
runuser -u ${SERVICE_USER} -- env HOME=${SERVICE_HOME} "${VENV_DIR}/bin/pip" install --quiet --use-pep517 --no-build-isolation -e "${SRC_DIR}"
systemctl restart searxng.service
UPDATER
chmod 755 /usr/local/sbin/spellfree-searxng-update
cat > /etc/systemd/system/spellfree-searxng-update.service <<'UNIT'
[Unit]
Description=Update SearXNG
After=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/spellfree-searxng-update
UNIT
cat > /etc/systemd/system/spellfree-searxng-update.timer <<'UNIT'
[Unit]
Description=Update SearXNG weekly
[Timer]
OnCalendar=weekly
Persistent=true
RandomizedDelaySec=1h
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now spellfree-searxng-update.timer >/dev/null

c_grn "SearXNG ready at ${SEARXNG_URL} (safe search: strict, locked; updates weekly)"
