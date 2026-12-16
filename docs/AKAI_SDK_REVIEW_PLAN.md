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

## 4a. Results of the offline steps (2026-12-16)

Run with `link/script/check.sh` (new): Lua 5.4 syntax, the mock-API tests, Akai's `check_controller_script.py`, and an
**API trace**: the tests run with every access to `mpc` and `ForceLink` recorded (`tools/api_trace.lua`), and each path
and argument count is compared with Akai's `api-reference.md` (`tools/akai_api_index.py`, `tools/api_check.py`).
Nothing here was run on a device.

**What matches Akai.** All 338 API paths the tests reach are in Akai's reference with the right argument counts. The one
exception is `ShowTUIFeedback` with one argument, which Akai's own scripts also use. Every member name in the script exists
in Akai's reference. Every Force note, LED CC, pad note and pad RGB ID in `ForceLink.lua` (`BTN`, `PASS`, `LAUNCH0`, `TRACKSEL0`,
`TRACKARM0`, `PAD0`) matches `force.json`. The pad colour SysEx (`65`, 7-bit colour = 8-bit halved) and the OLED packed
display message (`0B`, MSB-first 7-bit packing, length = 5 + data) in `flcmd.c` / `floled.c` match `pads.md` and
`oled-displays.md`. The incoming-SysEx byte caveat (`27 5C 0A 0D`) is already handled by `stepsnap.c`'s escape (FINDINGS §36).

**Fixed in `ForceLink.lua` (S1):**
- **OnUnload undid almost nothing.** Akai: MPC keeps mappings and listeners across `OnUnload` and calls `OnLoad` again on
  reconnection, so every reconnect stacked a second set of 128 clip listeners and 32 Q-link listeners. `OnUnload` now stops
  every listener, removes every note mapped to the script (tracked by `mapNote` / `unmapNote`), the encoder CC, SysEx
  handling, Q-link fine adjust and (with `ResetControls`) the NOTE-mode pad and Q-link mappings. It also releases anything of MPC's
  still held (passed Force buttons, the Q-LINK button, pads pressed for STEP SEQ) and leaves NOTE / STEP SEQ for MATRIX. New tests
  cover unload and reload. They fail on the old script.
- **Legacy STEP SEQ pad select** called `pads.Tap(pad, velocity)`. Akai: `Tap(pad)` takes no velocity, which matches the
  device note that all 16 levels sounded alike. It now uses `Press(pad, 0-1)` plus a release on the next tick, like the
  bridge page does.
- **Track count**: one `normalTracks.Count.value` read instead of up to 128 `Name` reads on every repaint. Each native call
  costs about 3 ms (COMMUNITY C12), and everything runs on MPC's UI thread. The name walk stays as the fallback.
  `followArm` stops at `Count` too.
- **3.10 discovery code removed**: the `walk(mpc)` probe on SHIFT + NOTE, the member dumps and `Help()` calls in `report()` (Akai:
  `Help()` output is discarded on 3.11), and the guessed names (`buttons`/`button`, `PressButton`, `Brightness`,
  `mpc.clipMatrix.clipProperties`). The step sequencer's `Tap` / `LightBrightness` and `clipMatrixAperture.clipProperties` are
  used as Akai documents them. `report()` is now one line and includes `mpc.engine.Version()` on 3.11.
- Globals: `setLed`, `laneSelRef`, `applyLanesRef`, `liveScale` and `snapOffSaid` are now locals, and `launchSelectedClip` is defined where it was
  declared. Akai's checker now reports 0 errors (was 1). The 5 warnings left are expected: `checksum` in the signed build, the
  base name `ForceLink` (renaming it renames the device), two forward-declared locals it reads as globals, and a "colon call"
  it finds inside log strings.
- The test mock now puts `clipProperties` where Akai documents it (on the aperture, not on the device table).

**S3:** `UNSIGNED=1 ./build.sh` builds for 3.11 with no `checksum=` and no MPC binary. The OLED font
(`gen_mpc_font.py`) still needs `local/MPC` for `flsurf`: not changed yet (decision 3).

**Gaps on Akai's side** (for mpc-controllers `docs/akai-sdk.md`, S8):
- `force.json` has `lights: []` and no RGB buttons for Force. The real Force colours 16 track buttons with the pad
  SysEx at RGB IDs 64-79 (FINDINGS §21). Its track-select and track-assign rows have no LED entry.
- `force.json` is marked `presence_confirmed: false`. Our usbmon captures confirm the button and pad tables above.
- Pacing: Akai sends at most one OLED display every 20 ms. `flsurf` paces SysEx at 3 ms, which works on our Force.

**Device tests this needs (S4, with the user):** reconnect (stop and start `forcespoof`'s port, or toggle the enhancement on
3.11). Check that the log shows one `paint` per clip change, not two, and that the pads, knobs and STEP SEQ still work. Check that the legacy STEP SEQ
level pads sound at 16 levels. Check that the matrix column count follows added tracks (`tracks (matrix columns) = n` in the log).

**New feature ideas from the API** (not built):
- Scene and clip names: `sceneProperties[row].Name` / `clipProperties[c][r].Name`, listenable, on the Force's OLEDs when a
  launch button or pad is held (the real Force shows names on its screen).
- Track names, colours and selection from `trackProperties[col]` (listenable) for the 16 RGB track buttons (IDs 64-79), instead
  of polling `normalTracks`.
- MASTER button: `clipMatrixAperture.ActiveMatrix = "Master"` with `SetFollowsTUIActiveMatrix(false)` shows the master tracks'
  matrix on the Force, as the real Force does.
- Plugin presets on the knobs page: `currentTrack.PluginPresetName` / `NextPluginPreset()` / `PrevPluginPreset()` with SHIFT +
  arrows on a plugin track (useful for our own VST ports).
- Mixer page: `normalTracks[i].Volume` / `Pan` / `Send1-4` (read/write, listenable) on the 8 knobs, with the names and values on the OLEDs.
  This is the Force's own MIXER button, which today is passed to MPC.
- Track mutes direct: `mappings.tracks.mutes.AddNoteToTrackMute` for the lower row in MUTE mode skips the script's
  queue (Akai: direct mappings have less latency).
- `ui.popups.ShowInfoPopup` for errors that need reading (Clip Bridge missing, wrong MPC build) instead of a short TUI message.
- Launcher tile "Force Link on/off" (3.11 Launchers) running `link/live3/link.sh`; see section 1.

## 4b. MIXER knob page (built and device-tested 2026-12-16)

MIXER turns the 8 knobs into volume / pan / sends 1-4 of the window's 8 tracks (Akai's `normalTracks[i]` properties);
KNOBS picks the parameter, SHIFT = fine, MIXER again = Q-links. Device test on the Live III (MPC 3.11.0.12) with the
Force linked over USB: name view, value view and volume change, KNOBS to pan with SHIFT, and back to Q-links all passed;
no errors in MPC's log. Not yet tried: sends, scrolling the window while the page is on, and a disconnect / reconnect
with the page on.

## 5. Decisions for the owner

1. Is moving the Live III to 3.11 for force-link fine (the signed 3.10 build stays available)?
2. Priority between B (USB, no root, quick probe) and C (touch screen, needs the Force on 3.11, bigger)?
3. Keep the MPC-binary OLED font as an option, or switch to our own font everywhere?
