#!/usr/bin/env bash
# remove-apps.sh: root. Purge unwanted apps without breaking Plasma.
#
# Env:
#   PKG_REMOVE   space-separated package names or globs (e.g. 'libreoffice*')
#   NEED_BEFORE  optional "pkg:command" pairs; the package is only removed once
#                <command> exists for TARGET_USER, e.g. "konsole:ghostty"
#   TARGET_USER  the desktop user (for the command lookup above)
#
# Removing e.g. kate also removes the kde-standard metapackage, and a later
# `apt autoremove` would then take everything only it was holding, including
# network and sound applets. So every package those metapackages pull in that
# we keep is marked manual first.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "run as root" >&2; exit 1; }
export DEBIAN_FRONTEND=noninteractive

METAS=(task-desktop task-kde-desktop kde-standard kde-plasma-desktop kde-baseapps kdeaccessibility)

installed() { dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null | grep -qx installed; }

# Expand names/globs to the packages actually installed.
targets=()
for pat in ${PKG_REMOVE:-}; do
    while read -r name status; do
        [[ $status == installed ]] && targets+=("$name")
    done < <(dpkg-query -W -f='${Package} ${db:Status-Status}\n' "$pat" 2>/dev/null || true)
done

# Hold back packages whose replacement isn't there yet (konsole before ghostty).
home=$(getent passwd "${TARGET_USER:-}" | cut -d: -f6 || true)
for pair in ${NEED_BEFORE:-}; do
    pkg=${pair%%:*}; cmd=${pair#*:}
    if ! PATH="$home/.local/bin:$home/.local/share/mise/shims:$PATH" command -v "$cmd" >/dev/null; then
        echo "!! keeping $pkg: $cmd is not installed yet"
        kept=()
        for t in "${targets[@]}"; do [[ $t == "$pkg" ]] || kept+=("$t"); done
        targets=("${kept[@]}")
    fi
done
(( ${#targets[@]} )) && mapfile -t targets < <(printf '%s\n' "${targets[@]}" | sort -u)

if (( ${#targets[@]} == 0 )); then
    echo "nothing to remove"
else
    declare -A doomed=()
    for t in "${targets[@]}"; do doomed[$t]=1; done
    keep=()
    for m in "${METAS[@]}"; do
        while read -r dep; do
            [[ -n ${doomed[$dep]:-} ]] && continue
            installed "$dep" && keep+=("$dep")
        done < <(apt-cache depends --no-pre-depends --no-suggests --no-conflicts \
                   --no-breaks --no-replaces --no-enhances "$m" 2>/dev/null \
                 | awk '/^ +(Depends|Recommends):/ {print $2}' | grep -v '^<')
    done
    (( ${#keep[@]} )) && apt-mark manual "${keep[@]}" >/dev/null
    echo "==> protected ${#keep[@]} desktop packages from autoremove"

    echo "==> purging: ${targets[*]}"
    apt-get purge -y -qq "${targets[@]}"
    apt-get autoremove --purge -y -qq
fi

echo "==> blocking app stores (flatpak, snap, Discover) from ever being installed"
cat > /etc/apt/preferences.d/spellfree-no-app-stores <<'EOF'
# Written by spellfree: user-mode app stores would bypass the blocks.
Package: flatpak snapd plasma-discover plasma-discover-backend-flatpak plasma-discover-backend-snap gnome-software
Pin: release *
Pin-Priority: -1
EOF
echo "remove-apps done"
