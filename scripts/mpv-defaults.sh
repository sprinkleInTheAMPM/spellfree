#!/usr/bin/env bash
# mpv-defaults.sh: run as the desktop user. mpv opens images, GIFs, video and
# audio, and always loops.
set -euo pipefail
[[ $EUID -ne 0 ]] || { echo "run as the desktop user, not root" >&2; exit 1; }
command -v mpv >/dev/null || { echo "mpv is not installed" >&2; exit 1; }

mkdir -p "$HOME/.config/mpv"
cat > "$HOME/.config/mpv/mpv.conf" <<'EOF'
# Written by spellfree mpv-defaults.sh
loop-file=inf                 # loop every file: video, music, GIFs
image-display-duration=inf    # images stay up instead of closing
keep-open=yes
autofit-larger=90%x90%        # big images/videos fit on screen
EOF

desktop=/usr/share/applications/mpv.desktop
[[ -f $desktop ]] || { echo "mpv.desktop missing" >&2; exit 1; }

# Everything mpv declares (audio/video), plus the usual image types.
mapfile -t types < <(sed -n 's/^MimeType=//p' "$desktop" | tr ';' '\n' | grep -v '^$')
types+=(image/png image/jpeg image/gif image/webp image/bmp image/tiff image/avif image/heif image/jxl)
# Written straight into ~/.config/mimeapps.list with KDE's own tool
# (xdg-mime works too but prints a qtpaths warning per type on KDE).
for t in "${types[@]}"; do
    kwriteconfig6 --file mimeapps.list --group "Default Applications" --key "$t" mpv.desktop
done
echo "mpv is the default for ${#types[@]} file types (looping on)"
