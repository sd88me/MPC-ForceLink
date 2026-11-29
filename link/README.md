# Force link: an Akai Force as an extra control surface for an MPC Live III

**link** is the setup: the Live III runs the MPC 3.10 app as itself (all its own controls and modes native); the
Force's own MPC is stopped and its pads, buttons, Q-links and OLEDs drive the Live III through the ForceLink
controller script, over the network. The Force's MATRIX / NOTE / STEP SEQ modes run in parallel with whatever the
Live III shows. **stock** is both devices running their own MPC.

The Live III runs stock MPC 3.10.1.x (tested on 3.10.1.8; no overlay kit any more). Its normal setup is link: the
addin's boot hook brings it up in link at every boot. The Force is switched on the device: hold MAIN + MENU until MENU
blinks, then press MENU (either device; `docs/DEVICE_SWITCH.md`). The Live III never restarts for that.

## Dev box

    ./forcelink link | stock       # switch both devices (stock = no Force Link port or controller script on the Live III)
    ./forcelink status
    ./forcelink install            # copy/refresh the device files after a build (../build.sh)
    ./forcelink addins             # install the MAIN + MENU switch addins on both devices, fresh token
    ./forcelink cap start | cap stop <name>   # record the Force controller's USB traffic (Force in stock)
    ./forcelink capture            # Force stock; Live III on 3.10 with its own controller, traffic logged

`hosts.conf` holds the two IP addresses (`FORCE=`, `LIVE3=`); it lives in `../local/`, out of git. Each switch restarts
MPC on the device that changes, which closes the open project: save first.

## What runs where

| Piece | Where | What |
|---|---|---|
| `flsurf` | Force `/data/forcelink` | owns the controller in link (handshake, heartbeat), serves it as plain MIDI on TCP 6770; drops DFU commands; `F0 7D 46 <text> F7` runs an OLED/LED command (flcmd); with `-s` watches MAIN + MENU |
| `forcelink-switch` addin | Force `/data/mpc-addins/forcelink-switch` | in stock: watches MAIN + MENU inside the Force's own MPC |
| shim `forcespoof.so` (addin `forcespoof`) | Live III `/data/mpc-addins/forcespoof` | opens the "Force Link" ALSA sequencer port inside MPC and relays it to flsurf (`b.conf` = the Force's IP); watches MAIN + MENU; no identity spoofing in link |
| `ForceLink.ini/.lua` | Live III `/nvme/MPC Documents/Devices/ForceLink/` (copied by `link.sh link`) | the controller script, signed (the salt is the same in 3.10.0.49 and 3.10.1.8) by `script/build.sh` (checksum only; the salt is read from your own MPC binary and never stored) |
| `boot.sh`, `home.conf` | Live III `/data/mpc-addins/forcespoof` | run by the boot stick once per boot: brings the Live III up in link |

Script features: MATRIX (8x8 clip window, colours, launch, row launch, arrows), NOTE (drum tracks in the real Force's
bank layout; other tracks plain notes in the Live III's scale), STEP SEQ (32 steps from the clip's real notes; lane and
level pads played by flsurf; entering it launches the clip while MPC plays, or arms it for the next PLAY), plugins with
the 16-pad drum layout patch treated as drum tracks, SHIFT + lower buttons 7 / 8 (in STEP SEQ also UP / DOWN) = octave on melodic tracks, SHIFT + STEP SEQ = this plugin track drum / melodic, a single record arm follows the Force's track pick in NOTE / STEP SEQ, Q-links on
the OLEDs drawn like the real Force, KNOBS bank 1-8 / 9-16, PLAY / REC. Status and next steps: `HANDOFF_LINK.md`; device tests:
`../docs/DEVICE_TESTS.md`.

Offline tests: `script/test_forcelink.lua` (mock API), `../force-link/flsurf_test.c`, `combo_test.c`,
`flswitch_test.c`, `oled_test.c`, `cmd_test.c`; `../build.sh` runs them.

The earlier Force-identity setup (the Live III's MPC posing as a Force, formerly "version A") is archived in
`../archive/force-identity/` and git history.

## USB mode (optional; no Wi-Fi in the note path)
`link/forcelink usb on`, plug a USB-A to USB-B cable from a Live III USB-A port into the **Force's USB-B** port, then
`link/forcelink link`. The Force's USB hub (with its pad/OLED controller) is handed to the Live III by switching the
Force's `usb-mux` to `external`; `flsurf` (aarch64) then runs on the Live III against that controller and the shim dials
127.0.0.1. Round trip 0.24 ms instead of 31-50 ms over Wi-Fi (FINDINGS 31/32). The Force keeps only a switch listener
(`flsurf -W`) so MAIN + MENU still switches it back to stock (its MPC restarts and the mux returns to `internal`; Wi-Fi is
needed for that command). `forcelink usb off` goes back to Wi-Fi. Without the cable the Force is dark in USB mode.
Never leave the mux on `external` with the Force's own MPC running.
