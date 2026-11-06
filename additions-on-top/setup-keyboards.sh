#!/usr/bin/env bash
#
# setup-keyboards.sh
#
# Fresh Debian 13 + KDE Plasma 6 install. Sets up exactly three inputs:
#
#     English (US)  ->  Serbian Latin  ->  Japanese (Mozc)
#
# cycled with Alt+Shift.
#
# Japanese needs an input method engine (fcitx5 + Mozc), not just a keyboard
# layout, and once fcitx5 is running it wants to own layout switching. So all
# three live in fcitx5 and Plasma's own layout settings are left alone.
#
# Usage, from inside your Plasma session:
#
#     bash setup-keyboards.sh            # do the setup, then log out and in
#     bash setup-keyboards.sh --check    # report what is live, change nothing
#
# Options:
#     SESSION=x11|wayland   override session detection
#     SKIP_INSTALL=1        skip apt

set -euo pipefail

CFG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
FCITX_DIR="$CFG_DIR/fcitx5"

IM_EN="keyboard-us"
IM_SR="keyboard-rs-latin"     # fcitx5 names layouts keyboard-<layout>-<variant>
IM_JA="mozc"

die()  { printf '\nError: %s\n' "$*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '    !! %s\n' "$*"; }

running() { pgrep -x fcitx5 >/dev/null 2>&1; }

[ "$(id -u)" -ne 0 ] || die "run this as your normal user, not with sudo"

# ------------------------------------------------------ session detection ---

session="${SESSION:-${XDG_SESSION_TYPE:-}}"
if [ -z "$session" ]; then
    if pgrep -x kwin_wayland >/dev/null 2>&1; then session="wayland"; else session="x11"; fi
fi

# ================================================================= --check ==

if [ "${1:-}" = "--check" ]; then
    step "Status"
    printf '    session        : %s\n' "$session"
    printf '    fcitx5         : %s\n' "$(fcitx5 --version 2>/dev/null | head -1 || echo 'not installed')"
    printf '    running        : %s\n' "$(running && echo yes || echo no)"
    printf '    XMODIFIERS     : %s\n' "${XMODIFIERS:-(unset)}"
    printf '    QT_IM_MODULE   : %s\n' "${QT_IM_MODULE:-(unset)}"
    printf '    GTK_IM_MODULE  : %s\n' "${GTK_IM_MODULE:-(unset)}"
    if command -v gdbus >/dev/null 2>&1 && running; then
        printf '    input methods  : '
        gdbus call --session --dest org.fcitx.Fcitx5 --object-path /controller \
            --method org.fcitx.Fcitx.Controller1.InputMethodGroupInfo "Default" 2>/dev/null \
            | tr ',' '\n' | grep -o "'[a-zA-Z0-9_-]*'" | tr -d "'" | grep -v '^$' \
            | tail -n +2 | paste -sd' ' - || printf '(could not ask fcitx5)\n'
    elif [ -f "$FCITX_DIR/profile" ]; then
        printf '    input methods  : %s\n' "$(sed -n 's/^Name=//p' "$FCITX_DIR/profile" | tail -n +2 | paste -sd' ' -)"
    else
        printf '    input methods  : (no profile yet)\n'
    fi
    printf '\n    Expected: %s %s %s\n\n' "$IM_EN" "$IM_SR" "$IM_JA"
    exit 0
fi

step "Setting up for a $session session"

# =============================================================== packages ===

if [ "${SKIP_INSTALL:-0}" != "1" ]; then
    step "Installing packages"

    want="fcitx5 fcitx5-mozc"
    for p in fcitx5-config-qt kde-config-fcitx5 fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 \
             fcitx5-frontend-qt5 fcitx5-frontend-qt6 fcitx5-modules mozc-utils-gui \
             fonts-noto-cjk libglib2.0-bin; do
        if apt-cache show "$p" >/dev/null 2>&1; then
            want="$want $p"
        else
            info "not in your repos, skipping: $p"
        fi
    done

    info "sudo password needed for apt"
    sudo apt-get update
    # shellcheck disable=SC2086
    sudo apt-get install -y $want
fi

command -v fcitx5 >/dev/null 2>&1 || die "fcitx5 did not install"
[ -f /usr/share/fcitx5/inputmethod/mozc.conf ] || warn "fcitx5-mozc missing -- Japanese will not appear"
grep -q 'xkb_symbols "latin"' /usr/share/X11/xkb/symbols/rs 2>/dev/null \
    || warn "the Serbian Latin xkb variant is missing -- is xkb-data installed?"

# fcitx5 rewrites its profile from memory while running, so anything written
# underneath it gets lost. It should not be running yet on a fresh install,
# but stop it anyway so this script is safe to re-run.
if running; then
    fcitx5-remote -e >/dev/null 2>&1 || pkill -x fcitx5 || true
    sleep 1
    info "stopped the running fcitx5 so config can be written"
fi

# ========================================================= input methods ====

step "Defining the three inputs"

mkdir -p "$FCITX_DIR/conf"

cat > "$FCITX_DIR/profile" <<EOF
[Groups/0]
Name=Default
Default Layout=us
DefaultIM=$IM_JA

[Groups/0/Items/0]
Name=$IM_EN
Layout=

[Groups/0/Items/1]
Name=$IM_SR
Layout=

[Groups/0/Items/2]
Name=$IM_JA
Layout=

[GroupOrder]
0=Default
EOF
info "$IM_EN -> $IM_SR -> $IM_JA"

# ================================================================ hotkeys ===

step "Hotkeys"

cat > "$FCITX_DIR/config" <<'EOF'
[Hotkey]
EnumerateWithTriggerKeys=True
EnumerateSkipFirst=False

[Hotkey/TriggerKeys]
0=Control+space

[Hotkey/EnumerateForwardKeys]
0=Alt+Shift_L

[Hotkey/EnumerateBackwardKeys]
0=Alt+Shift_R

[Behavior]
ActiveByDefault=False
EOF
info "Alt+Shift cycles forward, Alt+RightShift back, Ctrl+Space toggles Japanese"

# Start Mozc composing hiragana immediately instead of sitting in Direct mode
# typing plain latin until you press another key.
cat > "$FCITX_DIR/conf/mozc.conf" <<'EOF'
InitialMode=Hiragana
Vertical=True
EOF
info "Mozc starts in hiragana"

# ================================================== environment variables ===

step "Environment"

mkdir -p "$CFG_DIR/environment.d" "$CFG_DIR/plasma-workspace/env"

if [ "$session" = "wayland" ]; then
    # Wayland apps reach fcitx5 through the compositor's text-input protocol,
    # which works better than the IM modules. XMODIFIERS is still needed by
    # XWayland apps.
    env_body='XMODIFIERS=@im=fcitx'
else
    env_body='GTK_IM_MODULE=fcitx
QT_IM_MODULE=fcitx
XMODIFIERS=@im=fcitx'
fi

printf '# setup-keyboards.sh (%s session)\n%s\n' "$session" "$env_body" \
    > "$CFG_DIR/environment.d/10-fcitx5.conf"
{ printf '#!/bin/sh\n'; printf '%s\n' "$env_body" | sed 's/^/export /'; } \
    > "$CFG_DIR/plasma-workspace/env/fcitx5.sh"
chmod +x "$CFG_DIR/plasma-workspace/env/fcitx5.sh"
info "$(printf '%s' "$env_body" | paste -sd' ' -)"

# ================================================================ startup ===

step "Startup"

AUTOSTART="$CFG_DIR/autostart/org.fcitx.Fcitx5.desktop"
SYS_AUTOSTART="/etc/xdg/autostart/org.fcitx.Fcitx5.desktop"
KWRITE="$(command -v kwriteconfig6 || command -v kwriteconfig5 || true)"
mkdir -p "$CFG_DIR/autostart"

if [ "$session" = "wayland" ]; then
    # On Plasma Wayland the compositor has to launch the input method itself,
    # or fcitx5 cannot receive keys from native Wayland apps.
    vk=""
    for f in /usr/share/applications/org.fcitx.Fcitx5.desktop \
             /usr/share/applications/fcitx5-wayland-launcher.desktop; do
        if [ -f "$f" ] && grep -qi '^X-KDE-Wayland-VirtualKeyboard *= *true' "$f"; then
            vk="$f"; break
        fi
    done
    if [ -n "$vk" ] && [ -n "$KWRITE" ]; then
        "$KWRITE" --file kwinrc --group Wayland --key InputMethod "$vk"
        info "KWin will launch fcitx5"
    else
        warn "set System Settings -> Keyboard -> Virtual Keyboard -> Fcitx 5 by hand"
    fi
    # KWin owns the process, so suppress the duplicate autostart copy.
    if [ -f "$SYS_AUTOSTART" ]; then
        printf '[Desktop Entry]\nType=Application\nName=Fcitx 5\nExec=fcitx5\nHidden=true\n' > "$AUTOSTART"
        info "disabled the duplicate XDG autostart entry"
    fi
else
    rm -f "$AUTOSTART"
    if [ -f "$SYS_AUTOSTART" ]; then
        info "using the system autostart entry"
    else
        printf '[Desktop Entry]\nType=Application\nName=Fcitx 5\nExec=fcitx5 -d\n' > "$AUTOSTART"
        info "created $AUTOSTART"
    fi
    if [ -f /usr/share/im-config/data/21_fcitx5.rc ] && command -v im-config >/dev/null 2>&1; then
        im-config -n fcitx5 >/dev/null 2>&1 && info "im-config set to fcitx5" || true
    fi
fi

# ================================================================= finish ===

cat <<'EOF'

------------------------------------------------------------------
Done. Log out and back in now -- the environment variables and
fcitx5 itself only start with a new session.

Then in any text field:

  Alt+Shift        English -> Serbian Latin -> Japanese -> English
  Alt+RightShift   the other way round
  Ctrl+Space       straight to Japanese and back
  tray icon        click to pick one directly

Japanese: type romaji, it becomes hiragana. Space converts to kanji
and cycles candidates, Enter commits, Esc drops back to hiragana,
F7 forces katakana.

Serbian Latin is QWERTZ, with  [ = š   ] = đ   ; = č   ' = ć   \ = ž

Verify after logging back in:

    bash setup-keyboards.sh --check

One habit to keep: add future layouts in fcitx5-configtool, not in
System Settings -> Keyboard. Plasma's layout list and fcitx5 both
try to drive the keyboard, and only one of them can win.
------------------------------------------------------------------
EOF
