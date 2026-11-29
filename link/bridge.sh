#!/bin/sh
# forcelink bridge: the optional MPC Clip Bridge addin on the Live III, which STEP SEQ on the Force's own track needs.
# It is stampman3000-jpg's project (MIT, github.com/stampman3000-jpg/mpc-clip-bridge), not part of force-link: this
# fetches one fixed commit of it, builds it with its own build script (Docker, aarch64) and runs its own installer.
#   forcelink bridge build            fetch and build only: local/clip-bridge/pkg (nothing touches a device)
#   forcelink bridge install [-y|-n]  build, copy to the Live III, install. Restarts MPC (closes the open project):
#                                     asks first; -y doesn't ask; -n doesn't restart (it loads at MPC's next start)
#   forcelink bridge status           what the installed bridge answers
#   forcelink bridge remove [-n]      the bridge's own uninstaller
# The bridge hooks MPC at addresses of known builds and stays inert on any other. PIN was tested with force-link on a
# Live III, MPC 3.10.1.12 (upstream lists that Gen 2 profile as untested). To move PIN, test the new commit first.
set -eu
H=$(cd "$(dirname "$0")" && pwd)
REPO=https://github.com/stampman3000-jpg/mpc-clip-bridge
PIN=6168796770665f32ac1decf1d174077d0a8936e4
W=$H/../local/clip-bridge
SRC=$W/src
PKG=$W/pkg
DEV=/data/mpc-addins/clip-bridge
STAGE=/tmp/clip-bridge-pkg
die() { echo "error: $*" >&2; exit 1; }
live3() {
    [ -n "${LIVE3:-}" ] || { [ -f "$H/hosts.conf" ] && . "$H/hosts.conf"; }
    [ -n "${LIVE3:-}" ] || die "no LIVE3=<ip> in $H/hosts.conf"
}
on() { ssh -o BatchMode=yes -o ConnectTimeout=8 root@"$LIVE3" "$1"; }

build() {
    [ -d "$SRC/.git" ] || { mkdir -p "$W"; git clone -q "$REPO" "$SRC"; }
    git -C "$SRC" cat-file -e "$PIN^{commit}" 2>/dev/null || git -C "$SRC" fetch -q origin
    [ -z "$(git -C "$SRC" status --porcelain)" ] || die "$SRC has local changes: move it away and run again"
    git -C "$SRC" checkout -q --detach "$PIN"
    [ "$(git -C "$SRC" rev-parse HEAD)" = "$PIN" ] || die "could not check out $PIN"
    bash "$SRC/build_aarch64.sh"
    mkdir -p "$PKG"
    cp "$SRC/build/aarch64/mpc_clip_bridge.so" "$SRC/build/aarch64/mpc-clip-ctl" "$SRC/LICENSE" \
       "$SRC/packaging/addin.manifest" "$SRC/packaging/addin-lib.sh" "$SRC/packaging/install.sh" \
       "$SRC/packaging/uninstall.sh" "$PKG/"
    # the installer reads the package's CPU from this file and takes a package without it for 32-bit ARM
    printf '{"arch": "aarch64"}\n' > "$PKG/mpc-plugin.json"
    echo "built MPC Clip Bridge $PIN (by stampman3000-jpg, MIT): $PKG"
}

cmd=${1:-}
[ $# -eq 0 ] || shift
case "$cmd" in
build) build ;;
install)
    yes=0; restart=""
    for a in "$@"; do case "$a" in -y) yes=1 ;; -n) restart=-n ;; *) die "usage: forcelink bridge install [-y|-n]" ;; esac; done
    live3
    on true || die "no SSH to the Live III (after a reboot, run the autorun stick first)"
    build
    if [ $yes = 0 ] && [ -z "$restart" ]; then
        printf 'This restarts MPC on the Live III: save the open project first. Continue? [y/N] '
        read -r ok
        case "$ok" in y|Y|yes) ;; *) echo "cancelled"; exit 1 ;; esac
    fi
    on "mkdir -p $STAGE"
    scp -q -o BatchMode=yes "$PKG"/* root@"$LIVE3":$STAGE/
    on "cd $STAGE && sh install.sh -y $restart"
    [ -n "$restart" ] || echo "check with: forcelink bridge status (give MPC a minute)" ;;
status)
    live3
    on "[ -x $DEV/mpc-clip-ctl ] || { echo 'not installed'; exit 0; }
        [ ! -f $DEV/disabled ] || echo 'switched off: $DEV/disabled exists'
        $DEV/mpc-clip-ctl hello || echo 'installed, not answering (MPC not restarted since, or a build it does not know)'" ;;
remove)
    restart=""
    case "${1:-}" in "") ;; -n) restart=-n ;; *) die "usage: forcelink bridge remove [-n]" ;; esac
    live3
    if [ -z "$restart" ]; then
        printf 'This restarts MPC on the Live III: save the open project first. Continue? [y/N] '
        read -r ok
        case "$ok" in y|Y|yes) ;; *) echo "cancelled"; exit 1 ;; esac
    fi
    on "[ -f $DEV/uninstall.sh ] || { echo 'not installed'; exit 0; }; sh $DEV/uninstall.sh -y $restart" ;;
*) echo "usage: forcelink bridge build | install [-y|-n] | status | remove [-n]"; exit 2 ;;
esac
