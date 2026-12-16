#!/bin/sh
# Link-mode build (dev box): the controller script and the device files, gathered here.
#   default     sign the script for MPC 3.10.0.49. The checksum is derived with the salt read from your own MPC binary
#               (MPC_BIN, default ../../local/MPC); the salt itself is never written anywhere. Keep that ForceLink.ini
#               (and this folder) out of any public repo.
#   UNSIGNED=1  MPC 3.11 and later: no checksum= line and no MPC binary needed. The Live III loads it with the
#               "Unverified Controller Scripts" enhancement switched on (Akai's MPC SDK, midi-controller-scripts).
# Run ./check.sh first: syntax, the mock-API tests, Akai's script checker and the API trace check.
set -eu
cd "$(dirname "$0")"
P=../..
cp ForceLink.ini.in ForceLink.ini
if [ "${UNSIGNED:-0}" = 1 ]; then
    echo "link build: unsigned (MPC 3.11, Unverified Controller Scripts on)"
else
    python3 $P/tools/sign_script.py "${MPC_BIN:-$P/local/MPC}" ForceLink.lua ForceLink.ini >/dev/null
fi
cp $P/force-link/flsurf $P/force-link/flsurf.a64 $P/force-link/handshake.syx $P/spoof/forcespoof.so .
echo "link build: $(grep -c '^checksum=' ForceLink.ini) checksum line, files: $(ls | tr '\n' ' ')"
