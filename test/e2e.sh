#!/bin/sh
# End-to-end test: a real headless Vim talks to test/mock_server.py through
# curl, streams two assistant turns, and runs a bash tool in between.
#
#   ./test/e2e.sh            normal run
#   ./test/e2e.sh --approve  also exercise the bash approval prompt
#
# Set VIMPI_TEST_VIM=nvim to run the same script with Neovim.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
VIM="${VIMPI_TEST_VIM:-vim}"
PORT="${VIMPI_E2E_PORT:-8799}"
BASE="http://127.0.0.1:$PORT/v1"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/vimpi-e2e.XXXXXX")
server_pid=

cleanup() {
  [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT INT TERM

command -v curl >/dev/null 2>&1 || { echo "curl is required" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "python3 is required" >&2; exit 2; }

python3 "$root/test/mock_server.py" "$PORT" >"$tmp/server.log" 2>&1 &
server_pid=$!

ready=0
i=0
while [ "$i" -lt 100 ]; do
  if curl -s -o /dev/null --max-time 1 -X POST "$BASE/chat/completions" \
      -H 'Content-Type: application/json' -d '{}'; then
    ready=1
    break
  fi
  i=$((i + 1))
  sleep 0.05
done
[ "$ready" = 1 ] || { echo "mock server did not start" >&2; cat "$tmp/server.log" >&2; exit 1; }

mkdir -p "$tmp/home/.vimpi" "$tmp/work"
cat >"$tmp/home/.vimpi/config.json" <<EOF
{
  "provider": "openai",
  "model": "mock-model",
  "base_url": "$BASE",
  "api_key": "test-key",
  "resume": 0,
  "auto_approve_all": 1,
  "tools": ["bash"]
}
EOF
printf 'Project rules: be brief.\n' >"$tmp/work/AGENTS.md"

run_case() {
  name=$1
  approve=$2
  out="$tmp/$name.txt"
  echo "== $name =="
  if ! VIMPI_HOME="$tmp/home" VIMPI_E2E_WORK="$tmp/work" \
      VIMPI_E2E_OUT="$out" VIMPI_E2E_APPROVE="$approve" \
      "$VIM" -Nu NONE -n -i NONE -es -S "$root/test/e2e.vim"; then
    echo "e2e failed ($name); transcript:" >&2
    cat "$out" 2>/dev/null >&2
    exit 1
  fi
  grep -q 'All done\.' "$out" || { echo "missing final answer" >&2; cat "$out" >&2; exit 1; }
  echo "ok"
}

run_case basic 0
if [ "${1:-}" = "--approve" ]; then
  run_case approve 1
fi

echo "e2e passed (port $PORT)"
