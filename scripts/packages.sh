#!/usr/bin/env bash
# packages.sh: root. Install the apt packages, LibreWolf and Google Chrome.
#
# Env:
#   PKG_INSTALL   space-separated apt package names
#   WITH_LIBREWOLF=1   add the LibreWolf repo (extrepo) and install it
#   WITH_CHROME=1      install Google Chrome from Google's .deb (adds its repo)
#
# Also lets unattended-upgrades update the whole Debian release plus the
# LibreWolf and Chrome repos, so browsers keep getting security fixes after
# sudo is gone.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "run as root" >&2; exit 1; }
export DEBIAN_FRONTEND=noninteractive

echo "==> apt update"
apt-get update -qq

echo "==> base tools"
apt-get install -y -qq ca-certificates curl gpg extrepo unattended-upgrades >/dev/null

if [[ "${WITH_LIBREWOLF:-0}" == 1 ]]; then
    echo "==> LibreWolf (extrepo)"
    extrepo enable librewolf
    apt-get update -qq
    apt-get install -y -qq librewolf
fi

if [[ "${WITH_CHROME:-0}" == 1 ]] && ! dpkg -s google-chrome-stable >/dev/null 2>&1; then
    echo "==> Google Chrome"
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    curl -fsSL --retry 3 -o "$tmp/chrome.deb" \
        https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
    chmod 644 "$tmp/chrome.deb"; chmod 755 "$tmp"
    # The package adds Google's apt repo itself, so updates keep coming.
    apt-get install -y -qq "$tmp/chrome.deb"
fi

# Install one by one so a single missing name doesn't abort the rest.
read -r -a want <<< "${PKG_INSTALL:-}"
if (( ${#want[@]} )); then
    echo "==> installing ${#want[@]} packages"
    if ! apt-get install -y -qq "${want[@]}"; then
        echo "!! bulk install failed, retrying one at a time"
        for p in "${want[@]}"; do
            apt-get install -y -qq "$p" >/dev/null 2>&1 || echo "!! could not install: $p"
        done
    fi
fi

echo "==> unattended-upgrades: all of Debian stable + browser repos"
cat > /etc/apt/apt.conf.d/52spellfree-origins <<'EOF'
// Written by spellfree. After sudo is dropped nobody can run apt by hand,
// so everything that should stay current has to be listed here.
Unattended-Upgrade::Origins-Pattern:: "origin=Debian,codename=${distro_codename}";
Unattended-Upgrade::Origins-Pattern:: "origin=Debian,codename=${distro_codename}-updates";
Unattended-Upgrade::Origins-Pattern:: "origin=Debian,codename=${distro_codename}-security,label=Debian-Security";
Unattended-Upgrade::Origins-Pattern:: "origin=Google LLC";
Unattended-Upgrade::Origins-Pattern:: "site=repo.librewolf.net";
EOF
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
systemctl enable --now apt-daily.timer apt-daily-upgrade.timer >/dev/null 2>&1 || true
echo "packages done"
