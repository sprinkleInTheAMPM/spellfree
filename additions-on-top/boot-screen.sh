#!/usr/bin/env bash
#
# boot-screen.sh — quiet, graphical boot for Debian
#
#   Hides the GRUB menu, silences kernel/systemd boot messages, and installs
#   a Plymouth splash screen. Every change is reversible.
#
# Usage:
#   sudo ./boot-screen.sh                  # quiet boot + splash (theme: spinner)
#   sudo ./boot-screen.sh --theme joy      # pick a different theme
#   sudo ./boot-screen.sh --no-splash      # quiet boot only, no Plymouth
#   sudo ./boot-screen.sh --keep-menu      # leave the GRUB menu visible
#   sudo ./boot-screen.sh --list-themes    # show installed themes and exit
#   sudo ./boot-screen.sh --revert         # restore the last backup
#

# Debian's /bin/sh is dash, which doesn't understand [[ ]], $EUID or pipefail.
# If someone runs `sh boot-screen.sh`, hand off to bash instead of failing.
# Keep this block POSIX-clean.
if [ -z "${BASH_VERSION:-}" ]; then
    exec bash "$0" "$@"
fi

set -euo pipefail

GRUB_FILE="/etc/default/grub"
THEME=""                                                 # empty = auto-pick
THEME_PREFS=(joy softwaves moonlight spinner lines details)
DO_SPLASH=1
HIDE_MENU=1
ACTION="apply"

# ---------------------------------------------------------------- helpers ---

c_info()  { printf '\033[1;34m::\033[0m %s\n' "$*"; }
c_ok()    { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
c_warn()  { printf '\033[1;33m!!\033[0m %s\n' "$*"; }
c_die()   { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; exit 1; }

# Set KEY=VALUE in /etc/default/grub, whether the line is present,
# commented out, or missing entirely.
set_grub_var() {
    local key="$1" value="$2"
    if grep -qE "^[[:space:]]*${key}=" "$GRUB_FILE"; then
        sed -i -E "s|^[[:space:]]*${key}=.*|${key}=${value}|" "$GRUB_FILE"
    elif grep -qE "^[[:space:]]*#[[:space:]]*${key}=" "$GRUB_FILE"; then
        sed -i -E "s|^[[:space:]]*#[[:space:]]*${key}=.*|${key}=${value}|" "$GRUB_FILE"
    else
        printf '%s=%s\n' "$key" "$value" >> "$GRUB_FILE"
    fi
}

# Is $1 present in the newline-separated list $2? Pure bash: no pipeline, so
# no SIGPIPE surprises under `set -o pipefail`.
theme_available() {
    [[ $'\n'"$2"$'\n' == *$'\n'"$1"$'\n'* ]]
}

# ------------------------------------------------------------------ flags ---

while [[ $# -gt 0 ]]; do
    case "$1" in
        --theme)       THEME="${2:-}"; [[ -n "$THEME" ]] || c_die "--theme needs a name"; shift 2 ;;
        --no-splash)   DO_SPLASH=0; shift ;;
        --keep-menu)   HIDE_MENU=0; shift ;;
        --list-themes) ACTION="list"; shift ;;
        --revert)      ACTION="revert"; shift ;;
        -h|--help)     sed -n '2,20p' "$0" | sed 's/^# \?//'; exit 0 ;;
        *)             c_die "unknown option: $1  (try --help)" ;;
    esac
done

[[ $EUID -eq 0 ]] || c_die "This needs root. Run: sudo $0 $*"
[[ -f "$GRUB_FILE" ]] || c_die "$GRUB_FILE not found — is this a GRUB system?"

# ------------------------------------------------------------ list themes ---

if [[ "$ACTION" == "list" ]]; then
    if command -v plymouth-set-default-theme >/dev/null 2>&1; then
        plymouth-set-default-theme --list
    else
        c_warn "Plymouth isn't installed yet, so there are no themes to list."
        c_info "Run this script without --list-themes to install it."
    fi
    exit 0
fi

# ----------------------------------------------------------------- revert ---

if [[ "$ACTION" == "revert" ]]; then
    latest="$(ls -1t "${GRUB_FILE}".bak.* 2>/dev/null | head -n1 || true)"
    [[ -n "$latest" ]] || c_die "No backup found. Nothing to revert."
    cp -a "$latest" "$GRUB_FILE"
    c_ok "Restored $GRUB_FILE from $(basename "$latest")"
    update-grub
    c_ok "Done. Reboot to see the original boot behaviour."
    exit 0
fi

# ------------------------------------------------------------------ backup ---

BACKUP="${GRUB_FILE}.bak.$(date +%Y%m%d-%H%M%S)"
cp -a "$GRUB_FILE" "$BACKUP"
c_ok "Backed up config to $BACKUP"

# --------------------------------------------------------------- plymouth ---

if [[ $DO_SPLASH -eq 1 ]]; then
    if ! dpkg -s plymouth >/dev/null 2>&1; then
        c_info "Installing plymouth and plymouth-themes..."
        export DEBIAN_FRONTEND=noninteractive
        apt-get install -y plymouth plymouth-themes \
            || { apt-get update && apt-get install -y plymouth plymouth-themes; } \
            || c_die "Package install failed — check your network or apt sources."
    else
        c_info "Plymouth is already installed."
    fi

    # Read the theme list once. `|| true` because the command exits non-zero
    # on some setups, and `set -e` would otherwise kill us here.
    THEMES="$(plymouth-set-default-theme --list 2>/dev/null || true)"
    [[ -n "$THEMES" ]] || c_die "Plymouth is installed but ships no themes. Try: apt install plymouth-themes"

    if [[ -z "$THEME" ]]; then
        # No --theme given: take the first preferred theme that exists here.
        for candidate in "${THEME_PREFS[@]}"; do
            if theme_available "$candidate" "$THEMES"; then
                THEME="$candidate"
                break
            fi
        done
        # Still nothing? Fall back to whatever the first installed theme is.
        [[ -n "$THEME" ]] || THEME="${THEMES%%$'\n'*}"
        c_info "Auto-selected theme '$THEME'."
    elif ! theme_available "$THEME" "$THEMES"; then
        c_warn "Theme '$THEME' isn't installed. Available themes:"
        printf '     %s\n' $THEMES
        c_die "Re-run with --theme <name> using one of the above."
    fi
fi

# ------------------------------------------------------------- grub config ---

CMDLINE="quiet loglevel=3 systemd.show_status=false rd.systemd.show_status=false"
[[ $DO_SPLASH -eq 1 ]] && CMDLINE="$CMDLINE splash"

c_info "Writing boot options..."
set_grub_var "GRUB_CMDLINE_LINUX_DEFAULT" "\"$CMDLINE\""

if [[ $HIDE_MENU -eq 1 ]]; then
    set_grub_var "GRUB_TIMEOUT" "0"
    set_grub_var "GRUB_TIMEOUT_STYLE" "hidden"
    # If a boot fails, show the menu for 10s next time instead of hanging silently.
    set_grub_var "GRUB_RECORDFAIL_TIMEOUT" "10"
else
    set_grub_var "GRUB_TIMEOUT_STYLE" "menu"
fi

# -------------------------------------------------------------- dual boot ---

if command -v os-prober >/dev/null 2>&1 && [[ $HIDE_MENU -eq 1 ]]; then
    if os-prober 2>/dev/null | grep -qi 'windows\|darwin'; then
        c_warn "Another operating system was detected on this machine."
        c_warn "The menu is now hidden — hold SHIFT (BIOS) or tap ESC (UEFI) to reach it,"
        c_warn "or re-run with --keep-menu if you'd rather leave it visible."
    fi
fi

# --------------------------------------------------------------- generate ---

c_info "Regenerating GRUB configuration..."
update-grub

if [[ $DO_SPLASH -eq 1 ]]; then
    c_info "Applying theme '$THEME' and rebuilding the initramfs (this takes a moment)..."
    plymouth-set-default-theme -R "$THEME"
else
    c_info "Rebuilding the initramfs..."
    update-initramfs -u
fi

# ----------------------------------------------------------------- summary ---

echo
c_ok "All done."
echo "     Boot messages : hidden"
echo "     GRUB menu     : $([[ $HIDE_MENU -eq 1 ]] && echo 'hidden (hold SHIFT / tap ESC to show)' || echo 'visible')"
echo "     Splash screen : $([[ $DO_SPLASH -eq 1 ]] && echo "$THEME" || echo 'none')"
echo "     Backup        : $BACKUP"
echo
echo "     Reboot to see the result."
echo "     To undo everything:  sudo $0 --revert"
