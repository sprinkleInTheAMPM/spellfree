#!/usr/bin/env bash
#
# install-nvim-lazyvim-rust.sh
#
#   One script, three things, system-wide on Debian:
#
#     1. Neovim      official release tarball into /opt, wrapper in /usr/local/bin
#     2. LazyVim     a fully populated profile (plugins, parsers, LSP servers)
#                    built once as root and copied into each user's home on their
#                    first launch — no per-user install, no network needed
#     3. Rust        rustup into /opt/rust shared by everyone, plus the LazyVim
#                    rust/toml/dap/test extras wired up to match
#
#   Usage:  sudo ./install-nvim-lazyvim-rust.sh
#           sudo ./install-nvim-lazyvim-rust.sh --nightly --seed-existing
#
#   Safe to re-run: it rebuilds the shared profile and then tops up every user
#   who already has one, without touching their own config.
#
#   To remove:  rm -rf /opt/nvim* /opt/rust /usr/local/share/lazyvim \
#                      /usr/local/lib/lazyvim /etc/profile.d/{rust,nvim-editor}.sh
#               and the /usr/local/bin entries listed at the end of a run.
#
set -Eeuo pipefail

# ---------------------------------------------------------------- settings --
NVIM_VERSION="${NVIM_VERSION:-stable}"            # stable | nightly | v0.11.2
OPT_DIR="${OPT_DIR:-/opt}"
GOLDEN="${GOLDEN:-/usr/local/share/lazyvim}"
MASON_ROOT="${MASON_ROOT:-$GOLDEN/mason}"         # shared, absolute, all users
STARTER_REPO="${STARTER_REPO:-https://github.com/LazyVim/starter}"

RUST_PREFIX="${RUST_PREFIX:-/opt/rust}"
RUSTUP_HOME_DIR="$RUST_PREFIX/rustup"
CARGO_HOME_DIR="$RUST_PREFIX/cargo"
TOOLCHAIN="${TOOLCHAIN:-stable}"
RUST_COMPONENTS="${RUST_COMPONENTS:-rust-src rust-analyzer clippy rustfmt}"
CARGO_TOOLS="${CARGO_TOOLS:-cargo-nextest cargo-watch cargo-edit cargo-expand bacon cargo-audit}"

MASON_PACKAGES="${MASON_PACKAGES:-lua-language-server stylua shfmt bash-language-server}"
TS_PARSERS="${TS_PARSERS:-bash c diff html javascript json jsonc lua luadoc markdown markdown_inline python query regex toml tsx typescript vim vimdoc xml yaml}"
TS_CLI_VERSION="${TS_CLI_VERSION:-v0.26.12}"   # see the note at the download step

DO_RUST=1            # rust toolchain AND the editor extras
DO_TOOLCHAIN=1       # just the rustup half
DO_TOOLS=1
DO_DAP=1
DO_TEST=1
DO_MASON=1
DO_TREESITTER=1
DO_SEED_EXISTING=0
DO_EDITOR_DEFAULT=1
DISABLE_UPDATE_CHECKER=1
ADD_NIGHTLY=0

BUILD_DIR=""
SHIMS=""
RUSTC_VER=""
# ---------------------------------------------------------------------------

c_g=$'\033[1;32m'; c_y=$'\033[1;33m'; c_r=$'\033[1;31m'; c_b=$'\033[1m'; c_0=$'\033[0m'
log()  { printf '%s==>%s %s\n' "$c_g" "$c_0" "$*"; }
sub()  { printf '    %s\n' "$*"; }
warn() { printf '%s !!%s %s\n' "$c_y" "$c_0" "$*" >&2; }
die()  { printf '%s xx%s %s\n' "$c_r" "$c_0" "$*" >&2; exit 1; }
cleanup() { [ -n "$BUILD_DIR" ] && rm -rf "$BUILD_DIR"; }
trap cleanup EXIT

usage() {
  cat <<EOF
Usage: sudo $0 [options]

  Neovim / LazyVim
    --version <tag>   Neovim tag to install (default: $NVIM_VERSION)
    --nvim-nightly    shorthand for --version nightly
    --no-mason        skip preinstalling LSP servers / formatters
    --no-treesitter   skip precompiling treesitter parsers
    --keep-checker    leave LazyVim's background update checker enabled
    --no-editor       don't make nvim the system default EDITOR

  Rust
    --toolchain <t>   rustup toolchain (default: $TOOLCHAIN)
    --nightly         additionally install the nightly toolchain
    --no-rust         skip Rust entirely (toolchain and editor support)
    --no-toolchain    skip rustup, but still enable the LazyVim rust extras
    --no-tools        skip the extra cargo-* utilities
    --no-dap          skip debugger support (dap.core extra + codelldb)
    --no-test         skip the test runner extra (neotest)

  Users
    --seed-existing   seed every existing human user now, rather than on their
                      first nvim launch

  -h, --help          this text

Env overrides: NVIM_VERSION, TOOLCHAIN, RUST_COMPONENTS, CARGO_TOOLS,
               MASON_PACKAGES, TS_PARSERS, GOLDEN, OPT_DIR, RUST_PREFIX
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --version)        NVIM_VERSION="${2:?--version needs a tag}"; shift 2 ;;
    --nvim-nightly)   NVIM_VERSION="nightly"; shift ;;
    --toolchain)      TOOLCHAIN="${2:?--toolchain needs a value}"; shift 2 ;;
    --nightly)        ADD_NIGHTLY=1; shift ;;
    --no-rust)        DO_RUST=0; DO_TOOLCHAIN=0; shift ;;
    --no-toolchain)   DO_TOOLCHAIN=0; shift ;;
    --no-tools)       DO_TOOLS=0; shift ;;
    --no-dap)         DO_DAP=0; shift ;;
    --no-test)        DO_TEST=0; shift ;;
    --no-mason)       DO_MASON=0; shift ;;
    --no-treesitter)  DO_TREESITTER=0; shift ;;
    --seed-existing)  DO_SEED_EXISTING=1; shift ;;
    --no-editor)      DO_EDITOR_DEFAULT=0; shift ;;
    --keep-checker)   DISABLE_UPDATE_CHECKER=0; shift ;;
    -h|--help)        usage; exit 0 ;;
    *)                die "unknown option: $1 (try --help)" ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "run me as root: sudo $0"
command -v apt-get >/dev/null || die "this script targets Debian/Ubuntu (no apt-get found)"

case "$(uname -m)" in
  x86_64|amd64)
    NVIM_ASSET="nvim-linux-x86_64.tar.gz"; NVIM_DIR="nvim-linux-x86_64"
    TS_ASSET="tree-sitter-linux-x64.gz"
    BINSTALL_ASSET="cargo-binstall-x86_64-unknown-linux-musl.tgz" ;;
  aarch64|arm64)
    NVIM_ASSET="nvim-linux-arm64.tar.gz";  NVIM_DIR="nvim-linux-arm64"
    TS_ASSET="tree-sitter-linux-arm64.gz"
    BINSTALL_ASSET="cargo-binstall-aarch64-unknown-linux-musl.tgz" ;;
  *) die "unsupported architecture: $(uname -m)" ;;
esac

# which LazyVim extras to switch on
LV_EXTRAS=""
if [ "$DO_RUST" -eq 1 ]; then
  LV_EXTRAS="lazyvim.plugins.extras.lang.rust lazyvim.plugins.extras.lang.toml"
  [ "$DO_DAP" -eq 1 ]  && LV_EXTRAS="$LV_EXTRAS lazyvim.plugins.extras.dap.core"
  [ "$DO_TEST" -eq 1 ] && LV_EXTRAS="$LV_EXTRAS lazyvim.plugins.extras.test.core"
  TS_PARSERS="$TS_PARSERS rust ron"
  MASON_PACKAGES="$MASON_PACKAGES taplo"
  [ "$DO_DAP" -eq 1 ] && MASON_PACKAGES="$MASON_PACKAGES codelldb"
fi

printf '\n%sNeovim + LazyVim + Rust%s — system-wide install\n\n' "$c_b" "$c_0"

# =========================================================== 1. system deps ==
log "Installing system packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq ca-certificates curl git tar gzip xz-utils \
  || die "failed to install base dependencies"

OPTIONAL_PKGS="build-essential pkg-config ripgrep fd-find unzip fzf python3 python3-venv nodejs npm xclip wl-clipboard lazygit"
[ "$DO_RUST" -eq 1 ] && OPTIONAL_PKGS="$OPTIONAL_PKGS libssl-dev cmake clang libclang-dev lld mold gdb musl-tools zlib1g-dev"

for pkg in $OPTIONAL_PKGS; do
  apt-get install -y -qq "$pkg" >/dev/null 2>&1 || warn "optional package unavailable: $pkg"
done

# LazyVim/snacks look for `fd`; Debian ships it as `fdfind`
if ! command -v fd >/dev/null && command -v fdfind >/dev/null; then
  ln -sf "$(command -v fdfind)" /usr/local/bin/fd
fi

# ================================================================ 2. neovim ==
log "Downloading Neovim ($NVIM_VERSION)"
BUILD_DIR="$(mktemp -d /var/tmp/nvim-build.XXXXXX)"
curl -fsSL --retry 3 -o "$BUILD_DIR/nvim.tar.gz" \
  "https://github.com/neovim/neovim/releases/download/${NVIM_VERSION}/${NVIM_ASSET}" \
  || die "download failed — check the tag '$NVIM_VERSION'"

tar -xzf "$BUILD_DIR/nvim.tar.gz" -C "$BUILD_DIR"
[ -x "$BUILD_DIR/$NVIM_DIR/bin/nvim" ] || die "unexpected tarball layout"

NVIM_VER="$("$BUILD_DIR/$NVIM_DIR/bin/nvim" --version 2>/dev/null | head -1 | awk '{print $2}')" \
  || die "the downloaded nvim will not run here (glibc too old?) — build from source instead"
[ -n "$NVIM_VER" ] || die "could not determine the Neovim version"

TARGET="$OPT_DIR/nvim-$NVIM_VER"
log "Installing Neovim $NVIM_VER to $TARGET"
rm -rf "$TARGET"
mv "$BUILD_DIR/$NVIM_DIR" "$TARGET"
ln -sfn "$TARGET" "$OPT_DIR/nvim"
REAL_NVIM="$OPT_DIR/nvim/bin/nvim"

if [ "$DO_TREESITTER" -eq 1 ]; then
  log "Installing the tree-sitter CLI ($TS_CLI_VERSION)"
  # nvim-treesitter's main branch shells out to this to build parsers; without
  # it every parser fails with a bare ENOENT.
  #
  # The version is PINNED on purpose. tree-sitter 0.27.0 cannot compile any
  # parser that ships an external scanner.c — which is most of them: lua, bash,
  # python, html, markdown, yaml, toml. You silently end up with only the
  # scanner-less parsers and no obvious reason why. nvim-treesitter's own health
  # check only enforces >= 0.26.1, so it won't catch this either.
  # Bump TS_CLI_VERSION once upstream sorts it out.
  ts_url="https://github.com/tree-sitter/tree-sitter/releases/download/${TS_CLI_VERSION}/${TS_ASSET}"
  if ! curl -fsSL --retry 3 -o "$BUILD_DIR/ts.gz" "$ts_url"; then
    warn "pinned tree-sitter $TS_CLI_VERSION unavailable — falling back to latest"
    ts_url="https://github.com/tree-sitter/tree-sitter/releases/latest/download/${TS_ASSET}"
    curl -fsSL --retry 3 -o "$BUILD_DIR/ts.gz" "$ts_url" || true
  fi
  if [ -s "$BUILD_DIR/ts.gz" ]; then
    gunzip -f "$BUILD_DIR/ts.gz"
    install -m 0755 "$BUILD_DIR/ts" /usr/local/bin/tree-sitter
    sub "$(/usr/local/bin/tree-sitter --version 2>/dev/null || echo 'version unknown')"
  else
    warn "tree-sitter CLI download failed; parsers will be built lazily per user"
    DO_TREESITTER=0
  fi
fi

# ========================================================== 3. rust toolchain ==
if [ "$DO_TOOLCHAIN" -eq 1 ]; then
  export RUSTUP_HOME="$RUSTUP_HOME_DIR" CARGO_HOME="$CARGO_HOME_DIR"
  mkdir -p "$RUSTUP_HOME" "$CARGO_HOME"

  if [ -x "$CARGO_HOME/bin/rustup" ]; then
    log "rustup already present — updating $TOOLCHAIN"
    "$CARGO_HOME/bin/rustup" toolchain install "$TOOLCHAIN" >/dev/null 2>&1 || true
    "$CARGO_HOME/bin/rustup" default "$TOOLCHAIN" >/dev/null 2>&1 || true
    # shellcheck disable=SC2086
    "$CARGO_HOME/bin/rustup" component add $RUST_COMPONENTS >/dev/null 2>&1 \
      || warn "some components failed to install"
    "$CARGO_HOME/bin/rustup" update >/dev/null 2>&1 || true
  else
    log "Installing rustup + $TOOLCHAIN into $RUST_PREFIX"
    comp_args=""
    for c in $RUST_COMPONENTS; do comp_args="$comp_args -c $c"; done
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs -o "$BUILD_DIR/rustup-init.sh" \
      || die "could not download rustup-init"
    # shellcheck disable=SC2086
    sh "$BUILD_DIR/rustup-init.sh" -y --no-modify-path --profile default \
       --default-toolchain "$TOOLCHAIN" $comp_args >/dev/null \
      || die "rustup install failed"
  fi

  if [ "$ADD_NIGHTLY" -eq 1 ]; then
    log "Adding the nightly toolchain"
    "$CARGO_HOME/bin/rustup" toolchain install nightly >/dev/null 2>&1 || warn "nightly install failed"
    "$CARGO_HOME/bin/rustup" component add --toolchain nightly rust-src >/dev/null 2>&1 || true
  fi

  RUSTC_VER="$("$CARGO_HOME/bin/rustc" --version 2>/dev/null || true)"
  [ -n "$RUSTC_VER" ] || die "the toolchain installed but rustc will not run"
  sub "$RUSTC_VER"

  # Shims, so rust resolves in shells that never source /etc/profile —
  # nvim's :terminal, cron, anything non-login. Everything in $CARGO_HOME/bin
  # at this point is a rustup proxy; cargo-installed tools come later.
  log "Installing rustup shims in /usr/local/bin"
  for proxy in "$CARGO_HOME"/bin/*; do
    [ -f "$proxy" ] && [ -x "$proxy" ] || continue
    name="$(basename "$proxy")"
    cat > "/usr/local/bin/$name" <<EOF
#!/bin/sh
# rustup proxy shim — installed by install-nvim-lazyvim-rust.sh
export RUSTUP_HOME="\${RUSTUP_HOME:-$RUSTUP_HOME_DIR}"
exec "$CARGO_HOME_DIR/bin/$name" "\$@"
EOF
    chmod 0755 "/usr/local/bin/$name"
    SHIMS="$SHIMS $name"
  done

  cat > /etc/profile.d/rust.sh <<EOF
# Shared Rust toolchain (install-nvim-lazyvim-rust.sh)
# RUSTUP_HOME is read-only and root-managed. CARGO_HOME is deliberately left
# per-user, so ~/.cargo holds your own registry cache and cargo-installed bins.
export RUSTUP_HOME="$RUSTUP_HOME_DIR"
export PATH="\$HOME/.cargo/bin:$CARGO_HOME_DIR/bin:\$PATH"
EOF
  chmod 0644 /etc/profile.d/rust.sh

  if [ "$DO_TOOLS" -eq 1 ] && [ -n "$CARGO_TOOLS" ]; then
    log "Installing shared cargo tools"
    if curl -fsSL --retry 3 -o "$BUILD_DIR/binstall.tgz" \
         "https://github.com/cargo-bins/cargo-binstall/releases/latest/download/${BINSTALL_ASSET}"; then
      tar -xzf "$BUILD_DIR/binstall.tgz" -C "$BUILD_DIR"
      install -m 0755 "$BUILD_DIR/cargo-binstall" "$CARGO_HOME/bin/cargo-binstall"
    else
      warn "cargo-binstall unavailable — falling back to compiling from source"
    fi
    for tool in $CARGO_TOOLS; do
      if [ -x "$CARGO_HOME/bin/cargo-binstall" ] \
         && "$CARGO_HOME/bin/cargo-binstall" --no-confirm --quiet "$tool" >/dev/null 2>&1; then
        sub "$tool (prebuilt)"
      elif "$CARGO_HOME/bin/cargo" install --locked --quiet "$tool" >/dev/null 2>&1; then
        sub "$tool (compiled)"
      else
        warn "  $tool failed"
      fi
    done
  fi

  chown -R root:root "$RUST_PREFIX"
  chmod -R a+rX,go-w "$RUST_PREFIX"
  unset RUSTUP_HOME CARGO_HOME
fi

# ========================================================= 4. golden profile ==
log "Building the LazyVim profile (this is the slow part)"
B="$BUILD_DIR/profile"
mkdir -p "$B"/{config,data,state,cache}
export HOME="$B" \
       XDG_CONFIG_HOME="$B/config" XDG_DATA_HOME="$B/data" \
       XDG_STATE_HOME="$B/state"   XDG_CACHE_HOME="$B/cache"

git clone -q --depth=1 "$STARTER_REPO" "$B/config/nvim" || die "cloning the LazyVim starter failed"
rm -rf "$B/config/nvim/.git"

if [ "$DISABLE_UPDATE_CHECKER" -eq 1 ]; then
  perl -0pi -e 's/(checker\s*=\s*\{\s*\n\s*enabled\s*=\s*)true/${1}false/' \
    "$B/config/nvim/lua/config/lazy.lua" 2>/dev/null \
    || warn "could not disable the update checker automatically"
fi

# Pin Mason to one shared, absolute root: installed once by root rather than
# once per user, and the shims stay valid no matter whose home they end up in.
if [ "$DO_MASON" -eq 1 ]; then
  mkdir -p "$B/config/nvim/lua/plugins" "$MASON_ROOT"
  cat > "$B/config/nvim/lua/plugins/00-system-mason.lua" <<EOF
-- Installed system-wide by install-nvim-lazyvim-rust.sh
-- Mason packages live in a shared, read-only directory managed by root.
-- To add one: sudo -i nvim -c "MasonInstall <pkg>" -c qa
return {
  { "mason-org/mason.nvim", opts = { install_root_dir = "$MASON_ROOT" } },
}
EOF
fi

# Pass 1: bootstrap. LazyVim has to exist on disk before we can use its own
# json writer to enable extras.
sub "bootstrapping lazy.nvim"
"$REAL_NVIM" --headless "+Lazy! sync" +qa >/dev/null 2>&1 || true
[ -d "$B/data/nvim/lazy/LazyVim" ] || die "plugin installation failed (no network?)"

# Enable the extras through LazyVim's own writer, so lazyvim.json always
# carries whatever schema version this LazyVim expects.
if [ -n "$LV_EXTRAS" ]; then
  cat > "$BUILD_DIR/merge.lua" <<'LUA'
local want = vim.split(vim.env.LV_EXTRAS or "", "%s+", { trimempty = true })
local data = LazyVim.config.json.data
data.extras = data.extras or {}
local seen = {}
for _, e in ipairs(data.extras) do seen[e] = true end
for _, e in ipairs(want) do
  if not seen[e] then table.insert(data.extras, e); seen[e] = true end
end
table.sort(data.extras)
LazyVim.json.save()
io.stdout:write("EXTRAS " .. table.concat(data.extras, " ") .. "\n")
LUA
  LV_EXTRAS="$LV_EXTRAS" "$REAL_NVIM" --headless -c "luafile $BUILD_DIR/merge.lua" -c qa 2>&1 \
    | grep -E '^EXTRAS' \
    | sed 's/^EXTRAS //; s/lazyvim\.plugins\.extras\.//g; s/^/    extras: /' \
    || warn "extras merge produced no output"

  # Pass 2: pull in whatever the extras added.
  sub "installing plugins for the enabled extras"
  "$REAL_NVIM" --headless "+Lazy! sync" +qa >/dev/null 2>&1 || true
fi
sub "$(find "$B/data/nvim/lazy" -maxdepth 1 -mindepth 1 -type d | wc -l) plugins installed"

if [ "$DO_TREESITTER" -eq 1 ]; then
  sub "compiling treesitter parsers"
  # shellcheck disable=SC2086
  ts_lua="$(printf '"%s",' $TS_PARSERS)"
  "$REAL_NVIM" --headless \
    -c "lua require('nvim-treesitter').install({${ts_lua%,}}):wait(1200000)" -c qa >/dev/null 2>&1 \
    || warn "some parsers failed to build"

  PARSER_DIR="$B/data/nvim/site/parser"
  sub "$(ls "$PARSER_DIR" 2>/dev/null | wc -l) parsers built"

  # Canary: lua and bash both ship an external scanner. If they're missing while
  # scanner-less parsers built fine, the CLI is the problem, not the network.
  missing=""
  for canary in lua bash; do
    case " $TS_PARSERS " in
      *" $canary "*) [ -f "$PARSER_DIR/$canary.so" ] || missing="$missing $canary" ;;
    esac
  done
  if [ -n "$missing" ]; then
    warn "parsers with external scanners failed to compile:$missing"
    warn "this usually means the tree-sitter CLI is incompatible with the current"
    warn "parser revisions. Try another one, e.g.:"
    warn "    sudo TS_CLI_VERSION=v0.26.12 $0"
  fi
fi

if [ "$DO_MASON" -eq 1 ] && [ -n "${MASON_PACKAGES// /}" ]; then
  # On a cold machine the Mason registry isn't on disk yet, and every package
  # lookup returns "unknown package". :MasonUpdate is what populates it, so it
  # has to happen in its own pass before anything is queried.
  sub "refreshing the Mason registry"
  "$REAL_NVIM" --headless -c 'lua require("lazy").load({plugins={"mason.nvim"}})' \
    -c 'MasonUpdate' -c qa >/dev/null 2>&1 || true

  sub "installing Mason packages"
  # LazyVim extras put things like codelldb into mason's ensure_installed, so a
  # download is often already in flight by now. :MasonInstall sees that, returns
  # immediately, and then :qa kills it mid-transfer. So: only start what nobody
  # started, then poll until nothing is installing AND everything is installed.
  cat > "$BUILD_DIR/mason.lua" <<'LUA'
require("lazy").load({ plugins = { "mason.nvim" } })
local reg = require("mason-registry")

local refreshed, refresh_err = false, nil
reg.refresh(function(ok, err)
  refreshed = true
  if not ok then refresh_err = err end
end)
vim.wait(300000, function() return refreshed end, 200)
if refresh_err then
  io.stdout:write("MASON REGISTRY-ERROR " .. tostring(vim.inspect(refresh_err)) .. "\n")
end

local pkgs = {}
for _, n in ipairs(vim.split(vim.env.MASON_PKGS or "", "%s+", { trimempty = true })) do
  local ok, p = pcall(reg.get_package, n)
  if ok then pkgs[n] = p else io.stdout:write("MASON FAIL " .. n .. " (unknown package)\n") end
end
for _, p in pairs(pkgs) do
  if not p:is_installed() and not p:is_installing() then p:install() end
end
vim.wait(1800000, function()
  for _, p in pairs(pkgs) do
    if p:is_installing() or not p:is_installed() then return false end
  end
  return true
end, 1000)
for n, p in pairs(pkgs) do
  io.stdout:write("MASON " .. (p:is_installed() and "OK " or "FAIL ") .. n .. "\n")
end
LUA
  mason_out="$(MASON_PKGS="$MASON_PACKAGES" "$REAL_NVIM" --headless \
    -c "luafile $BUILD_DIR/mason.lua" -c qa 2>&1 | grep -E '^MASON ' || true)"
  echo "$mason_out" | grep -v 'REGISTRY-ERROR' | sed 's/^MASON /    /' | grep -v '^    $' || true

  if echo "$mason_out" | grep -q 'REGISTRY-ERROR\|unknown package'; then
    warn "the Mason registry could not be fetched — LSP servers were not installed."
    warn "usually a transient GitHub API rate limit. Everything else is fine;"
    warn "install them later with:"
    warn "    sudo -i nvim -c 'MasonUpdate' -c qa"
    warn "    sudo -i nvim -c 'MasonInstall $MASON_PACKAGES' -c qa"
  fi
fi

log "Publishing the profile to $GOLDEN"
rm -rf "$GOLDEN/nvim-config" "$GOLDEN/nvim-data"
mkdir -p "$GOLDEN"
cp -a "$B/config/nvim" "$GOLDEN/nvim-config"
cp -a "$B/data/nvim"   "$GOLDEN/nvim-data"
chown -R root:root "$GOLDEN"
chmod -R a+rX,go-w "$GOLDEN"

unset HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME

# ================================================= 5. wrapper, seed, top-up ==
log "Installing the nvim wrapper and helpers"
mkdir -p /usr/local/lib/lazyvim

cat > /usr/local/lib/lazyvim/seed.sh <<EOF
# sourced by /usr/local/bin/{nvim,lazyvim-seed,lazyvim-topup}
LAZYVIM_GOLDEN="$GOLDEN"
EOF
cat >> /usr/local/lib/lazyvim/seed.sh <<'EOF'

lazyvim_seed() {
    _force="${1:-0}"
    [ -n "${HOME:-}" ] || return 0
    [ -d "$HOME" ] && [ -w "$HOME" ] || return 0

    _cfg="${XDG_CONFIG_HOME:-$HOME/.config}/nvim"
    _data="${XDG_DATA_HOME:-$HOME/.local/share}/nvim"

    [ "$_force" = "1" ] && rm -rf "$_cfg" "$_data"
    [ -e "$_cfg" ] && return 0

    mkdir -p "${_cfg%/*}" "${_data%/*}" 2>/dev/null || return 0
    cp -dR --preserve=mode,timestamps "$LAZYVIM_GOLDEN/nvim-config" "$_cfg" 2>/dev/null || return 0
    [ -e "$_data" ] || cp -dR --preserve=mode,timestamps "$LAZYVIM_GOLDEN/nvim-data" "$_data" 2>/dev/null || true
    chmod -R u+w "$_cfg" "$_data" 2>/dev/null || true
    return 0
}
EOF

cat > /usr/local/bin/nvim <<EOF
#!/bin/sh
# Neovim + LazyVim, seeded into \$HOME on first use.
# Set NVIM_SKIP_SEED=1 to bypass the seeding step.
[ "\${NVIM_SKIP_SEED:-0}" = "1" ] || {
    . /usr/local/lib/lazyvim/seed.sh
    lazyvim_seed 0
}
exec "$REAL_NVIM" "\$@"
EOF
chmod 0755 /usr/local/bin/nvim

cat > /usr/local/bin/lazyvim-seed <<'EOF'
#!/bin/sh
# lazyvim-seed [--force] [user ...]
#   no args : seed the current user
#   users   : seed those users (root only)
#   --force : wipe ~/.config/nvim and ~/.local/share/nvim first
set -e
. /usr/local/lib/lazyvim/seed.sh

FORCE=0
[ "${1:-}" = "--force" ] && { FORCE=1; shift; }

if [ $# -eq 0 ]; then
    lazyvim_seed "$FORCE"
    echo "seeded: ${XDG_CONFIG_HOME:-$HOME/.config}/nvim"
    exit 0
fi

[ "$(id -u)" -eq 0 ] || { echo "seeding other users requires root" >&2; exit 1; }
for u in "$@"; do
    if su -s /bin/sh -c "lazyvim-seed $([ "$FORCE" = 1 ] && echo --force)" "$u"; then
        echo "seeded: $u"
    else
        echo "skipped: $u" >&2
    fi
done
EOF
chmod 0755 /usr/local/bin/lazyvim-seed

cat > /usr/local/bin/lazyvim-topup <<'EOF'
#!/bin/sh
# lazyvim-topup [user ...]
#
# Additive refresh: copies plugins, parsers and newly enabled extras from the
# system profile into a user's config WITHOUT touching anything they already
# have. Safe to run repeatedly. Use `lazyvim-seed --force` for a clean slate.
set -e
. /usr/local/lib/lazyvim/seed.sh

topup_self() {
    cfg="${XDG_CONFIG_HOME:-$HOME/.config}/nvim"
    data="${XDG_DATA_HOME:-$HOME/.local/share}/nvim"

    if [ ! -e "$cfg" ]; then
        lazyvim_seed 0
        echo "seeded from scratch: $cfg"
        return 0
    fi

    [ -w "$cfg" ] || { echo "not writable: $cfg" >&2; return 1; }

    mkdir -p "$data/lazy"
    for src in "$LAZYVIM_GOLDEN/nvim-data/lazy/"*; do
        [ -d "$src" ] || continue
        name=$(basename "$src")
        [ -e "$data/lazy/$name" ] || \
            cp -dR --preserve=mode,timestamps "$src" "$data/lazy/$name"
    done

    # A parser .so alone is useless: queries/ drives highlighting and
    # parser-info/ is how nvim-treesitter decides something is installed.
    # Copy only the .so and you get a silently dead parser.
    for subdir in parser queries parser-info; do
        [ -d "$LAZYVIM_GOLDEN/nvim-data/site/$subdir" ] || continue
        mkdir -p "$data/site/$subdir"
        for src in "$LAZYVIM_GOLDEN/nvim-data/site/$subdir/"*; do
            [ -e "$src" ] || continue
            name=$(basename "$src")
            [ -e "$data/site/$subdir/$name" ] || \
                cp -dR --preserve=mode,timestamps "$src" "$data/site/$subdir/$name"
        done
    done

    if [ -f "$LAZYVIM_GOLDEN/nvim-config/lazyvim.json" ]; then
        if [ -f "$cfg/lazyvim.json" ]; then
            LV_MERGE_FROM="$LAZYVIM_GOLDEN/nvim-config/lazyvim.json" \
                nvim --headless -c 'luafile /usr/local/lib/lazyvim/topup.lua' -c qa >/dev/null 2>&1 || true
        else
            cp --preserve=mode,timestamps \
               "$LAZYVIM_GOLDEN/nvim-config/lazyvim.json" "$cfg/lazyvim.json"
        fi
    fi

    chmod -R u+w "$cfg" "$data" 2>/dev/null || true
    echo "topped up: $cfg"
}

if [ $# -eq 0 ]; then
    topup_self
    exit 0
fi

[ "$(id -u)" -eq 0 ] || { echo "topping up other users requires root" >&2; exit 1; }
for u in "$@"; do
    su -s /bin/sh -c 'lazyvim-topup' "$u" || echo "skipped: $u" >&2
done
EOF
chmod 0755 /usr/local/bin/lazyvim-topup

cat > /usr/local/lib/lazyvim/topup.lua <<'LUA'
-- merge the system extras list into this user's lazyvim.json
local from = vim.env.LV_MERGE_FROM
if not from then return end
local f = io.open(from, "r")
if not f then return end
local ok, sys = pcall(vim.json.decode, f:read("*a"))
f:close()
if not ok or type(sys) ~= "table" or not sys.extras then return end

local data = LazyVim.config.json.data
data.extras = data.extras or {}
local seen = {}
for _, e in ipairs(data.extras) do seen[e] = true end
for _, e in ipairs(sys.extras) do
  if not seen[e] then table.insert(data.extras, e); seen[e] = true end
end
table.sort(data.extras)
LazyVim.json.save()
LUA
chmod 0644 /usr/local/lib/lazyvim/topup.lua

# vi/vim muscle memory, only if nothing else owns those names
for alias_name in vi vim; do
  command -v "$alias_name" >/dev/null 2>&1 || ln -sf /usr/local/bin/nvim "/usr/local/bin/$alias_name"
done

if [ "$DO_EDITOR_DEFAULT" -eq 1 ]; then
  update-alternatives --install /usr/bin/editor editor /usr/local/bin/nvim 200 >/dev/null 2>&1 || true
  printf 'export EDITOR=nvim\nexport VISUAL=nvim\n' > /etc/profile.d/nvim-editor.sh
  chmod 0644 /etc/profile.d/nvim-editor.sh
fi

# ============================================================ 6. user rollout ==
log "Updating existing users"
while IFS=: read -r user _ uid _ _ home shell; do
  [ "$uid" -ge 1000 ] 2>/dev/null || continue
  [ "$uid" -lt 65534 ] || continue
  [ -d "$home" ] || continue
  case "$shell" in */nologin|*/false) continue ;; esac

  if [ -e "$home/.config/nvim" ]; then
    # already has a profile — merge in whatever is new, leave their config alone
    su -s /bin/sh -c 'lazyvim-topup >/dev/null' "$user" 2>/dev/null \
      && sub "topped up $user" || warn "  skipped $user"
  elif [ "$DO_SEED_EXISTING" -eq 1 ]; then
    su -s /bin/sh -c 'lazyvim-seed >/dev/null' "$user" 2>/dev/null \
      && sub "seeded $user" || warn "  skipped $user"
  fi
done < /etc/passwd

# ================================================================== summary ==
cat <<EOF

$c_g==> Done.$c_0

  Neovim        $NVIM_VER  ($TARGET)
  Profile       $GOLDEN  ($(du -sh "$GOLDEN" 2>/dev/null | cut -f1))
  Mason root    $MASON_ROOT  (shared, root-writable only)
EOF
if [ "$DO_TOOLCHAIN" -eq 1 ]; then
cat <<EOF
  Toolchain     $RUSTC_VER
  RUSTUP_HOME   $RUSTUP_HOME_DIR  (read-only, root-managed)
  CARGO_HOME    per-user ~/.cargo (writable, private registry cache)
EOF
fi
cat <<EOF

  Any user — including one created five minutes from now with
  \`useradd -m -s /bin/bash restricted\` — just runs \`nvim\`. The first launch
  copies the finished profile into their home (a second or two, no network)
  and drops straight into a working LazyVim$([ "$DO_RUST" -eq 1 ] && echo " with Rust support").

  Each user gets a private, writable copy, so they can edit ~/.config/nvim and
  run :Lazy / :LazyExtras without affecting anyone else. Roughly
  $(du -sh "$GOLDEN/nvim-data" 2>/dev/null | cut -f1) of disk per user who actually opens nvim.

  $(printf '%sCommands%s' "$c_b" "$c_0")
    lazyvim-seed                  seed yourself now
    lazyvim-seed --force          throw away your config, start clean
    lazyvim-topup                 pull in plugins added since you were seeded
    sudo lazyvim-topup alice bob  same, for specific users

  Re-running this script rebuilds the shared profile and automatically tops up
  everyone who already has one — their own customisations are left alone.
EOF
if [ "$DO_TOOLCHAIN" -eq 1 ]; then
cat <<EOF

  $(printf '%sRust notes%s' "$c_b" "$c_0")
  Building, testing and \`cargo install\` all work unprivileged, landing in the
  user's own ~/.cargo. Mutating the shared toolchain does not — these fail with
  a permission error by design:

      rustup update / rustup component add / rustup toolchain install

  Do those as root:  sudo rustup component add miri
  Same for a repo whose rust-toolchain.toml pins a version you don't have;
  rustup can't fetch it into a read-only home, so preinstall it:
      sudo rustup toolchain install 1.75.0

  PATH order is \$HOME/.cargo/bin first, so anyone can shadow a shared tool
  with their own build.

  In nvim: <leader>cR RustLsp code actions, <leader>dr debuggables.
  Cargo.toml gets crates.nvim — inline versions and dependency completion.
EOF
fi
printf '\n  Your terminal still needs a Nerd Font for the icons to render.\n\n'
