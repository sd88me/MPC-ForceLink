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
the OLEDs drawn like the real Force, KNOBS bank 1-8 / 9-16, MIXER = the knobs set
volume / pan / sends 1-4 of the 8 tracks in the window (KNOBS picks which; SHIFT = fine), PLAY / REC. Status and next steps: `HANDOFF_LINK.md`; device tests:
`../docs/DEVICE_TESTS.md`.

Offline tests: `script/test_forcelink.lua` (mock API), `../force-link/flsurf_test.c`, `combo_test.c`,
`flswitch_test.c`, `oled_test.c`, `cmd_test.c`; `../build.sh` runs them.
`script/check.sh` checks the script against Akai's MPC SDK (github.com/inmusic-software/mpc-sdk, clone in `AKAI_SDK`): Lua
syntax, the mock tests, Akai's `check_controller_script.py`, and every API path the tests reach against Akai's
`api-reference.md`. For MPC 3.11, `UNSIGNED=1 script/build.sh` builds the script with no checksum and no MPC binary. Load it
with the **Unverified Controller Scripts** enhancement on. See `../docs/AKAI_SDK_REVIEW_PLAN.md`.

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

## STEP SEQ on the Force's own track (needs the MPC Clip Bridge)
With [MPC Clip Bridge](https://github.com/stampman3000-jpg/mpc-clip-bridge) installed on the Live III (by stampman3000-jpg;
MPC 3.10.1.12, its Gen 2 build reports as untested upstream, verified here 2026-11-29), STEP SEQ edits the clip of the
track picked **on the Force**, and the Live III stays where it is. `flsurf` talks to the bridge (`force-link/flseq.c`):
it shows and edits the clip, the script picks the track, lanes and page.

The bridge is optional and separate from force-link. `link/forcelink bridge install` (needs Docker and a network; the
Live III reachable over SSH) fetches the one commit tested with force-link, builds it, and runs the bridge's own
installer, which restarts MPC (it asks first). `bridge status` shows what it answers, `bridge remove` uninstalls it. It
only arms on MPC builds it knows (tested here: Live III, MPC 3.10.1.12); on any other it stays inert and STEP SEQ works
as before. The commit is pinned in `link/bridge.sh`.
- On this page the track buttons pick only the Force's track (in MATRIX and NOTE they also select it on the Live III).
  Press a track button twice quickly to select that track on the Live III from this page.
  LEFT / RIGHT page two bars; UP / DOWN (or SHIFT + lower 7 / 8) change octave.
- The playing clip of the track is shown, else the row selected on the Live III. With an empty slot of that track
  selected, STEP SEQ makes a clip there and launches it (stopped: it starts with the next PLAY). Otherwise STEP SEQ again
  launches the shown clip while MPC plays.
- Drum tracks and the plugins of mpc-vst-plugins' [16-pad drum layout](https://github.com/open-mpc/mpc-vst-plugins/tree/main/tools/mpc_patch)
  get drum lanes by plugin name (the list in `flseq.c` follows that patch's table). SHIFT + STEP SEQ overrides it.
- Lane pads sound only when the Force's track is the one armed track (or nothing is armed and it is MPC's track). With the
  Live III on the same track and one other track armed, the arm moves to it (when the page opens or a selection changes).
- While the shown clip plays, its current step is green. Scripts cannot read a clip's position, so it is counted from the
  sequence's playhead since the clip was seen to start (to the beat); a clip not seen starting is taken to be in step
  with the sequence. The page does not turn with the playhead (LEFT / RIGHT). Checked by hand 2026-11-30.
- Without the bridge STEP SEQ works as before, on MPC's current track.

