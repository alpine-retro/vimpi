#!/bin/sh
# Headless unit tests for vimpi.  Set VIMPI_TEST_VIM=nvim to run with Neovim.
set -e
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
VIM="${VIMPI_TEST_VIM:-vim}"
out=$("$VIM" -Nu NONE -n -i NONE -es -S "$root/test/run.vim" 2>&1) || {
  echo "vimpi tests failed"
  cat "$root/test/last-result.txt" 2>/dev/null || printf '%s\n' "$out"
  exit 1
}
cat "$root/test/last-result.txt" 2>/dev/null || printf '%s\n' "$out"
