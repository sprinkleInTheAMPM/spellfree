#!/usr/bin/env bash
# dev-tools.sh: run as the desktop user. Everything lands in $HOME, so it can
# all be updated without root, also after sudo is dropped.
#
#   * mise, with the tools in MISE_TOOLS (e.g. "rust node@lts neovim godot")
#   * LazyVim with the Rust/TOML/debug/test extras      (WITH_LAZYVIM=1)
#   * Ghostty (AppImage), set as KDE's default terminal  (WITH_GHOSTTY=1)
#
# Update later with:  mise upgrade   (and `mise self-update`)
set -euo pipefail
[[ $EUID -ne 0 ]] || { echo "run as the desktop user, not root" >&2; exit 1; }

BIN="$HOME/.local/bin"
SHIMS="$HOME/.local/share/mise/shims"
APPS="$HOME/.local/share/applications"
mkdir -p "$BIN" "$APPS"
export PATH="$SHIMS:$BIN:$PATH"

# ------------------------------------------------------------------- mise --
if ! command -v mise >/dev/null; then
    echo "==> installing mise"
    curl -fsSL https://mise.run | MISE_INSTALL_PATH="$BIN/mise" sh
fi
mise --version

# Shell + desktop session both see mise tools.
grep -q 'mise activate bash' "$HOME/.bashrc" 2>/dev/null || \
    printf '\n# mise (dev tools)\neval "$(%s activate bash)"\n' "$BIN/mise" >> "$HOME/.bashrc"
mkdir -p "$HOME/.config/plasma-workspace/env"
printf '#!/bin/sh\n# mise shims for apps started from the menu\nexport PATH="%s:%s:$PATH"\n' "$SHIMS" "$BIN" \
    > "$HOME/.config/plasma-workspace/env/mise.sh"
chmod +x "$HOME/.config/plasma-workspace/env/mise.sh"

if [[ -n "${MISE_TOOLS:-}" ]]; then
    echo "==> mise tools: $MISE_TOOLS"
    # shellcheck disable=SC2086
    mise use -g --yes $MISE_TOOLS
    mise reshim
fi

if mise which rustup >/dev/null 2>&1 || command -v rustup >/dev/null; then
    echo "==> rust components"
    rustup component add rust-analyzer clippy rustfmt >/dev/null 2>&1 || true
fi

if command -v godot >/dev/null; then
    curl -fsSL -o "$HOME/.local/share/icons/godot.svg" --create-dirs \
        https://raw.githubusercontent.com/godotengine/godot/master/icon.svg || true
    cat > "$APPS/godot.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Godot Engine
Exec=$SHIMS/godot %f
Icon=$HOME/.local/share/icons/godot.svg
Categories=Development;IDE;
EOF
fi

# --------------------------------------------------------------- LazyVim --
if [[ "${WITH_LAZYVIM:-0}" == 1 ]]; then
    command -v nvim >/dev/null || { echo "neovim missing: add it to MISE_TOOLS" >&2; exit 1; }
    if [[ ! -e "$HOME/.config/nvim" ]]; then
        echo "==> LazyVim starter"
        git clone --depth 1 https://github.com/LazyVim/starter "$HOME/.config/nvim"
        rm -rf "$HOME/.config/nvim/.git"
        cat > "$HOME/.config/nvim/lazyvim.json" <<'EOF'
{
  "extras": [
    "lazyvim.plugins.extras.lang.rust",
    "lazyvim.plugins.extras.lang.toml",
    "lazyvim.plugins.extras.dap.core",
    "lazyvim.plugins.extras.test.core"
  ],
  "news": {},
  "version": 8
}
EOF
    else
        echo "==> ~/.config/nvim exists, leaving your config alone"
    fi
    echo "==> installing plugins (headless)"
    timeout 600 nvim --headless "+Lazy! sync" +qa >/dev/null 2>&1 || echo "!! plugin sync incomplete; it finishes on first launch"
fi

# --------------------------------------------------------------- Ghostty --
if [[ "${WITH_GHOSTTY:-0}" == 1 ]]; then
    echo "==> Ghostty"
    if ! command -v ghostty >/dev/null; then
        # Community AppImage linked from ghostty.org. Fetch the latest
        # x86_64 asset from its GitHub releases.
        url=$(curl -fsSL https://api.github.com/repos/pkgforge-dev/ghostty-appimage/releases/latest \
              | grep -oE '"browser_download_url": *"[^"]*x86_64[^"]*\.AppImage"' \
              | head -1 | sed -E 's/.*"(https[^"]+)"/\1/')
        [[ -n $url ]] || { echo "could not find the Ghostty AppImage" >&2; exit 1; }
        curl -fL --retry 3 -o "$BIN/ghostty.tmp" "$url"
        chmod +x "$BIN/ghostty.tmp"
        mv "$BIN/ghostty.tmp" "$BIN/ghostty"
    fi
    # Don't execute it here: the AppImage runtime can leave a mount helper
    # running that keeps our output pipe open. Check the file instead.
    head -c 4 "$BIN/ghostty" | grep -q "ELF" || { echo "Ghostty download is not an executable" >&2; exit 1; }
    echo "Ghostty installed at $BIN/ghostty"
    cat > "$APPS/com.mitchellh.ghostty.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Ghostty
Comment=Terminal emulator
Exec=$BIN/ghostty
Icon=utilities-terminal
Terminal=false
Categories=System;TerminalEmulator;
StartupWMClass=com.mitchellh.ghostty
EOF
    # Default terminal for Dolphin's "Open Terminal" and friends.
    kwriteconfig6 --file kdeglobals --group General --key TerminalApplication "$BIN/ghostty"
    kwriteconfig6 --file kdeglobals --group General --key TerminalService com.mitchellh.ghostty.desktop
fi
update-desktop-database "$APPS" 2>/dev/null || true
echo "dev-tools done"
