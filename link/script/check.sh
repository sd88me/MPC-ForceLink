#!/bin/sh
# Offline checks of ForceLink.lua, no device needed:
#   1. Lua 5.4 syntax (luac5.4 -p)                    2. the mock-API tests (test_forcelink.lua)
#   3. Akai's check_controller_script.py               4. every API path the tests reach, against Akai's api-reference.md
# Needs Akai's MPC SDK (AKAI_SDK, default ~/akai-sdk-review/mpc-sdk) and lua5.4 + luac5.4 on the PATH, or Docker
# (an image with Debian's lua5.4 is built once as forcelink-lua54).
# Akai's checker warnings that are expected: the base name 'ForceLink' (renaming it renames the device), the two
# forward-declared locals applyLanesRef / laneSelRef, and a "colon call" it reads inside log strings.
set -eu
cd "$(dirname "$0")"
SDK=${AKAI_SDK:-$HOME/akai-sdk-review/mpc-sdk}
DOCS=$SDK/features/code/midi-controller-scripts
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
if command -v lua5.4 >/dev/null && command -v luac5.4 >/dev/null; then
    lua() { "$@"; }
else
    docker image inspect forcelink-lua54 >/dev/null 2>&1 || printf 'FROM debian:bookworm-slim\nRUN apt-get update && apt-get install -y --no-install-recommends lua5.4 && rm -rf /var/lib/apt/lists/*\n' |
        docker build -q -t forcelink-lua54 - >/dev/null
    lua() { docker run --rm -u "$(id -u):$(id -g)" -v "$PWD/../..:/f" -v "$T:$T" -w /f/link/script forcelink-lua54 "$@"; }
fi
lua luac5.4 -p ForceLink.lua && echo "1. syntax ok"
lua lua5.4 test_forcelink.lua > "$T/test.txt" || { grep -v ' ok$' "$T/test.txt"; exit 1; }
echo "2. tests: $(grep -c ' ok$' "$T/test.txt") ok"
echo "3. Akai's checker:"
python3 -I "$DOCS/skills/write-mpc-controller-script/check_controller_script.py" ForceLink.ini | sed 's/^/   /' || true
lua lua5.4 ../../tools/api_trace.lua ForceLink test_forcelink.lua "$T/trace.txt" >/dev/null
python3 -I ../../tools/akai_api_index.py "$DOCS/docs/api-reference.md" > "$T/akai_api.json"
python3 -I ../../tools/api_check.py "$T/akai_api.json" "$T/trace.txt" > "$T/api.txt"
echo "4. API paths the tests reach: $(grep -c -- '-> OK' "$T/api.txt") match Akai's reference; others:"
grep -v -- '-> OK' "$T/api.txt" | grep -v '^== OK' | sed 's/^/   /'
