#!/usr/bin/env bash
# Builds velo-apps.sh (every app in one file) and apps/<app>.sh (one app per
# file, each runs on its own) from the files in src/.
#
#   bash tools/build.sh          write the built files
#   bash tools/build.sh --check  fail when they are not up to date (CI)
#
# Edit src/, never the built files: the next build overwrites them.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/src"
CHECK=0
if [ "${1:-}" = --check ]; then CHECK=1; fi

OUT="$ROOT"
if [ "$CHECK" = 1 ]; then
  OUT="$(mktemp -d)"
  trap 'rm -rf "$OUT"' EXIT
fi
mkdir -p "$OUT/apps"

ids="$(sed -n 's/^VELO_APP_IDS="\(.*\)"$/\1/p' "$SRC/common.sh")"
version="$(sed -n 's/^VELO_VERSION="\(.*\)"$/\1/p' "$SRC/common.sh")"
[ -n "$ids" ] && [ -n "$version" ] || {
  echo "build: VELO_APP_IDS or VELO_VERSION not found in src/common.sh" >&2
  exit 1
}

# $1: what the script is, $2: how to run it.
header() {
  cat <<EOF
#!/usr/bin/env bash
# $1
# $2
#
# velo-apps $version by VeloRDP, MIT licence.
# Source and help: https://github.com/sexfrance/selfhosted-app-installer
# Built by tools/build.sh from src/: change the files in src/, not this one.
#
# Everything is a function until the last line, so \`curl ... | bash\` reads
# the whole script before anything runs.
set -Eeuo pipefail
umask 022
export DEBIAN_FRONTEND=noninteractive LC_ALL=C

EOF
}

# A source file without its "# shellcheck shell=bash" line (only there so
# ShellCheck can lint the file on its own).
part() {
  sed '/^# shellcheck shell=bash$/d' "$1"
  echo
}

for id in $ids; do
  [ -f "$SRC/apps/$id.sh" ] || {
    echo "build: src/apps/$id.sh is missing" >&2
    exit 1
  }
done

{
  header "velo-apps: install popular self-hosted apps with one command. Every app in one file." \
    "Usage: sudo bash velo-apps.sh (menu), or: sudo bash velo-apps.sh help"
  part "$SRC/common.sh"
  for id in $ids; do part "$SRC/apps/$id.sh"; done
  part "$SRC/cli.sh"
  echo 'velo_main "$@"'
} > "$OUT/velo-apps.sh"

for id in $ids; do
  {
    header "velo-apps: installs $id on this server, on its own." \
      "Usage: sudo bash $id.sh [--port N] [--domain NAME] [--email ADDRESS] [--host ADDRESS]   (more: --help)"
    part "$SRC/common.sh"
    part "$SRC/apps/$id.sh"
    part "$SRC/standalone.sh" | sed "s/@APP_ID@/$id/g"
    echo 'standalone_main "$@"'
  } > "$OUT/apps/$id.sh"
done

chmod +x "$OUT/velo-apps.sh" "$OUT"/apps/*.sh

if [ "$CHECK" = 1 ]; then
  status=0
  diff -q "$OUT/velo-apps.sh" "$ROOT/velo-apps.sh" >/dev/null 2>&1 || {
    echo "velo-apps.sh is not up to date: run bash tools/build.sh" >&2
    status=1
  }
  for f in "$OUT"/apps/*.sh; do
    diff -q "$f" "$ROOT/apps/$(basename "$f")" >/dev/null 2>&1 || {
      echo "apps/$(basename "$f") is not up to date: run bash tools/build.sh" >&2
      status=1
    }
  done
  for f in "$ROOT"/apps/*.sh; do
    [ -f "$OUT/apps/$(basename "$f")" ] || {
      echo "apps/$(basename "$f") has no source in src/apps: remove it, or add the app" >&2
      status=1
    }
  done
  [ "$status" = 1 ] || echo "Built files are up to date."
  exit "$status"
fi

echo "Built velo-apps.sh and $(echo "$ids" | wc -w) scripts in apps/."
