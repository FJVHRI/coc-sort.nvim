#!/usr/bin/env bash
# Build the sortd ranking daemon for coc-sort.nvim.
#   bash scripts/build-native.sh
#
# Produces native/sortd -- the standalone ranking daemon (coc.nvim's
# two-process model). Neovim never links against it; it talks over stdio.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
src="$root/native/sortd.c"
out="$root/native/sortd"

if [[ ! -f "$src" ]]; then
  echo "source not found: $src" >&2
  exit 1
fi

CC="${CC:-}"
if [[ -z "$CC" ]]; then
  for candidate in cc gcc clang; do
    if command -v "$candidate" >/dev/null 2>&1; then CC="$candidate"; break; fi
  done
fi
if [[ -z "$CC" ]]; then
  echo "no C compiler found (set CC=...)" >&2
  exit 1
fi

"$CC" -O3 -Wall -Wextra -o "$out" "$src"
chmod 755 "$out"
echo "built: $out"
ls -l "$out"
