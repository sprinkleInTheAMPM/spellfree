#!/usr/bin/env bash
#
# librewolf-setup.sh — install + usability-first config for LibreWolf on Debian
#
# This DELIBERATELY strips LibreWolf's aggressive active-privacy layer
# (RFP, letterboxing, clear-on-shutdown) in favor of a browser that just works.
# You keep the build-level wins that don't cause breakage: no telemetry, no
# Pocket/ads/nags, uBlock Origin preinstalled, hardened defaults, private search.
# You give up: strong anti-fingerprinting and cross-session cookie wiping.
#
# Re-runnable. Writes librewolf.overrides.cfg to every path LibreWolf might
# read (legacy ~/.librewolf and XDG ~/.config/librewolf layouts).

set -euo pipefail

# ---- 1. install LibreWolf from the official repo --------------------------
# Skips if already installed. Method: https://librewolf.net/installation/debian/
if ! command -v librewolf >/dev/null 2>&1; then
  echo ">> Installing LibreWolf via extrepo…"
  sudo apt update
  sudo apt install -y extrepo
  sudo extrepo enable librewolf
  sudo apt update
  sudo apt install -y librewolf
fi

# ---- 2. the config --------------------------------------------------------
read -r -d '' OVERRIDES <<'EOF' || true
// ===================== managed by librewolf-setup.sh =====================
// Usability-first. Privacy-heavy LibreWolf defaults are turned OFF here.

/** [BEHAVIOR / QUALITY OF LIFE] */
defaultPref("middlemouse.paste",               false); // no middle-click paste-dump
// defaultPref("general.autoScroll",           false); // uncomment to kill middle-click autoscroll too
defaultPref("browser.download.useDownloadDir", true);  // stop asking where to save every file

/** [FINGERPRINTING — OFF] kills the gray letterbox bars, the en-US locale
 *  forcing, the UTC clock, forced light mode, striped canvas, and the
 *  Netflix breakage. Falls back to the lighter FPP + uBlock. */
defaultPref("privacy.resistFingerprinting",              false);
defaultPref("privacy.resistFingerprinting.letterboxing", false);
defaultPref("privacy.fingerprintingProtection",          true);   // lighter replacement
defaultPref("javascript.use_us_english_locale",          false);
defaultPref("intl.accept_languages",                     "en-US, en"); // add your language(s)

/** [WEBGL — ON] fixes Figma & other WebGL apps */
defaultPref("librewolf.webgl.prompt",          false);
defaultPref("webgl.disabled",                  false);
// defaultPref("webgl.force-enabled",          true);  // uncomment only if a blocklisted GPU still refuses

/** [DRM / STREAMING — ON] Netflix, Spotify, Prime, HBO, Udemy, etc. */
defaultPref("media.eme.enabled",               true);  // master DRM switch
defaultPref("media.gmp-provider.enabled",      true);  // allow Widevine/OpenH264 to download
defaultPref("media.gmp-gmpopenh264.enabled",   true);
defaultPref("media.gmp-manager.url",
  "https://aus5.mozilla.org/update/3/GMP/%VERSION%/%BUILD_ID%/%BUILD_TARGET%/%LOCALE%/%CHANNEL%/%OS_VERSION%/%DISTRIBUTION%/%DISTRIBUTION_VERSION%/update.xml");

/** [SESSION — no wipe on close] stay logged in across restarts */
defaultPref("privacy.sanitize.sanitizeOnShutdown",          false);
defaultPref("privacy.clearOnShutdown.cookies",              false);
defaultPref("privacy.clearOnShutdown.offlineApps",          false);
defaultPref("privacy.clearOnShutdown_v2.cookiesAndStorage", false);

// ======================= end managed block ==============================
EOF

# ---- 3. write it to every candidate location ------------------------------
CANDIDATES=(
  "$HOME/.librewolf/librewolf.overrides.cfg"
  "$HOME/.librewolf/librewolf/librewolf.overrides.cfg"
  "$HOME/.config/librewolf/librewolf/librewolf.overrides.cfg"
)
[ -n "${XDG_CONFIG_HOME:-}" ] && \
  CANDIDATES+=("$XDG_CONFIG_HOME/librewolf/librewolf/librewolf.overrides.cfg")

for f in "${CANDIDATES[@]}"; do
  mkdir -p "$(dirname "$f")"
  printf '%s\n' "$OVERRIDES" > "$f"
  echo "wrote $f"
done

echo
echo ">> Done. Fully quit LibreWolf (every window) and reopen it."
echo ">> If prefs don't take: about:config > 'autoadmin.global_config_url'"
echo ">> shows the exact path LibreWolf reads — make sure the file is there."
echo ">> DRM: the Widevine plugin downloads on first visit to a DRM site;"
echo ">> give it a few seconds and reload once."
