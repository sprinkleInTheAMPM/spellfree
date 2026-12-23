#!/usr/bin/env bash
# nightlock-setup.sh — install a root-enforced screen-lock curfew (KDE/logind).
#
#   sudo ./nightlock-setup.sh 11PM 7AM
#   sudo ./nightlock-setup.sh 23:30 06:45 10
#   sudo ./nightlock-setup.sh --uninstall
#
# Installs:
#   /usr/local/sbin/nightlock.sh          watcher daemon (root only)
#   /etc/systemd/system/nightlock.service system service, root only
#
# The daemon drives systemd-logind rather than the session bus, so it needs
# no access to any user's D-Bus and cannot be stopped without root.

set -euo pipefail

BIN=/usr/local/sbin/nightlock.sh
UNIT=/etc/systemd/system/nightlock.service
DEFAULT_GRACE=20

die() { printf 'nightlock-setup: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage:
  sudo nightlock-setup.sh <start> <end> [grace_seconds]
  sudo nightlock-setup.sh --uninstall

  <start>/<end>   11PM | 7am | 23:00 | 6:30AM | 22
  grace_seconds   how long a session may stay unlocked during curfew
                  before it is re-locked (default 20)

Examples:
  sudo nightlock-setup.sh 11PM 7AM
  sudo nightlock-setup.sh 23:30 06:45 10
EOF
}

# "11PM" / "7am" / "6:30AM" / "23:00" / "22"  ->  "23:00" / "07:00" / ...
parse_time() {
    local raw h m ampm
    raw=${1^^}; raw=${raw// /}
    if [[ $raw =~ ^([0-9]{1,2})(:([0-9]{2}))?(AM|PM)$ ]]; then
        h=${BASH_REMATCH[1]}; m=${BASH_REMATCH[3]:-00}; ampm=${BASH_REMATCH[4]}
        (( 10#$h >= 1 && 10#$h <= 12 )) || return 1
        h=$(( 10#$h % 12 ))
        [[ $ampm == PM ]] && h=$(( h + 12 ))
    elif [[ $raw =~ ^([0-9]{1,2})(:([0-9]{2}))?$ ]]; then
        h=${BASH_REMATCH[1]}; m=${BASH_REMATCH[3]:-00}
        (( 10#$h <= 23 )) || return 1
        h=$(( 10#$h ))
    else
        return 1
    fi
    (( 10#$m <= 59 )) || return 1
    printf '%02d:%02d' "$h" "$((10#$m))"
}

# undo whatever a previous run left behind; returns 1 if nothing was installed
remove_existing() {
    [[ -e $UNIT || -e $BIN ]] || return 1
    systemctl disable --now nightlock.service >/dev/null 2>&1 || true
    rm -f "$BIN" "$UNIT"
    systemctl daemon-reload >/dev/null 2>&1 || true
    return 0
}

# ---------------------------------------------------------------- preflight
[[ ${1:-} == -h || ${1:-} == --help ]] && { usage; exit 0; }
(( EUID == 0 )) || { usage; die "must be run as root (sudo)"; }

# ---------------------------------------------------------------- uninstall
if [[ ${1:-} == --uninstall ]]; then
    if remove_existing; then echo "nightlock removed."; else echo "nothing to remove."; fi
    exit 0
fi

# ---------------------------------------------------------------- arguments
(( $# >= 2 && $# <= 3 )) || { usage; exit 2; }

START=$(parse_time "$1") || die "cannot parse start time: $1"
END=$(parse_time "$2")   || die "cannot parse end time: $2"
GRACE=${3:-$DEFAULT_GRACE}
[[ $GRACE =~ ^[0-9]+$ ]] && (( GRACE >= 1 )) || die "grace must be a positive integer: $GRACE"
[[ $START != "$END" ]] || die "start and end must differ"

command -v loginctl >/dev/null || die "loginctl not found — systemd-logind is required"

# a re-run replaces the old install rather than layering on top of it
remove_existing && echo "replacing previous nightlock install"

# ---------------------------------------------------------------- daemon
install -d -m 0755 "$(dirname "$BIN")"
cat > "$BIN" <<'DAEMON'
#!/usr/bin/env bash
# nightlock.sh — keeps graphical sessions locked during a nightly curfew.
# Runs as root under systemd; talks to logind, not to any session bus.
# usage: nightlock.sh HH:MM HH:MM [grace_seconds]

set -uo pipefail

START=${1:-}; END=${2:-}; GRACE=${3:-20}
[[ -n $START && -n $END ]] || { echo "usage: $0 HH:MM HH:MM [grace]" >&2; exit 2; }

POLL=2

to_min() { local t=$1; echo $(( 10#${t%%:*} * 60 + 10#${t##*:} )); }
START_MIN=$(to_min "$START")
END_MIN=$(to_min "$END")

now_min() { local h m; h=$(date +%H); m=$(date +%M); echo $(( 10#$h * 60 + 10#$m )); }

in_curfew() {
    local n; n=$(now_min)
    if (( START_MIN <= END_MIN )); then
        (( n >= START_MIN && n < END_MIN ))
    else
        (( n >= START_MIN || n < END_MIN ))   # window wraps past midnight
    fi
}

# every local graphical session, whoever owns it
graphical_sessions() {
    local id type
    while read -r id _; do
        [[ -n $id ]] || continue
        type=$(loginctl show-session "$id" -p Type --value 2>/dev/null) || continue
        case $type in wayland|x11|mir) printf '%s\n' "$id" ;; esac
    done < <(loginctl list-sessions --no-legend 2>/dev/null)
}

# logind's LockedHint, which the Plasma locker keeps up to date
session_locked() {
    [[ $(loginctl show-session "$1" -p LockedHint --value 2>/dev/null) == yes ]]
}

lock_session() { loginctl lock-session "$1" >/dev/null 2>&1; }

declare -A unlocked_since=()
was_in_curfew=false

while true; do
    if in_curfew; then
        now=$(date +%s)
        if ! $was_in_curfew; then
            was_in_curfew=true          # curfew just began — lock everything
            unlocked_since=()
            while read -r s; do lock_session "$s"; done < <(graphical_sessions)
        else
            while read -r s; do
                if session_locked "$s"; then
                    unset 'unlocked_since[$s]'
                else
                    [[ -v unlocked_since[$s] ]] || unlocked_since[$s]=$now
                    if (( now - unlocked_since[$s] >= GRACE )); then
                        unset 'unlocked_since[$s]'
                        lock_session "$s"
                    fi
                fi
            done < <(graphical_sessions)
        fi
    else
        was_in_curfew=false
        unlocked_since=()
    fi
    sleep "$POLL"
done
DAEMON
chown root:root "$BIN"
chmod 0755 "$BIN"

# ---------------------------------------------------------------- unit
cat > "$UNIT" <<UNITFILE
[Unit]
Description=Screen-lock curfew ($START-$END, ${GRACE}s grace)
After=systemd-logind.service
Wants=systemd-logind.service

[Service]
Type=simple
ExecStart=$BIN $START $END $GRACE
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNITFILE
chown root:root "$UNIT"
chmod 0644 "$UNIT"

# ---------------------------------------------------------------- activate
systemctl daemon-reload
systemctl enable --now nightlock.service
echo "nightlock active: $START-$END, re-locks ${GRACE}s after any unlock."

cat <<EOF

  status    systemctl status nightlock.service
  pause     sudo systemctl stop nightlock.service
  off       sudo systemctl disable --now nightlock.service
  change    sudo $0 <start> <end> [grace]
  remove    sudo $0 --uninstall
EOF
