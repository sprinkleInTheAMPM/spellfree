#!/usr/bin/env bash
# Install domain-block.sh and let members of a group run it via sudo
# without a password.
#
#   sudo ./setup-domain-block.sh              # grants it to whoever ran sudo
#   sudo ./setup-domain-block.sh alice bob    # ...and to these users too
#
# Installs from ./domain-block.sh if that sits next to this script,
# otherwise from the copy embedded at the bottom of this file.

set -euo pipefail

INSTALL_PATH=/usr/local/bin/domain-block.sh
SUDOERS_FILE=/etc/sudoers.d/domain-block
GROUP=domainblock

[ "$(id -u)" -eq 0 ] || { printf 'run this with sudo\n' >&2; exit 1; }

# --- 1. install the script, root-owned and not writable by anyone else ------
# (a user-writable script behind a NOPASSWD rule is a root shell for that user)

SRC_DIR=$(dirname "$(readlink -f "$0")")
if [ -f "$SRC_DIR/domain-block.sh" ]; then
  install -o root -g root -m 0755 "$SRC_DIR/domain-block.sh" "$INSTALL_PATH"
  printf 'installed %s (from %s/domain-block.sh)\n' "$INSTALL_PATH" "$SRC_DIR"
else
  tmp_script=$(mktemp)
  trap 'rm -f "$tmp_script" "${tmp_sudoers:-}"' EXIT
  sed -n '/^# ---8<--- embedded domain-block.sh ---8<---$/,$p' \
    "$(readlink -f "$0")" | tail -n +2 > "$tmp_script"
  install -o root -g root -m 0755 "$tmp_script" "$INSTALL_PATH"
  printf 'installed %s (from the embedded copy)\n' "$INSTALL_PATH"
fi

bash -n "$INSTALL_PATH" || { printf 'installed script failed syntax check\n' >&2; exit 1; }

# --- 2. group ---------------------------------------------------------------

groupadd -f "$GROUP"

users=("$@")
[ ${#users[@]} -gt 0 ] || users=("${SUDO_USER:-}")

for u in "${users[@]}"; do
  [ -n "$u" ] || continue
  if ! id -u "$u" >/dev/null 2>&1; then
    printf 'no such user, skipping: %s\n' "$u" >&2
    continue
  fi
  usermod -aG "$GROUP" "$u"
  printf 'added %s to group %s\n' "$u" "$GROUP"
done

# --- 3. sudoers rule, validated before it is put in place -------------------
# A malformed file in /etc/sudoers.d can break sudo for everyone, so it is
# written to a temp file, checked with visudo, and only then installed.

tmp_sudoers=$(mktemp)
trap 'rm -f "${tmp_script:-}" "$tmp_sudoers"' EXIT

cat > "$tmp_sudoers" <<EOF
# Installed by setup-domain-block.sh
%$GROUP ALL=(root) NOPASSWD: $INSTALL_PATH
EOF

if ! visudo -cf "$tmp_sudoers" >/dev/null; then
  printf 'generated sudoers rule failed validation, nothing was changed\n' >&2
  exit 1
fi

install -o root -g root -m 0440 "$tmp_sudoers" "$SUDOERS_FILE"
printf 'installed %s\n' "$SUDOERS_FILE"

if ! grep -qE '^[@#]includedir[[:space:]]+/etc/sudoers.d' /etc/sudoers; then
  printf 'WARNING: /etc/sudoers does not include /etc/sudoers.d, so the rule is inert\n' >&2
fi

# --- 4. report state the script cannot change for you -----------------------

if command -v lsattr >/dev/null && lsattr -d /etc/hosts 2>/dev/null | grep -q 'a'; then
  printf '/etc/hosts is append-only (chattr +a) — good, that is what this expects\n'
else
  printf 'note: /etc/hosts is not append-only; set it with: sudo chattr +a /etc/hosts\n'
fi

printf '\ndone. group members can now run:  sudo %s example.com\n' "${INSTALL_PATH##*/}"
printf 'new group membership needs a fresh login to take effect.\n'
exit 0

# ---8<--- embedded domain-block.sh ---8<---
#!/usr/bin/env bash
# Append "0.0.0.0 <domain>" and "0.0.0.0 www.<domain>" to /etc/hosts.
#   sudo domain-block.sh example.com
#   sudo domain-block.sh list.txt
#   sudo domain-block.sh a.com list.txt b.org
# Only ever appends, so it works on an /etc/hosts that is chattr +a.

set -euo pipefail

HOSTS=/etc/hosts
IP=0.0.0.0

[ $# -gt 0 ] || { printf 'usage: %s <domain|list.txt> [...]\n' "${0##*/}" >&2; exit 2; }

is_domain() {
  [[ $1 =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]]
}

# Every hostname already mapped in /etc/hosts, so we never write a duplicate.
declare -A seen=()
while read -r h; do seen["$h"]=1; done < <(
  awk '{sub(/#.*/, "")} NF >= 2 {for (i = 2; i <= NF; i++) print tolower($i)}' "$HOSTS"
)

queue=()
# $1 = the candidate, $2 = how to describe it if rejected
add() {
  local raw=$1 label=$2 d name
  d=${raw,,}
  if ! is_domain "$d"; then
    printf 'skipping (not domain.something): %s\n' "$label" >&2
    return
  fi
  local names=("$d")
  [[ $d == www.* ]] || names+=("www.$d")
  for name in "${names[@]}"; do
    [[ -n ${seen["$name"]:-} ]] && continue
    seen["$name"]=1
    queue+=("$name")
  done
}

for arg in "$@"; do
  if [ -f "$arg" ]; then
    n=0
    while IFS= read -r line || [ -n "$line" ]; do
      n=$((n + 1))
      line=${line%%#*}
      line=$(printf '%s' "$line" | tr -d '[:space:]')
      # Rejected file lines are reported by position, never by content: this
      # runs as root, and the file might not be one the caller could read.
      [ -n "$line" ] && add "$line" "$arg line $n"
    done < "$arg"
  else
    add "$arg" "$arg"
  fi
done

if [ ${#queue[@]} -eq 0 ]; then
  printf 'nothing new to add\n'
  exit 0
fi

# Build the whole block first, then one single append.
block=$'\n'
for name in "${queue[@]}"; do
  block+="$IP $name"$'\n'
done
printf '%s' "$block" >> "$HOSTS"

printf 'added %d entries to %s\n' "${#queue[@]}" "$HOSTS"
