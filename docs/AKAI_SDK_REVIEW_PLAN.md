# Plan: review force-link against Akai's MPC SDK (draft 2026-12-16)

Akai's MPC SDK 1.0 (github.com/inmusic-software/mpc-sdk, MIT, describes MPC 3.11; clone `~/akai-sdk-review/mpc-sdk`, pinned in
mpc-controllers as `reference/mpc-sdk` at `980ef41`) documents officially the script interface, the MIDI of the Force's control surface,
Controller Mode, and the Ableton Live Control protocol. This plan checks, piece by piece, where it can make force-link simpler, need
less root, or need no Akai binary, and which bigger redesigns it opens up. Nothing here is tested yet. Every step marked **[device]** needs the
user at both units (MPC restarts close the open project).

## 1. Today's pieces and what the SDK offers

| Piece today | Why it exists | SDK route | Gain | Needs |
| --- | --- | --- | --- | --- |
| Signed `ForceLink.ini` (`tools/sign_script.py`, salt from `local/MPC`) | 3.10 refuses unsigned scripts | 3.11: **Unverified Controller Scripts** enhancement, no `checksum=` | Script build needs no Akai binary; anyone can build it | Live III on 3.11; keep the signed build for 3.10 |
| OLED font from the MPC binary (`gen_mpc_font.py`) | Look like the real Force | Ship our own bitmap font (`flfont_big.h` exists), or keep it as an optional extra | With the item above, `build.sh` needs no `local/MPC` | Visual check |
| MPC restart to load a new script | Scripts loaded once at start-up on 3.10 | 3.11: reload by switching the enhancement off and on | Faster dev loop; `link`/`stock` may not need to restart the Live III's MPC | Test whether `mpc.engine.SetUserSetting` or an `MPC.settings` edit can do the toggle |
| `forcespoof.so` (LD_PRELOAD on the Live III) for the "Force Link" ALSA port + MAIN+MENU watch | MPC must see a MIDI port for the script | (a) A plain ALSA sequencer client made by a daemon outside MPC, if MPC matches it like any port; (b) started from a **Launcher** tile (3.11) or the existing boot hook | No preload into MPC: survives MPC updates, no per-build offsets | **[device]** Does MPC list an external userspace ALSA seq port and bind the script to it? |
| Boot stick / Addin Restore to start link at boot | Launchers need a press | Keep the boot hook. Add a Launcher tile "Force Link on/off" on the Live III as the user-facing switch | Official, visible switch in the Mode menu | 3.11 + Launchers enhancement |
| `flsurf` on the Force (root, MockbaMod): handshake, heartbeat, serves the controller on TCP 6770 | The Force's controls must leave its own MPC | See section 2 (Controller Mode) and section 3 (Live Control) | Possibly no root on the Force | |
| Our decoding of Force surface MIDI (FINDINGS §10, usbmon) | No documentation existed | `features/protocols/controller-mode-midi/data/force.json` + `oled-displays.md`, `pads.md` | A second source to check `flcmd`/`floled`/pad RGB tables against; fill any gaps | Offline diff, section 4 step S2 |
| Lua script hygiene | | Akai's `check_controller_script.py` on `ForceLink.ini` (2026-12-16, offline): **1 error** (global `setLed`), 13 warnings: globals, `AddCCToScript` without `RemoveCCToScript`, `SetHandleSysex(true)` without `false` in `OnUnload`, one `:` call, `checksum` set, upper-case base name | Correct `OnUnload` matters: `OnLoad` runs again on every reconnection (Akai `script-lifecycle.md`) | Offline fix + mock test |

## 2. Redesign B: a stock Force in Controller Mode, plugged into the Live III by USB

The Force's Controller Mode turns it into a USB MIDI device (product ID `0x0040`). It has the same buttons, pads, LEDs, pad colours and OLEDs
that Akai's `force.json` map describes. The Live III is a USB host. So `ForceLink.lua` could open the Force's control-surface ports **directly** and drive them
with the documented messages: no `flsurf`, no `forcespoof`, no usb-mux trick, **no root on either device**, and the USB latency we already measured (0.24 ms).

Open questions (the SDK leaves out handshake and setup messages):
- **[device]** Does the Force in Controller Mode light up and send controls with no host handshake, or only after the desktop's start-up messages?
  If it needs them, the script can send them with `midiOut.SendMIDISysex` (we know the bytes from `flsurf`/`handshake.syx`).
- **[device]** Does the Live III's MPC list the Force's Controller Mode ports, and can a script's `.ini` match them?
- The Force's touch screen would show Controller Mode's waiting screen: Akai's Remote Screen SDK only ships macOS/Windows libraries,
  so nothing on the Live III can draw on it. MATRIX/NOTE/STEP SEQ live on pads and OLEDs today anyway.
- Cost: Wi-Fi mode is gone (USB cable only). Switching back to stock = leave Controller Mode on the Force (no MAIN+MENU addin needed).

## 3. Redesign C: a stock Force in Ableton Live Control mode

Live Control gives the Force's **own touch screen** a clip matrix, mixer and device page, and hands pads, buttons and Q-Links to a host over a
documented MIDI protocol (Force model ID `0x40`; hardware surface on channels 13/14). A force-link host would fill that screen from the Live III's state,
which the script already reads, and turn the Force's presses into script actions.

- **Transport:** the Force has **no USB Live Control port** (Akai table). Only the *Remote MIDI* network service is available, and its network
  protocol is not documented. **[device]** Capture it (likely RTP-MIDI/AppleMIDI: check UDP 5004/5005 and mDNS `_apple-midi._udp`). If it is
  RTP-MIDI, a small daemon on the Live III can speak it: no root on the Force.
- **Host:** the daemon translates Live Control messages to and from the ForceLink script (over the existing ALSA port), or the script speaks
  Live Control itself if the daemon only carries bytes. Keep-alive ping every 1-2 s (`F0 47 00 7F 00 F7`).
- **Gain:** touch-screen UI on the Force, stock firmware on the Force, official protocol. **Cost:** needs the Force on 3.11 (MockbaMod on 3.9.1 today);
  it is Akai's Live layout, not ours (MATRIX/NOTE/STEP SEQ would change); latency over Wi-Fi as today.

## 4. Steps

- **S1 (offline):** fix the checker's error and the `OnUnload` warnings in `ForceLink.lua`. Run `test_forcelink.lua` and the checker in `build.sh`.
- **S2 (offline):** script that diffs `force.json` against our tables (button notes, LED CCs and values, pad notes and RGB IDs, OLED SysEx). List the differences
  and gaps on both sides in FINDINGS.
- **S3 (offline):** build option `UNSIGNED=1`: no `checksum=`, no `local/MPC`; own OLED font. Document 3.11 install (enhancement on).
- **S4 [device, Live III 3.11]:** unsigned ForceLink loads; reload by toggle; does a toggle from a script or settings edit work.
- **S5 [device]:** external ALSA seq port without the shim (section 1 (a)).
- **S6 [device, ~30 min]:** redesign B probe: Force in Controller Mode into a Live III USB-A port; `aseqdump`/`amidi -l` on the Live III; minimal
  test script that lights one pad and logs a button. Decide B for the USB mode.
- **S7 [device, needs Force on 3.11]:** redesign C probe: capture Remote MIDI; ping/pong from a laptop with RTP-MIDI; paint one clip. Decide C.
- **S8:** write up in FINDINGS, and in mpc-controllers (`docs/akai-sdk.md` and limitations) wherever the official docs change a claim.

## 5. Decisions for the owner

1. Is moving the Live III to 3.11 for force-link fine (the signed 3.10 build stays available)?
2. Priority between B (USB, no root, quick probe) and C (touch screen, needs the Force on 3.11, bigger)?
3. Keep the MPC-binary OLED font as an option, or switch to our own font everywhere?
