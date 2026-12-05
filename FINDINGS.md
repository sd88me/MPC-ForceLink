# Push 2 → Force-style controller for MPC Live III: offline findings (2026-10-10)

**Terminology (2026-10-25):** sections below say "version B" for what is now called **link** (the Force as an
extra surface for the Live III) and "version A" for the archived Force-identity setup.

Sources: `~/roms/L3_MMC` (MMC dump, rootfs = p10, MPC **3.10.0.23** aarch64, product code **ACVG**, RK3588),
Force 3.9.1 rootfs in `~/fwcmp/F`, KikGen libs and wiki and Ableton push-interface in `ref/`. No hardware has been tested.

## 1. MPC 3.10 has an official Lua controller-script layer (new, not in Force 3.9.1)
- Engine: Lua 5.4 + sol2, built into `/usr/bin/MPC`. Example script: `/usr/share/Akai/SME0/Devices/Akai/mpkMiniMkIV.{ini,lua}`.
- `.ini` holds the port-name matches (`input=` and `output=`, in order = port index), `script=` and `checksum=`.
- Search dirs: `/usr/share/Akai/SME0/Devices` **and** `<user root>/MPC Documents/Devices`. User root is chosen from
  devicetree flags: `/storage`, `/data/UserData`, `/nvme` (`inmusic,nvme-fitted`) or `/sdcard`. On the Live III it's
  probably `/nvme`, so the folder is the internal drive's `MPC Documents/Devices/`. **Confirm on hardware.**
- **Checksum = sha256(lua_bytes ‖ 36-char salt)**. The salt is XOR-obfuscated in the binary at file offset
  0x5295d30 (key 0x5f694973d3c78945, decoded by the initializer at 0xc9e148). Verified against the shipped MPK script.
  `tools/sign_script.py <MPC> <lua> [ini]` signs a script. The salt is only ever read from your own dump; don't publish it.
- Verification (fn 0x2069900) is skipped when `getHardwareProduct()` (0x270b830, reads `inmusic,product-code`) is 0,
  meaning desktop MPC software has no checksum gate. That's useful for iterating on a PC first if desktop 3.10 ships the
  same engine (unverified).

### API surface relevant to a Force-style surface (from registered names and docstrings in the binary)
| Need | API |
|---|---|
| 8×8 clip launch | `clipMatrixAperture.SetColumns/SetRows` (≤16×16), `TriggerClip(c,r)`, `TriggerRow(r)`, `StopClipsOnTrack(c)`, `SelectClip`, `SelectTrack`, `MoveToColumn`, `clipProperties[c][r].Colour/State/Selected` (listenable; states Stopped/WillPlay/Playing/WillRecord…), `sceneProperties`, `trackProperties`, `Show()`/`SetLabel()` draws the aperture on the MPC screen |
| Track select / mute / solo / arm | per-track `mute`, `solo`, `recArm` (writeable), track colour; `currentTrack.Next/Previous`; `mutes.AddNoteToTrackMute` |
| 8 encoders → Q-links | `qlinks.AddInfiniteCCToQLink` (1–63 cw / 64–127 ccw, the same scheme Push 2 uses), `SetInfiniteCCMagnitude`, `SetQLinkFineAdjust`, `Touch`, per-qlink `TargetName`, `ValueString`, `IsTouched`, `Rotate(delta)` |
| Pads | `pads.AddNoteToMpcPad` (16, with velocity), `AddNoteToForcePad`, `AddNoteToVirtualPad`, `pads[i].Colour` (listenable), `PressVirtual/TapVirtual` |
| Force buttons (virtual press) | `controlSurface.buttons.force.{launch,note,stepSeq,clip,mixer,matrix,mute,recArm,select,edit,copy,assignA,assignB,master,stopAll,trackSelect1-8,trackAssign1-8,rowLaunch1-8,…}` with `Press/ReleaseAll/DoublePress` (documented as "Force Control Surface.") |
| Step sequencer | `stepSequencer` interface, sequence event API (`CreateNoteEvent`, `DeleteEvent`, `SetNoteVelocity`, `Events`…), transport and position (`sequencer.*`, `BeatPosition`) |
| Modes / UI | `engineMode.RequestModeChange/GetAvailableModes/CurrentMode`, `ui.ShowTUIFeedback`, `popups.*` |
| LEDs / Push config | `midiOut.SendMIDINoteOn/CC/Sysex(outputIndex)`, `script.AddNoteToScript/AddCCToScript` → `HandleMIDINoteOn/CC/Sysex`, `timer` |

## 2. What cannot be done with a Lua script alone
- **Push 2 display**: it's a USB bulk endpoint driven via libusb (VID 0x2982, PID 0x1967, 960×160), not MIDI. Lua has no USB access.
- **Root on Gen2**: SSH needs an Akai-signed cert (`az01-ssh-login`), and the rootfs is signed. No LD_PRELOAD or native
  helper is possible, so the KikGen IamForce route (spoof ADA2 + rawmidi hooks) is **blocked on the Live III**.
  It would otherwise be viable: Force control-surface code (`ADA2PadStepSeqResponder`, `ADA2QLinks`, `ADA2TrackAssign`,
  `ForceLaunchButtons`…) and the ADA2 product entry are all compiled into the 3.10 aarch64 binary.
- **Scale/note layouts on 64 pads**: no obvious "play note into the track" call. Options: 16-pad `AddNoteToMpcPad` with
  MPC pad-perform scales, `AddNoteToVirtualPad` (count unknown), or remap outside the MPC (bridge).

## 3. Architectures
- **A. Pure Lua script (no hacks)**: Push 2 plugged straight into the Live III. Covers clip matrix, scenes, track
  select/mute/solo/arm, Q-links on encoders, velocity pads, LEDs and the touch strip. Parameter names appear on the MPC screen, and the Push display stays dark.
- **B. A + small Linux bridge** (Pi 4/CM4/Zero 2 W with a USB-gadget port): the Push connects to the bridge, and the bridge presents USB-MIDI to the MPC.
  The Lua script streams Q-link names, values, track names and colours as sysex to the bridge, which renders the 8-column display
  (Force-style per-knob readouts) and can do the 64-pad scale remapping. This is the only route that gets you everything.
- **C. IamForce-on-Gen2**: blocked until a Gen2 root exists.

## 4. Hardware test checklist (in order)
1. Signed hello-world `.ini/.lua` in `MPC Documents/Devices/Push2/` → does it load? Where's the log?
2. Push 2 ALSA port names on the Live III (`Ableton Push 2 MIDI 1/2`?), and whether bus power is enough (LEDs dim without the PSU).
3. Infinite-CC sign convention vs Push 2's two's complement.
4. Whether `buttons.force.*` and `AddNoteToForcePad` do anything on non-Force hardware.
5. Virtual pad count and whether `AddNoteToVirtualPad` can carry a 64-pad note layout.

## 5. Live III on 3.9.1 (from `MPC-3.9.1-Gen2-update.img`, rootfs xz at 0x21a7870, MPC 3.9.1.2 f3af35cdc95)
- The Lua device-script loader already exists and uses the same search dirs (system `Devices` + `<root>/MPC Documents/Devices`),
  but the stock firmware ships **no** scripts.
- **No checksum**: the `.ini` parser (0x1a8bb00) reads only `device`, `manufacturer`, `input`, `output` and `script`. There's no
  `scriptVersion` or `checksum` string, and no SHA call reachable from the loader. Unsigned user scripts should load (untested).
- It's the **mapping-only** subset: `AddNoteToMpcPad/ForcePad`, `AddNoteToControl/AddCCToControl` (incl. Force button keys),
  `AddInfiniteCCToQLink`, `AddNoteToScript` + handlers, `SendMIDINoteOn/CC/Sysex`, `timer`, `TapVirtual`.
- **Missing vs 3.10**: `clipMatrixAperture` (clip grid + clip colour/state), per-track mute/solo/recArm properties,
  qlink `TargetName`, `HandleMIDISysex`, `RequestModeChange`, `ShowTUIFeedback`, `AddNoteToVirtualPad`.
  So there's no clip-state or Q-link-name feedback, and no way to know what a knob controls.

## 6. Push 1: the display is plain MIDI SysEx, so a Lua script can drive it
Source: Ableton's Push 1 remote script (`ref/push1/Sysex.py`, `consts.py`, `pushbase_sysex.py`). Push 1 was built by Akai (manufacturer ID 0x47).
- Character LCD, 4 lines × 68 chars, in 4 blocks of 17 (2 encoders per block, so 8.5 chars per knob).
- Write line n (0–3): `F0 47 7F 15 <18+n> 00 45 00 <68 ASCII bytes> F7`. Clear line: `F0 47 7F 15 <1C+n> 00 00 F7`.
- Custom glyphs: 0x00/0x01 up/down arrows, 0x03/0x04 bar left/right, 0x05 split block, 0x06 split dash, 0x1D full block,
  0x1C ellipsis, 0x1E/0x1F right/left arrows, 0x7F select. Enough for Live-style value bars.
- Mode: `F0 47 7F 15 62 00 01 <0=Live,1=User> F7`. Welcome/goodbye: `F0 47 7F 15 01 00 01 <1|0> F7`.
- Aftertouch mode `…5C 00 01 <0 poly|1 mono> F7`, touch-strip mode `…63 00 01 <mode> F7`, pad sensitivity `…5D 00 20 …`.
- Pads: notes 36–99 with velocity, aftertouch. LEDs use a fixed velocity palette (no RGB SysEx). Encoders are relative two's
  complement plus touch notes, the same scheme as Push 2.
- With 3.10's `midiOut.SendMIDISysex` (pass the bytes without F0/F7) plus `qlinks[i].TargetName/ValueString` listeners, Push 1
  can show **per-knob name and value readouts with no bridge**. On 3.9.1 there's no `TargetName`, so only script-chosen labels and bars.
- The MPC already ships `Midi Learn/Ableton Push 1.xmm` (basic note/CC map).

## 7. Autorun = a MockbaMod-style side-service route on Gen2 (Live III), no root/SSH needed
Confirmed in BOTH the 3.10 (ACVG) and 3.9.1 Gen2 MPC binaries, offline. This is a bigger lever than the Lua layer.

- **The MPC app itself runs shell scripts.** When a mounted drive (scanned under `/media/...`, i.e. a USB stick/SD)
  contains an `autorun` set, MPC parses `autorun.json` (rapidjson: `scripts[]` with `path`, `message`, `askQuestion`,
  `yes/noButtonText`), shows "About to run script: ", and on confirm launches the script with a shell.
  Loader at `0x2746cc0`; path built at `0x2747958` ("autorun"); JSON schema parser `0x2744640`.
- **The integrity check is plain, unsalted SHA-256.** `autorun.check` is compared against the hex SHA-256 of the script
  file (hash wrapper `0x2743d00`→`0x2743f2c`→SHA core `0x10d7600`). It does **not** touch the Lua salt global
  (`0x7dc7928`), the salt blob or the XOR key — unlike the device-script checksum. So for any script you write,
  `sha256sum script.sh > autorun.check` satisfies it. (Matches KikGen's "looks like a SHA256 key" note; they didn't
  realise it's trivially regenerable.) **No Akai secret, no signing, no SSH, no defeating the signed rootfs.**
- **Privilege + persistence.** The MPC service runs as root, and the KikGen example script freely does
  `systemctl stop/start inmusic-mpc`, so the autorun script runs with root. A script can therefore launch a **detached
  background daemon** (`nohup mydaemon & disown`) that keeps running after the script returns and MPC restarts — exactly
  the MockbaMod "side service alongside MPC OS" model, but reached through an official, unsigned path.
- **So the Push 2 display IS reachable this way:** a native aarch64 libusb daemon, dropped on a USB stick and started by
  autorun, can claim the Push 2's bulk *display* interface (VID 0x2982 PID 0x1967, 960×160) while MPC keeps the Push's
  *MIDI* interface over ALSA. The Lua device-script then streams qlink names/values/track data to that daemon over a
  virtual MIDI port (or a local socket), and the daemon renders the 8-knob Force-style screen. **No Raspberry Pi needed.**

### Still UNVERIFIED (hardware needed) — do not treat as working yet
1. That autorun actually triggers on a Live III and from which drive/path (USB-A stick root? a specific folder?). KikGen's
   example was an MPC One on older firmware; confirm the trigger on this device/firmware.
2. That a backgrounded daemon survives the `trap ... EXIT` / MPC restart and isn't killed with the script's session.
3. USB arbitration: that MPC grabs only the Push 2 MIDI interface and leaves interface 0 (display) claimable by libusb.
4. Build: the daemon must be aarch64, glibc ≤ 2.39 (matches the rootfs), statically link or bundle libusb.
5. Autorun runs as root with no sandbox — a bad script can brick the device. Test on a disposable setup.

## 8. Firmware comparison: 3.9.1 vs 3.10 (pickup notes, 2026-10-11)

| Capability | 3.9.1 | 3.10 |
|---|---|---|
| Lua device-script loader | present, NO checksum (unsigned loads) | present, checksum = sha256(lua ‖ salt); tools/sign_script.py regenerates it |
| Lua API breadth | mapping subset only: pads, note layouts, transport, encoders -> Q-links | adds clip-matrix aperture, track mute/solo/recArm, qlink names |
| Force-style launch grid / mute-solo-arm row | NO | YES |
| autorun.json launcher (root shell scripts from /media) | present (seen in binary) | present, verified |
| autorun.check | ASSUMED plain unsalted sha256 (same codebase) — NOT yet traced in 3.9.1 | VERIFIED plain unsalted sha256 (wrapper 0x2743d00) |
| Push 2 display via autorun-launched libusb daemon | version-independent (USB, not Lua) | same |
| Push 1 LCD (SysEx from Lua) | works, but Lua has no names/state to show -> values only | works with names + values |

### Data feed for the display daemon on 3.9.1
Lua can't see track names/clip state, so the daemon would need to: (a) listen on ALSA for MPC's own pad/CC feedback, (b) draw only knob values exposed by the mapping layer, and/or (c) use Private-port button/LED traffic (see memory: force-remote-buttons).

### Recommendation
- 3.10 for the full Force-style layout. 3.9.1 for no-checksum simplicity but a reduced feature set.

### Open items to pick up later
1. Trace the 3.9.1 autorun.check validator (confirm unsalted; find its hash wrapper address in g2_391/MPC) — use tools/xref.py / callers.py with PYTHONPATH=pylib.
2. Hardware unknowns (both versions): autorun trigger path on Live III, daemon survival across MPC restart/trap EXIT, USB interface arbitration (MPC vs libusb on Push 2 display iface), aarch64 build vs glibc <= 2.39.
3. Drafts still to write: autorun.json + self-signing autorun.check helper, libusb Push 2 display daemon skeleton, Lua feeder script.
4. Autorun runs as root unsandboxed — test with a disposable setup first.

## 9. Force as an extension of the Live III (2026-10-15)

Idea: use the Force as a hardware extension of the Live III (controller + display mirror). Unlike the Push 2 / Live III work, the Force is owned, rooted (MockbaMod) and testable now.

### Decision (user)
**Stop the local MPC on the Force and run our own daemon that mirrors the Live III.** Chosen over layering on top of a running local MPC, because the local MPC owns the buttons, LEDs and displays and would keep reacting locally. Correction to an earlier note: the Force DOES have separate per-knob displays (the Q-link displays). They are not just a region of the main screen.

### What the daemon must own once local MPC is stopped
| Item | Needed | Status |
|---|---|---|
| Inputs: buttons, 8x8 pads, Q-link knobs + touch | read raw from the Private port (ch1 notes, see memory force-remote-buttons) | readable; pad/encoder details to confirm |
| Pad / button LEDs (RGB) | ADA2 protocol output (KikGen docs; ADA2 code is in the 3.10 binary) | UNKNOWN, needs hardware capture |
| Per-knob Q-link displays | protocol to drive them directly | UNKNOWN: find how MPC drives them (ADA2 `ADA2QLinks`?) |
| Main touchscreen | our own renderer (force-shadow / DrmVnc style), touch events via evdev | feasible, existing work |
| Audio / MIDI | local MPC gone, so the Force makes no sound itself; it is a pure surface | by design |

### Live III side (feed)
3.10 Lua: `clipMatrixAperture` + `clipProperties[c][r].Colour/State`, `trackProperties`, `qlinks[i].TargetName/ValueString`, `buttons.force.*`, `stepSequencer`. The script streams state to the Force over MIDI sysex or a network daemon. The Force daemon renders grid LEDs, per-knob names/values and a mirrored screen, and sends presses/encoders back. On 3.9.1 there is no clip/Q-link name feedback, so the mirror would be very limited. Prefer 3.10.

### Transport (item 1, tested 2026-10-15 on the Force, kernel 6.18.26-az01)
- UDC `ff580000.usb` is a dwc2 OTG controller (`dr_mode=otg`, no extcon) in peripheral mode (GOTGCTL CONIDSTS=1). `libcomposite`, `usb_f_midi`, `usb_f_ecm`, `configfs` are built in.
- Created a `midi.usb0` gadget (1 in / 1 out, "Force Link", VID 1d6b PID 0104) and bound it. State went to `configured` with no cable from us, and the gadget enumerated on the Force's OWN hub (`usb 2-1.7`, "Force Hub"; ALSA cards `ForceLink` + `Link`). MPC grabbed both ports (`amidi` busy). Torn down afterwards; state `not attached`.
- Conclusion: the gadget stack works, but this controller appears wired, or cabled, into the Force's internal hub, so it may not be a free link to the Live III. **To test at the device:** re-create the gadget (the script was in the session scratchpad) with a USB-B cable to the PC / Live III host port. If `lsusb` / `amidi -l` on the far end shows it, the transport works; otherwise use Ableton Link (present in the Force binary, tempo/phase only) plus MIDI over the LAN.
- Note: with local MPC stopped, nothing else will have grabbed the gadget ports.

### Open items
1. Capture the pad/button LED and Q-link display protocol (run MPC, sniff the Private/ADA2 traffic, or read ADA2 code in the 3.9.1 binary).
2. USB-B cable test (above); decide USB-MIDI vs network transport.
3. Confirm the Force can run with local MPC stopped without a crash loop (cf. memory force-drmvnc-crashloop) and keep its screen/touch under our control.
4. Hardware item 4 from section 4 (`buttons.force.*` on non-Force hardware) applies to this mirror too.
5. Draft: Force daemon (input reader + LED/display writer), Live III Lua feeder.

## 10. Force controller protocol, sniffed live (2026-10-15)

Method: usbmon on the Force (MPC running, `/dev/usbmon2` binary; the text interface truncates each packet to 32 bytes, so use binary).
The controller is USB device `09e8:0040` (STM32 MCU) with MIDI cables: cable 0 = pad/OLED/system sysex, cable 1 = button LEDs (CC) and replies.
Tools: `tools/usbmon_bin_parse.py` (binary -> events), `tools/force_oled_decode.py` (OLED reassemble+render), `tools/force_usbmon_dec.py` (text capture decoder). Sample capture: `ref/force_usbmon_oled_capture.bin`.
Note: the first captures were empty because MPC was not in normal mode; MPC must be in the normal Force UI.
Matches KikGen's `MPC-internal-controller---Midi-aspects.md` (sysexId 0x40 = ADA2, 8 Q-links).

### Messages MPC -> controller (all verified on the wire unless marked)
| Message | Meaning |
|---|---|
| `F0 47 7F 40 65 00 04 <pad> <R> <G> <B> F7` | pad/button RGB LED, 7-bit R,G,B (0-127). Sent in bursts (the whole grid on a view change). pad indexes seen 0x00-0x3F+ (grid), 0x48/0x49 more. Also used for pulsing (idx 0/1 swept over time, ~10 Hz) |
| `B0 <button> <state>` on cable 1 | button LED (CC number = button, value 0 off, 1 dim, 3 bright, sometimes other); tap blinks `B0 35 01/03` at ~2 Hz |
| `F0 47 7F 40 0B <lenH><lenL> <disp> <y0> <y1> <x0> <x1> <packed> F7` | **Q-link OLED pixel write**. disp 0-7 = the 8 per-knob 128x32 OLEDs (disp 16 = a further display, region pages 1-3 x 24-100, purpose unknown). len = 5 + packed bytes (14-bit 7+7). y0,y1 are 8-px PAGES (0-3), x0,x1 columns 0-127. Pixel data = 7-bit packed, MSB-first bit stream, re-cut into bytes; each byte = one column of 8 vertical pixels (LSB = top), laid out page by page, then column by column. packed len = ceil(pages*cols*8/7). Verified: decoded text renders correctly ("AUDIO 001 ..." per-display) |
| `F0 47 7F 40 0A 00 07 <disp> 00 03 00 7F 00 00 F7` x8 | per-OLED setup/mode, sent once per display on a KNOBS-view switch (meaning not decoded: mode, contrast?) |
| `F0 47 00 40 52 00 04 13 75 21 69 F7` | heartbeat every ~4 s; controller answers `F0 47 7F 40 53 00 05 13 75 21 69 01 F7` on cable 1 |

### Messages controller -> MPC (known from KikGen's headers, not re-sniffed here)
Buttons = note on/off; Q-link knobs = relative CC `0x10..0x17` (FORCE_KN_QLINK_1..8) plus touch notes `0x53..0x5A`; pads = notes with velocity/aftertouch.

### Consequences
- The **per-knob displays are plain sysex pixel writes** on the same USB-MIDI device as everything else. Nothing proprietary beyond the packing above, so our own daemon (MPC stopped) can draw any bitmap on all 8 OLEDs.
- The pad grid and button LEDs are equally simple (RGB sysex + CC). So the daemon can take over **all** Force output hardware once the local MPC is stopped. Remaining risk: the handshake the MPC does on start (identity request, `50/51`, `62`, `5A` configuration messages from the KikGen wiki) must be replayed. To capture: sniff during an MPC start (`systemctl restart` while usbmon runs).
- The daemon would open the controller's ALSA ports (`hw:1,0,0/1/2`, "Akai Pro Force Public/Private/MIDI Port") via rawmidi after MPC releases them.

### Correction to section 9 (USB transport)
`az01-usbmux-switch` and `/sys/devices/platform/usb-mux/state` (states `internal`/`external`) exist on the Force. The state is `internal`, so the dwc2 gadget port was routed to the Force's own hub, which explains why my test gadget enumerated on the Force itself. Setting `external` should route it to the rear USB-B. Test at the device: `echo external > /sys/devices/platform/usb-mux/state`, then bind the gadget. Also the stock `az01-setup-otg-console.sh` uses the same UDC (`ff580000.usb`) for a serial console, so the gadget path is a supported use.
The earlier "wired into the hub" conclusion should be read with that in mind.

### Not done
Offline tracing of ADA2 code in the 3.9.1 / 3.10 binaries was NOT done beyond KikGen's sources (their wiki and `tkgl_*` headers). The remaining unknowns are the start-up handshake (above), the meaning of `0A` and `disp 16`, and the CC button map.

### 10.1 MPC start-up handshake (sniffed 2026-10-15, `systemctl restart acvs`, usbmon binary)
Capture: `ref/force_usbmon_mpc_startup.bin`, decoder `tools/force_handshake_dec.py`. About 12.9 s after the restart, MPC opens the ports and sends (OUT = MPC to controller, all `F0 47 7F 40 ...` unless noted):

1. `F0 7E 00 06 01 F7` (Identity Request). The controller replies on cable 0 AND cable 1: `F0 7E 00 06 02 47 40 00 19 00 00 04 03 7F 00 00 00 00 41 <serial ASCII> 00 F7`, i.e. mfr 0x47, ADA2 (0x40), fw 0.4.3, serial string.
2. `F0 47 00 40 52 00 04 <4 bytes> F7` challenge and `F0 47 7F 40 53 00 05 <same 4> 02 F7` reply (earlier heartbeat used `13 75 21 69`; here the 4 bytes were `31 39 16 40`, so they vary per request). Repeated every ~4 s afterwards.
3. `62 00 01 65`: select the port events are sent to (KikGen: "set midi port"). `64 00 03 <n> <a> <b>` for n=0..3: config, echoed back by the controller. `63 00 03 <n> 00 00` for n=0,1. `41 00 00` query, which returns 19 zero-ish bytes.
4. `42 00 0c <3 x (00 <btn> <val> ...)>` x88: per-pad/button configuration sent in the first moments, looks like one record per control with three entries `(btn,0,val) (btn,1,val) (btn,2,0x7F)`: probably LED colour-state palette per control. Same message type with `00 18` length for the pads (6 entries each).
5. `5A 00 20 <32 bytes>` x2: pad configuration (KikGen: "pad configuration of some sort"), identical both times.
6. Then LED state: `0A 00 07 <disp> ...` x8 (OLED setup, see above), `0B` frame writes, `65` RGB pad bursts, CC button LEDs `B0 <btn> <state>`.
A DFU/escape (`72`) was never used. Before ~12.9 s the device was un-claimed (no MIDI traffic on the controller); the first 12 s are MPC booting.

### 10.2 Implication
The whole bring-up is ~10 small sysex messages plus the per-control `42`/`5A` configuration tables. Since the controller reacts only to MPC's messages, a replacement daemon that replays this sequence (capturing the `42`/`5A` payloads verbatim from the capture file) should bring the surface up without MPC. Next: write the daemon skeleton and test on the Force with MPC stopped (`systemctl stop acvs`, and `systemctl start acvs` to return).
Caution: restarting `acvs` closed the open project, so MPC came back at the Select Project screen. Save the work before any restart.

### 10.3 Standalone replay test (2026-10-15, user not at the device, so visuals UNVERIFIED)
`force-link/`: `gen.py` builds `handshake.syx` (the 100 start-up sysex captured in 10.1, incl. the identity request and `42`/`5A` tables) and `pattern.syx` (8x OLED setup `0A`, 8 OLED frames = border + bar of growing width via `0B`, 64 pad RGB via `65`); `run.sh` is the device-side runner.
It does `systemctl stop acvs`, then `amidi -s` over `hw:1,0,0` (Public), holds 40 s with a `52` challenge every 4 s, and always runs `systemctl start acvs` from an EXIT trap.
- Verified (from the rawmidi receive logs): with MPC stopped the controller answered exactly like for MPC: identity reply, echoed `64` config, `41` reply, `53` heartbeat replies (first one with `02`, later `01`). So the handshake replays cleanly and the controller accepts commands from us.
- NOT verified: that the pads lit in the pattern colours and the 8 OLEDs showed the border and bar frames. Ask the user to look at the device, or check by eye next time.
- `amidi` has no inter-message delay option, so the burst went out back to back. If anything is missing visually, add pacing.
- MPC came back normally (`acvs` active, new pid).
Next: pad/knob/button input handling in the daemon, a text renderer for the OLEDs, then the Live III feed.

### 10.4 forcelink daemon: input handling (2026-10-15)
`force-link/flparse.{c,h}` (parser + button-name table, tested natively by `parse_test.c`, 10/10), `forcelink.c` (ALSA rawmidi daemon), `build.sh` (armhf Docker, stretch archive sources as in force-shadow's README; add `libasound2-dev`). Run: `forcelink [-r] [-p pattern.syx] handshake.syx` with `acvs` stopped.
- Replays the handshake, answers the 4 s challenge itself, reads BOTH ports (`hw:1,0,0` = port 0 "Public", `hw:1,0,1` = port 1 "Private") and prints parsed events, one per line: `PAD n= row= col= down|up vel=`, `BTN <NAME> down|up`, `TOUCH knob=k`, `KNOB k= delta=`, `SYSEX/CC/NOTE` fallbacks. `-r` also logs raw bytes to stderr. stdin commands: `pad n r g b`, `btn cc val`, `syx <hex...>`, `quit`.
- Smoke test on the device (MPC stopped, then restored): the daemon starts, handshake accepted, challenge replies parsed (`SYSEX port=1 len=13` x4). Nobody pressed anything, so the input event decoding is **unverified on hardware**.
- UNVERIFIED assumptions in the parser, to confirm by pressing things with `-r`: pads arrive as notes 0-63 on port 0, with note = row_from_bottom*8 + col; buttons are notes on port 1 (Private) using the KikGen numbers; Q-link knobs are relative CC 0x10-0x17 (1-63 = +, 65-127 = -(128-v)); touch = notes 0x53-0x5A. Any message not matching the tables is printed raw, so mismatches show up.
- The daemon cannot yet render text on the OLEDs (frames are only the test pattern).

## 11. How much works with Live III on 3.9.1 (2026-10-15)
Everything on the **Force** side is independent of the Live III firmware: handshake, pads, buttons, knobs, OLEDs.
It depends on the Live III's capabilities (section 5 / 8):

| Feature | 3.9.1 | 3.10 |
|---|---|---|
| Force pads/buttons/knobs controlling the Live III (Force as a USB-MIDI controller) | YES via Lua mapping: `AddNoteToMpcPad/ForcePad`, `AddNoteToControl`, `AddInfiniteCCToQLink` (no checksum, unsigned scripts should load, untested) | YES |
| Force 8x8 clip launch | NO (no `clipMatrixAperture`); only pad note mapping | YES |
| Track mute/solo/arm buttons | NO (button presses can be mapped, but no state feedback or properties) | YES |
| Pad/button LED feedback of clip/track state | NO from Lua (no clip state); only what the script itself decides | YES |
| Per-knob OLED text (Q-link names, values) | NO names (no `TargetName`); script-chosen labels/values only; no `HandleMIDISysex` | YES |
| Mirror of the Live III screen on the Force (+ touch back) | YES if the autorun daemon works (framebuffer grab and uinput are independent of Lua) | YES |
| Transport between the two (Force as USB gadget on a Live III host port, or LAN) | same | same |

Summary: on 3.9.1 the Force is a good **input surface plus a screen mirror**. It is not a state-aware surface (clip colours, names) unless that state is obtained outside Lua, e.g. a Live III autorun daemon that sniffs the Live III's own controller USB traffic (same Akai sysex family for pad/button LEDs) or scrapes the screen. 3.10 is required for the full Force-style grid, mute/solo/arm and OLED names.

### 10.5 OLED renderer (2026-10-15)
`force-link/floled.{c,h}` (128x32 1-bpp framebuffer, text with two baked Terminus console fonts 8x16 bold / 6x12 from `gen_font.py` -> `flfont.h`, rect/bar, `fl_fb_sysex()` = the `0B` full-frame message), `oled_test.c` (offline: renders 8 sample Q-link frames, checks the sysex round-trips by decoding it independently: passes; the montage looked right: centred 16-char name, value text, bar).
Daemon command: `qlink <1-8> <name>|<value>|<bar 0-127|-1>`, e.g. `qlink 1 Cutoff|1.2kHz|90`. Built armhf and staged at `/tmp/fl/forcelink` on the Force. Not run on the device (user away); the packing matches the captured frames, so the risk is low but the panel appearance is unverified.

## 12. Getting clip/track/Q-link STATE out of a 3.9.1 Live III without Lua (2026-10-15)
Sources: `g2_391/rootfs.img` (Live III 3.9.1, read with debugfs), `g2_391/MPC.strings`, the Force 3.9.1 rootfs, our sniffed Force traffic, KikGen's Iamforce page.

### Findings
1. **The Live III 3.9.1 binary already contains the whole Force control surface**: `ADA2PadStepSeqResponder`, `ADA2QLinks`, `ADA2TrackAssignResponder/Plumbing`, `ADA2PadsResponder`, `ADA2PadMap`, `ADA2EditButtonsPlumbing`, `ADA2PadSixteenLevelResponder` ... (321 `ADA2` strings). Lua lacks clip state, but the C++ surface code has all of it. So the state is available inside MPC, just not to Lua.
2. **The Force is the reference implementation.** Its MPC 3.9.1 runs the same ADA2 code and talks to its controller with exactly the protocol I sniffed (pad RGB `65`, button CC LEDs, Q-link OLED `0B`). So whatever a Live III running ADA2 code would emit for clip matrix / track / Q-links is already observable on the Force. The Force gives the full mapping (clip colours -> pad index, etc.) for free: capture a loaded project's views with usbmon.
3. **Preferred route = IamForce on Gen2.** KikGen's mechanism (Iamforce wiki): MPC checks the hardware type two ways: `/sys/firmware/devicetree/base/inmusic,product-code` and a universal identity request to the controller. IamForce hooks `open64`/`read` (return ADA2's code) and `snd_rawmidi_open/read/write` (replace the Public/Private ports with virtual ones and rewrite the sysex id between Live and Force) via LD_PRELOAD. MPC then runs the **Force control surface** on a Live and the Live III's MPC becomes "Force-like". With our Force controller attached to the Live III, the bridge is trivial because the controller already speaks Force: the daemon forwards bytes (MPC <-> Force controller), no remapping of pads/LEDs/OLEDs.
   - Earlier I marked this "blocked on Gen2" (section 2) because it assumed no root. Section 7 changes that: the autorun mechanism executes scripts as root. The MPC service on the Live III is `acvs.service` -> `/usr/bin/az01-launch-MPC` (a plain shell script on the read-only signed rootfs, `exec .../MPC "$@"`). A root autorun script could add a systemd drop-in under `/run/systemd/system/acvs.service.d/` (tmpfs, not covered by the signed rootfs) with `Environment=LD_PRELOAD=...`, then `daemon-reload` + restart. **UNVERIFIED**: (a) autorun triggers on a Live III; (b) a /run drop-in is honoured and not blocked by the signed-fs/hardening; (c) whether the MPC binary (aarch64, ASLR off via `setarch -R`) loads a preload; (d) whether the Live III's hardware boots under an ADA2 product identity (hardware audio paths differ from a Force), which IamForce solved for older MPC Live firmware.
4. **Without preload, other sources of state are weak.** The Live III 3.9.1 kernel has no `usbmon` (not in `modules.dep`/builtin), so you cannot sniff the Live III's own controller traffic passively. It has `snd-seq`, `snd-seq-midi`, `snd-usb-audio`, `libcomposite`/configfs, dwc2/dwc3. `az0x-usb-gadget` exists (the Live III's own gadget). `az01-network-midi.service` (network MIDI, same `DeviceControlServer` as the Force) only exposes MIDI, not state. Screen scraping (framebuffer grab + OCR/pixel colour sampling of the clip grid) is possible from a root daemon but fragile.
5. **Other leads seen**: `az01-script-runner` (aarch64 ELF: `socket`/`bind`/`recvfrom`/`system`) is a local command runner, presumably MPC's privileged helper (not explored: not needed). `acvs.service` is identical to the Force's, so the MockbaMod-style `LD_PRELOAD` pattern from the Force skill is the model to copy.

### Plan, in order of value
1. (Force, can do now) Capture the Force's MPC <-> controller protocol with a project loaded: clip matrix pad colours/states, mute/solo/arm LEDs, the Q-link OLEDs in each mode; build a reference table.
2. (Force, can do now) Prove the "man in the middle": run MPC on the Force with an LD_PRELOAD shim that forwards the Public/Private rawmidi traffic through our daemon (like IamForce's virtual ports). This is exactly the Gen2 bridge, minus the identity spoof; the Force already identifies as ADA2.
3. (Live III, needs hardware) autorun smoke test, then the /run drop-in + preload test, then try ADA2 identity.
4. Fallback if 3 fails on 3.9.1: Force = input surface + screen mirror only (section 11).

### 12.1 Force reference capture with a project loaded (2026-10-15)
Setup: loaded the BassHouse template project on the Force (7 tracks, populated clip matrix), pressed MATRIX, MIXER, KNOBS, NOTE, MUTE, ARM and MATRIX again, with usbmon running. Capture `ref/force_usbmon_matrix_project.bin`, grid dumper `tools/force_pad_grid_dump.py`, last OLED frames `ref/force_oled_mixer_view.png`.

**Pad grid = clip matrix (verified against the screen).** Pad sysex `65 00 04 <idx> R G B`, 7-bit colours. Per track colour (full on = clip present, `~06 01 05` dim = empty slot of that track): Drum Loop `7f1964`, Top Loop `197c7f`, BassHouse `7f3419`, Pads `60197f`, Vocal FX `19277f`, Bass Line `207f19`, SFX `7f1949`, matching the on-screen track colours exactly. idx = row*8 + col, col = track (left to right), **row 0 = the track "launch/stop" header row (grey `191919`)**, rows 1..7 = scenes 1..7 in screen order (same row order as the screen). The bottom-to-top physical orientation of idx rows on the hardware is NOT verified (the header row at idx 0-7 suggests the physical bottom row, but the screen shows it at the top). The empty column 8 stays `000000`.
So a state mirror needs only: track colours + per-slot (empty / has clip / playing / queued) and the header row.

**Q-link OLEDs.** After the matrix is up, `0A` setup x8 then `0B` frames. In the track-level view each of the 8 displays shows the **track name** (upper-case, centred, small font) with a **level bar** (outlined box, solid fill) drawn on pages 2-3. Bar updates are PARTIAL writes (pages 2-3, x 71-88 / 42-88), not full frames. **`disp=16` is a 9th display** (full 128x32) showing a header, white bar "TRACK" + the large selected track name ("Drum Loop"). This is likely the main/selected-track display between the encoders. Our renderer (`floled.c`) can already produce all of these; the partial updates can be a later optimisation.

**Buttons.** Button LEDs are CC on cable 1: values 0 off, 1 dim/on, 2, 3 bright, 4 seen on `0x71`/`0x38`. Mode buttons (MIXER `0x0B`, ARM `0x5D`? `0x5B`, `0x04`...) flip between `01` and `03`. The pad-row buttons `0x38-0x3F` (LAUNCH_1..8) get `02`.
New message: `F0 47 7F 40 6A 00 03 <n> <a> <b> F7` (n=0,1,2; once at project load, `02 01 00` for n=2). Meaning not decoded.

### 12.2 Step 2 (MITM shim on the Force): status
Not built. The Force's MPC already runs with `LD_PRELOAD=/data/hwremap/hwremap.so:/data/mpc-addins/remote/mpc_remote_addin.so:...skipback...commander`, and `mpc-addin-remote/src/surface.c` already interposes `snd_rawmidi_open/read` (chained via libc `dlsym`/`dlvsym` to coexist with other shims). That proves rawmidi interposition on the MPC 3.9.1 process works here, which is the mechanism IamForce uses. The remaining piece is a tap on `snd_rawmidi_write`/`read` for the Public/Private handles that forwards to our daemon (and can rewrite). I held off building and restarting MPC with it while the user is away, since a preload fault can crash-loop MPC. Proposed design: extend/replace `surface.c`'s hook with a small socket (`/tmp/forcelink.sock`) carrying (port, bytes) both ways.

### 12.3 Offline daemon update (2026-10-15, no device needed)
New in `force-link/` (all offline-tested, native tests pass):
- `flcmd.{c,h}`: one command interpreter for the daemon and the preview: `pad`, `clip <track> <row> <empty|clip> r g b`, `hdrrow`, `btn`, `qlink`, `track <n> <name>|<bar>`, `bar <n> <name> <bar>` (partial update, pages 2-3 only), `hdr <label>|<big>` (display 16), `syx`, `quit`. `forcelink.c` now uses it for stdin.
- **Empty-slot colour rule derived and verified:** MPC draws an empty slot of a track as `floor(c*5/100)` per channel of the track colour; reproduces all 7 captured pairs exactly (`fl_dim`, tested).
- `floled`: `fl_fb_track()` (small centred upper-case name + outlined level bar, as MPC's mixer view), `fl_fb_header()` (display 16: white label bar + large name), `fl_fb_sysex_region()` (partial writes; length matches the captured 47-byte form for a 2x18 region).
- `preview.c`: reads commands and decodes the exact bytes the controller would receive (pad `65`, OLED `0B` incl. partial regions), writes a PPM of the surface: pad grid (idx row 0 at the bottom) + 8 Q-link displays + display 16. `examples/matrix_demo.txt` + `matrix_demo_preview.png` reproduce the captured BassHouse view.
- Tests: `cmd_test.c` (10 checks), `oled_test.c` (frame round-trip), `parse_test.c` (input parser).
Still needs the device: pad/OLED appearance, input decoding, `6A`/`0A` meaning, clip play/queued colours (not captured yet: playing a clip makes sound, so capture when the user is at the device).

### 12.4 First on-device visual test (2026-10-15, user observed)
- Rainbow pad pattern: all 64 pads lit correctly. Q-link OLED test frames drawn on all 8 displays.
- **Burst-send drops frames:** `amidi -s pattern.syx` (5.7 KB in one burst) left display 4 blank; re-sending that frame alone worked. `forcelink` (drain + 3 ms between sysex) drew all 8 first time, so always pace sysex writes (>=3 ms, drain per message).
- **No ninth physical display.** The Force has 8 Q-link OLEDs plus the main screen. Disp 16 ("TRACK" header) is NOT a physical OLED; its purpose is unknown (earlier "9th display" wording is wrong).
- Controller blanks displays without the ~4 s heartbeat (seen when the heartbeat was omitted).
- Still unverified: input decoding, usb-mux external, playing/queued clip colours.

### 12.5 Input protocol VERIFIED on hardware (2026-10-15, raw `-r` capture)
- **Pads:** channel 9 (0x99/0x89), note = 54 + row*8 + col, row 0 = TOP, so top-left = 54 and bottom-right = 117; polyphonic aftertouch 0xA9. (Earlier "note 0..63" assumption was wrong.)
- **Buttons:** plain notes on channel 0 (seen on port hw:1,0,0), names via flparse.c table (NOTE=4, MIXER=11, LAUNCH=116 confirmed by press order; others from KikGen, not individually confirmed). Note 117 on ch9 is a pad, not STEP_SEQ.
- **Q-link touch:** ch0 note 0x53+k. **Q-link knobs:** CC 0x10+k carry a running count since touch-down (1,2,3..., wraps mod 128); step = (v - prev) mod 128 as signed 7-bit. Reset on touch-down. One direction observed fully; reverse direction seen as falling count.
- flparse.c updated (10/10 pass). Not yet verified: individual button names, main encoder, pad orientation of OUTPUT idx rows (input now top-down; check output idx 0 = top), second knob direction in the new decoder.

### 12.6 Buttons / encoder verified (2026-10-15)
User pressed the full button set in order; every table name matched the physical button (log order == press order): ENCODER_PUSH, MENU, PLAY, STOP, REC, UNDO, LOAD, SAVE, MATRIX, CLIP, MIXER, NAVIGATE, SHIFT, LEFT, UP, RIGHT, DOWN, KNOBS, LAUNCH, NOTE, STEP_SEQ, SELECT, EDIT, COPY, DELETE, ARP, TAP_TEMPO, MUTE, SOLO, REC_ARM, CLIP_STOP, track-select 1-8 (notes 96-103, formerly COLUMN_n), track-arm 1-8 (notes 41-48, formerly MUTE_PAD_n), LAUNCH_1-8 (56-63), MASTER, STOP_ALL. All send note on/off, ch0, vel 127/0.
- PLAY/STOP/REC additionally send CC 118/117/119 (127 down, 0 up).
- Main encoder = CC 100 ch0 relative (1 = cw, 127 = ccw); push = ENCODER_PUSH note.
- Q-link knobs: steps +-1 per click, bigger when fast (+2,+3,+12 seen); touch-down resets the counter.
- Pad 2nd-row/3rd-col (expect note 64) not yet exercised.
- Pads verified (v4 run): note 64 = row1/col2, 61 = row0/col7, 110 = row7/col0, 54 = row0/col0. Note-on velocity was always 127 (even light presses); pressure is only in aftertouch (A9), e.g. 127 -> 40 -> 0. Input side fully verified.

## 13. Live III 3.9.1 on hardware: preload route, steps 1-2 (2026-10-23, read-only over SSH)
- On-demand root SSH works (autorun stick). MPC 3.9.1 aarch64, kernel 6.18.26-imb PREEMPT_RT, BusyBox.
- **Drop-in + LD_PRELOAD PROVEN:** `/run/systemd/system/acvs.service.d/90-mpc-addins.conf` is merged by systemd (`systemctl cat acvs`) and the running MPC has commander/remote/skipback preloaded (`/proc/<pid>/environ` and `maps`). Launcher is `az01-launch-MPC` -> `setarch -R MPC` (no systemd-inhibit). /run is tmpfs, so it must be redone each boot.
- `inmusic,product-code` = `ACVG\0`; also `inmusic,az04-pcb-rev` = `G`, `-suffix` = `A`.
- The Live III's own controller is ALSA card 0 "MPC LIVE III" with rawmidi `hw:0,0,0..3` = **Public, Private, DIN-A, DIN-B**, the same port names as the Force controller. MPC holds midiC0D0 (in 1, out 2 fds) plus `/dev/snd/seq`.
- Plan (IamForce model): shim hooks `open64`/`read` on the product-code (-> `ADA2`), `snd_rawmidi_open` for Public/Private, and the identity sysex both ways. Unknown: how the Live III's internal MCU reacts to Force-family sysex, and hardware-specific audio/screen config keyed on the product code. UNTESTED; the first test restarts MPC (closes project).
- **Step 3 result (2026-10-23, Live III):** shim `spoof/forcespoof.so` (open/open64/openat/openat64 on `inmusic,product-code` -> memfd "ADA2") loaded via drop-in `91-forcespoof.conf`; MPC read the file twice and booted without a crash (`acvs` active), but the screen showed "error connecting to MPC Live 3, restart unit" (user-observed). Reading: product code says ADA2 while the internal controller still identifies as a Live III, so MPC rejects the pairing. Reverted with `off.sh`; stock addin list restored, `acvs` active. Next: also rewrite the identity reply (and any hardware-specific traffic) on `snd_rawmidi_read/write` for Public/Private, and bridge to the Force.
- **USB link built, not yet run (2026-10-23):** Force side `force-link/gadget.sh up|down` (usb-mux external, 2-port MIDI gadget "Force Link" on `ff580000.usb`) + `force-link/flbridge` (relays controller Public/Private `hw:1,0,0/1` <-> gadget `hw:G,0,0/1`, sysex paced); staged at `/tmp/fl` on the Force. Live III side `spoof/forcespoof.so` v2 (staged, inactive) also redirects MPC's Public/Private `snd_rawmidi_open` to the card whose name has "ForceLink" when present. Needs: Force rear USB-B cable to a Live III USB-A host port, Force MPC stopped (closes its project).
- **USB gadget link on the Force: BLOCKED by the usb-mux (2026-10-23, device).** `echo external > /sys/devices/platform/usb-mux/state` (with the 2-port MIDI gadget bound to `ff580000.usb`) made the Force's whole internal hub disappear (`usb 2-1: USB disconnect`, `2-1.3`, `2-1.5`; the controller `09e8:0040` and its "Force" ALSA card vanished; `usb5537 ... probed in hub mode`). The gadget card (`fmidi`) existed but the UDC stayed `not attached`, so the Live III saw nothing new (its card list unchanged). So the mux swaps the one dwc2 port between the internal hub and the rear USB-B: the Force cannot reach its own controller and a host over the gadget at the same time. Restored: `internal`, `acvs` active, controller card back. Also: with the controller card present the ALSA order was `0 Force` (controller), `1 ADA2` (codec), so the controller ports are `hw:0,0,x` then, not `hw:1`; look the card up by name. Transport alternatives: network (Wi-Fi/Ethernet) MIDI/TCP between the two daemons, or the Force's rear host port acting as a USB host to a Live III gadget (Live III already has an `f_midi` gadget card, "MPCLiveIII").

## 14. Force driven by a Live III (3.9.1) over the network: WORKS, grid does not (2026-10-23, device, user-observed)
Setup: Force MPC stopped, `force-link/flnet` (Force, armhf) serves the controller's Public/Private rawmidi ports on TCP 6760/6761 (raw bytes, sysex paced towards the controller, controller card found by name "Force"); on the Live III `spoof/forcespoof.so` v3 (drop-in `91-forcespoof.conf` first in LD_PRELOAD, `net.conf` holds the Force's IP) spoofs `inmusic,product-code` to ADA2 (memfd) and wraps MPC's Public/Private rawmidi handles (info/params forwarded to the real port, read/write/poll/status via socketpair + relay thread to the Force). `on.sh`/`off.sh` apply/undo. RTT Live III -> Force 29 ms (Wi-Fi), heartbeat (52/53) stable.
- **Works:** the Live III MPC accepts the Force controller as ADA2 (no "error connecting" screen once the identity reply comes from the real Force), runs the full start-up (identity, 62/64/63/41, 42 tables, 5A, 0A, 0B OLED frames), Force OLEDs show content, buttons/views work (MATRIX, CLIP, MIXER, KNOBS change the Live III screen), row-launch buttons work, pad presses reach MPC (99 note/A9 aftertouch) and MPC lights the pressed pad (65 red/black on that idx).
- **Does not:** NOT STEP_SEQ/NOTE changing view; no clip colours on the 8x8 grid and grid pads don't launch clips. Log analysis: over the whole session the Live III sent `65` only for pressed pads (idx 0..0x3a, red 7f0000 then black) plus idx 0x40-0x4c in a few colours; never a 64-pad clip-colour burst like the real Force (§12.1). Consistent with §5/§8: 3.9.1 has no clip-matrix state to drive an 8x8 grid (that arrived in 3.10 via clipMatrixAperture). The Live III's own pads/buttons stay dark (MPC no longer owns its controller).
- Undo: Live III `sh /data/mpc-addins/forcespoof/off.sh`; Force `touch /tmp/fl/stop` (script `/tmp/fl/run_net.sh` restarts acvs; also stops after 30 min).
- **Devicetree reads by MPC 3.9.1 on the Live III at start-up (2026-10-23, shim log):** `inmusic,product-code` x2, `inmusic,az04-pcb-rev` x2, `inmusic,az04-pcb-suffix` x2, `serial-number` x5, `chosen/u-boot,version` x6, `dsi@fde20000/panel@0/compatible` x1. It never opens `/compatible`, so spoofing it (dt.conf `a`) changes nothing. No az01/az05/az07 board file is opened: the board family is presumably chosen by an existence check (stat/access, not hooked) before the open. Spoofing the board (mode `b`) would need stat/access/faccessat hooks as well, and risks MPC picking Force (RK3288) audio/display settings on RK3588 hardware.
- Force side now runs `flnet` by hand (the 30-min `run_net.sh` timer was killed so it would not start acvs under flnet). Restore by hand: `kill $(pidof flnet); systemctl start acvs`.
- **1b (board spoof, dt.conf `b`, 2026-10-24 device):** with stat/access/faccessat/statx hooks MPC reads `az01-pcb-rev`/`-suffix` (spoofed D) instead of az04 and also polls `chosen/*` thousands of times. Side effects as predicted: "Failed to find Linux audio device", "UI has started, but no audio device was found", no `/sys/class/backlight/mipi-backlight`. UI up, Force link up. Grid / NOTE / STEP SEQ NOT yet checked (user had to stop). Restored: dt.conf removed, off.sh (stock LD_PRELOAD, acvs active, no audio errors), Force flnet stopped + acvs started, mux internal.

## 15. Offline, 2026-10-24: ADA2S = Force (Gen 2), and option 3 kit
- **Product table in MPC 3.9.1** (`0x75cf3b0`, 0x70-byte entries: code string, uint16 controller id with bit 8 = valid; looked up by `0x23e2380`; the identity reply's family byte (offset 6) is matched against it in `0x23c06d0` via `0x23e2180`): ACV5/ACV5S 0x3a, ACV8 (Live) 0x3b, ACVA (One) 0x46, ACVB (Live II) 0x47, ACVC (XL) 0x5a, ACVG (Live III) 0x58, ACVM (Key 61) 0x4b, ACVR (Key 37) 0x57, **ADA2 (Force) 0x40, ADA2S 0x04**, ACVK 0x41, ACVA3 0x00, ACVR2 0x01, ACVM2 0x02.
- **ADA2S = "Akai Professional Force (Gen 2)"** (3.10 Gen2 image devicetree: `compatible = inmusic,ada2s | inmusic,az04b | inmusic,az04 | rockchip,rk3588s`, same DSI panel as the Live III). It is on the Live III's az04 platform, but its audio is an on-board I2S codec (`/codec: inmusic,az04-codec`, 2 in / 2 out, 44.1k, `/sound: simple-audio-card`) instead of the Live III's USB audio, so MPC may again fail to find audio in ADA2S mode (to test).
- **Shim mode `s`** (dt.conf `s`): product code `ADA2S`, board files untouched, and the relay rewrites the controller id 0x04 <-> 0x40 in Akai sysex headers (`F0 47 7F|00 <id>`) and in the identity reply family byte. `spoof/idmap_test.c` passes (header split anywhere, challenge, identity, payload untouched). Not yet run.
- **DFU guard in flnet:** 3.10 ships an ADA2S controller updater whose DFU-enter is `F0 47 00 04 72 00 00 F7`, which the id rewrite would turn into the Gen 1 Force's own DFU command. flnet now drops every Akai sysex with command `72` before it reaches the controller (`force-link/dfu_guard_test.c` passes). Deploy this flnet before any ADA2S or 3.10 test.
- **Option 3 kit:** `mpc310/` (README, make_kit.sh, on.sh, off.sh); offline findings in mpc310/README.md. 3.10 binary resolves fully against 3.9.1 libraries; Live III controller firmware identical in both.

## 16. WORKING: Force as a full Force surface for a Live III (2026-10-24, device, user-verified)
- **Mode `s` on MPC 3.9.1** (product ADA2S, id 0x04<->0x40): audio OK (the Live III's own 50-in/54-out USB audio), OLEDs OK, but like ADA2 no clip grid, NOTE/STEP SEQ do nothing, grid pads do not launch. So 3.9.1 itself lacks the grid for any Force identity.
- **MPC 3.10.0.49 application on the 3.9.1 system** (`mpc310/on.sh`: `BindReadOnlyPaths` of the 3.10 binary + /usr/share/Akai, kit on /data/mpc310) **plus mode `s`**: stable (NRestarts 0), audio OK, Force link up, no DFU attempts (flnet guard counter 0). User verified: normal Live III UI; **Force pads show the clips and launch them; NOTE and STEP SEQ work.**
- Still not working: the Live III's own pads/buttons (MPC drives the Force controller instead of its own).
- Everything is RAM/run-only: a reboot returns the stock 3.9.1 app and identity. To re-enable after a reboot: stick (SSH), Force `systemctl stop acvs; nohup /tmp/fl/flnet -r ...` (re-copy flnet), Live III `echo s > dt.conf; forcespoof/on.sh; mpc310/on.sh`.

## 17. Live III native controller + bridge (2026-10-24, device)
- **Native protocol (MPC 3.10 stock capture, `ref/live3_native_stock_capture.log`):** same Akai family, controller id **0x58**. Identity reply `F0 7E 00 06 02 47 58 00 19 01 05 00 07 7F ...`. MPC start-up: `52` challenge, `6C` and `6B` config tables, `62 00 01 65`, `41`, `5B`, then `65` RGB writes (LED idx 0x00-0x4F = 80: 16 pads x 4 quadrants + 16 step buttons, order not mapped) and button LED CCs on Private (values 0..7).
- **Inputs (all on Private):** pads ch10 notes, pads 1..16 (bottom-left first) = `25 24 2A 52 28 26 2E 2C 30 2F 2D 2B 31 37 33 35`, velocity + poly aftertouch. Buttons ch1 notes: SET 0A, steps 1-16 5C-6B, PREV 6D, NEXT 6C, NOTE REPEAT 0B, FULL LEVEL 27, 16 LEVEL 28, ERASE 09, A-D 23-26, COPY 7A, MUTES 72, TC 2D, UNDO 43, LOAD 29, SAVE 32, SAMPLE EDIT 2B, TRACK MUTE 2C, Q-LINK 00, MENU 7B, MAIN 34, SHIFT 31, SOUNDS 79, EDIT 0C, ARRANGE 70, MIXER 21, TAP TEMPO 35, LOOP ON 4A, < 44, > 45, LOCATE 46, << 47, >> 48, + 36, MIC ON 22, (under LOOP ON) 20, REC 49, OVERDUB 50, STOP 51, PLAY 52, PLAY START 53, - 37, TOUCH STRIP 04. Q-links 1-4: touch notes 54-57, turns CC 10-13 plain relative (01 / 7F). Main encoder CC 64 (01/7F, same as the Force), push 6F. Touch strip: note 41 touch, CC 21/22 position.
- **Bridge (shim, mode s + live3.conf):** replays MPC's start-up (`spoof/live3_init.syx`, 725 bytes) + heartbeat to the Live III controller, translates its input into Force events injected into MPC's Private stream, mirrors Force pad LEDs of the bottom-left 4x4 and mapped button LEDs. `spoof/bridge_test.c` 6/6. **User-verified:** Q-links and encoder work, the 16 pads act as the Force's bottom-left 4x4 and light up (quadrant mapping wrong), step buttons work.
- Packaged as `link/` (`forcelink on|off|status|install`, device scripts in /data on both). See link/README.md.

## 18. Version B first run (2026-10-24, device, user-verified)
- The shim's ALSA sequencer port "Force Link" appears in MPC 3.10 and MPC connects to it both ways (`/proc/asound/seq/clients`).
- User controller scripts: MPC scans `/nvme/MPC Documents/Devices/<folder>/*.ini` (and `/usr/share/Akai/SME0/Devices`). **The .ini must start with an `[info]` line**, otherwise it is read but ignored (the .lua is never opened). The checksum covers the .lua only.
- `print()` from a device script goes to MPC's stdout (journalctl -u acvs). `ShowTUIFeedback` shows a message on screen.
- **3.10.0.49 API layout:** `<device>.clipMatrixAperture` holds the per-device window, and `clipProperties[col][row]`, `sceneProperties`, `trackProperties` live on the aperture (not on the device). Aperture members include GetOriginX/Y, ToGlobalColumn/Row, ToLocalColumn/Row, BankUp/Down/Left/Right, Move*, CanMove* (properties), SetFollowsTUI, Show/Hide (draws a white box with the label on the MPC matrix screen). Clip `State.value` is a number (0 = Stopped). `mpc.clipMatrix` (global) also has HasClip/GetClipColour/ClipIsPlaying/ClipIsRecording/TriggerClip/StopTrackClips/... .
- User-verified with ForceLink.lua v0: Force pads show the clips, tapping a pad plays the clip, OLEDs show Q-link names; the Live III's own controls unaffected.
- flsurf bug found and fixed: setting the output handles blocking also made the inputs blocking (shared per open); inputs are now set non-blocking explicitly.
- My mistake on the way: a shim build with a re-entrant access() hook (logging inside is_code) crash-looped MPC (5 restarts, then failed) for a minute; fixed with a re-entry guard. Never deploy a build whose QEMU preload check failed.
- **ForceLink v1 (2026-10-24, offline 20/20, loaded on device):** MATRIX / NOTE / STEP SEQ modes on the Force. 3.10.0.49 API confirmed on device: `mpc.controlSurface.stepSequencer` {Tap, Press, Release, IsPressed, LightRGBColour, LightBrightness, GetCurrentMode, Help}; `<dev>.mappings.pads` {AddNoteToMpcPad, AddNoteToMpcPadQuadrant, AddNoteToForcePad, AddNoteToVirtualPad, Remove*, Is*Mapped, Help}; `<dev>.mappings.script` {Add/RemoveNoteToScript, Add/RemoveCCToScript, IsNote/CCMappedToScript, SetHandleSysex, Help}. NOTE mode maps each Force pad to an MPC pad quadrant (quadrant order QUAD = {0,1,2,3} = TL,TR,BL,BR: a guess, to verify).
- **STEP SEQ / sequence reading (2026-10-24, device + offline):** 3.10.0.49 scripts cannot read sequence events: `events` (currentSequence or clipMatrix.selectedClip) has GetSize and create/move/delete/set functions only; no indexing, iteration or metatable. `sequencer.GetTCPeriod()` = 240 (1/16 at 960 PPQ, bar = 3840 ticks); `GetEndOrLoop()` in ticks; `PlayheadPosition()`, `JumpToPulse`, `IsPlaying`. Internal route found but parked: events.GetSize binding at 0x2f939a0 (3.10.0.49) reads wrapper+0x98 -> virtual +0x10 -> event list, count at list+0x88; a shim hook there could capture the list for decoding (multi-session RE, build-specific).
- ForceLink v2 STEP page: 32 steps = two bars of MPC's 16-step sequencer (live bar + last-seen bar, pending taps while playing, JumpToPulse when stopped), MPC pads bottom-left, 16 velocity levels bottom-right, LEFT/RIGHT page bar pairs. NOTE mode = plain notes 36-99 via flsurf notemap. KNOBS = Force knobs on Q-links 1-8/9-16 (the API's qlink button Press/Hold does nothing).

## 19. Lua can probably read sequence events through #GetState (2026-10-24, offline, MPC 3.10.0.49)
The Lua registrar (0x2efdb04) adds `#GetState` to every scriptable object, next to `Help`; `mpc.GetState()` returns
the whole tree and `DiffStates` diffs two. The event serialiser (0x2f972c0) writes NumEvents and per event Time, type
flags and NoteEvent {Note, MidiNote, Velocity, MidiVelocity, Length, NoteEnd, Probability, Ratchet, ...}. It is
reached from the mpc.clipMatrix state (ScriptableClipLanesWrapper) and the project state (ScriptableProject). In
memory the event list is an rb-tree at list+0x60 with the event at node+0x20; count at list+0x88. Not yet run on a
device: probe = SHIFT + STEP SEQ in link/script/ForceLink.lua (see link/HANDOFF_LINK.md).

## 20. Force NOTE layout, Q-link OLED rendering, and script pad APIs (2026-10-24, offline, MPC 3.10.0.49)
**Q-link OLEDs, pixel-exact.** MPC's OLED font is an 8-byte/glyph row-major table in the MPC binary (3.10 at
0x65ce660, identical in 3.9.1 at 0x509a660): row 0 blank, 5x7 glyphs, slashed zero. Text is upper-cased,
proportional (advance = ink width + 1, space = 4 + 1), centred at floor((128 - advances) / 2), ink on rows 7-13.
Value bar: outline rows 18-29 full width, fill rows 21-26 from x 3, 122 px at full scale. No value text on the OLED.
Value changes are partial writes (pages 2-3). `force-link/gen_mpc_font.py` bakes the font from the local binary at
build time (never committed); `floled.c` renders it; all 11 captured real-Force frames reproduce with 0 pixel
differences. The script sends `q.GetPosition()` (0-127) as the bar and bar-only updates on value changes.
**Drum NOTE layout (ADA2PadMap2x2 at 0x1522980).** 64 pads = banks A-D as 4x4 quadrants: A bottom-left,
B bottom-right, C top-left, D top-right, each numbered from its bottom-left (y counts up, as MPC pad 1 =
bottom-left). PadMap1x1 = one 4x4 bank. UI strings "Drum Banks %c-%c" / "Drum Bank %c" (paging A-D / E-H).
**Script pad APIs.** `AddNoteToMpcPad` pad <= 15 (current bank only); `AddNoteToForcePad` pad <= 63;
`AddNoteToVirtualPad` pad <= 127 (absolute program pad, ignores bank and note map). `pads.TapVirtual/PressVirtual/
ReleaseVirtual/IsPressedVirtual/VelocityVirtual` (1-64), `pads.LightRGBColor/LightBrightness` (1-64),
`pads.CurrentBank` (writeable), `EnsurePadVisible`, `qlinks[i].GetPosition/SetPosition`. A `force` control-surface
namespace (all Force buttons + Force pads: Tap/Press/Release/IsPressed/LastHitPad, no light getter) is registered
unconditionally. Only script callbacks: HandleMIDINoteOn/Off, HandleMIDICC, HandleTimer; only `out:` mapping is
`out:cc:qlink`, so a script cannot read what the Force's own pad responders would light.
**Not resolved offline:** the melodic NOTE layout (ADA2PadNoteResponder: scale type, base note, octave shown as
internal - 2; row interval and colours run through generic property/queue code). Needs a capture of the real Force.

## 21. Real Force NOTE mode, melodic track (2026-10-25, device capture `local/captures/note-keys.bin`, Force MPC 3.9.1)
Pad index = row * 8 + col, row 0 = top (56 = bottom-left). User actions: NOTE on a keygroup/plugin track, pads,
octave up/down, then chromatic -> scale mode, change scale, change key.
- **Chromatic layout:** each row 5 semitones (a 4th) above the row below, +1 semitone per pad to the right
  (verified from which pads light together). All pads dim white `19 19 19`; root-note pads (pitch class of the key)
  in a colour (`66 05 66` here).
- **Scale (in-key) layout:** every pad is a scale note; each row starts 3 scale steps above the row below; the
  bottom-left pad is the root, so a key change leaves the root positions unchanged. Roots coloured (`66 05 35` /
  `66 35 05` seen), other pads dim white.
- **Scale mode on, before the scale change** (about 1:54): the layout stayed chromatic and a set of pads took the root
  colour (pitch classes 0, 2, 4, 6, 8 in that capture). Meaning not certain yet.
- **Pressing a pad:** the pad, and every pad with the exact same note, `00 7f 00` (bright green); pads with the same
  pitch class in other octaves `00 2a 11` (dim green); restored on release.
- **Octave up/down:** shown on the main display only ("Octave n"); pad colours do not change.
- SHIFT (LED `31`) relights the 16 RGB buttons at indexes 64-79 with their SHIFT functions.

## 22. Real Force NOTE mode, drum track (2026-10-25, device capture `local/captures/note-drum.bin`, Force MPC 3.9.1)
- **One bank of 16 pads, in the bottom-left 4x4** (indexes 32-35, 40-43, 48-51, 56-59; pad 1 = bottom-left, rows
  upward = MPC order). The other 48 pads are off (`00 00 00`) and hitting them does nothing visible. So the default is
  ADA2PadMap1x1, not the 2x2 four-bank layout (FINDINGS 20 found both in the binary; 2x2 must be an option).
- Colours: each pad's program colour at reduced level (components up to `3f`, e.g. `1f 00 00`, `28 00 3f`); a hit
  shows the pad brighter (`3f 00 00`), then back.
- Banks page with the octave up/down buttons (user); no visible 16/64 setting. SHIFT + NOTE (looking for settings)
  cleared the 16 pads for a moment and restored them; NOTE LED value 4 meanwhile.

## 23. Real Force STEP SEQ, drum track (2026-10-25, device capture `local/captures/stepseq.bin` + photo, Force MPC 3.9.1)
Pad index = row * 8 + col, row 0 = top.
- **Top 4 rows = 32 steps**, step 1 top-left, 8 per row (2 bars of 16ths). Empty step: the selected pad's colour very
  dim (`03 00 00` for a red pad, `03 03 00` for a yellow one). A set step: its **velocity colour** from the palette
  below (`7f 00 00` at full velocity, `7a 05 00` for a slightly softer one). Playhead: the current step `00 7f 00`
  (bright green), moving one step at a time; the previous step goes back to its colour.
- **Bottom-left 4x4 = pad select** (bank layout as NOTE mode): pads with sounds in their program colour (`1f`-level),
  flashing brighter (`3f`) when they play; the selected pad white `7f 7f 7f`; empty pads not lit.
- **Bottom-right 4x4 = 16 velocity levels**, MPC order (level 1 bottom-left of the quadrant, 16 top-right), colour
  of level k = `3f+4k, 3f-4k, 00` (yellow -> red; level 16 = `7f 00 00`). The selected level white `7f 7f 7f`; one
  level showed `00 1e 1e` after another was selected (meaning tbd, maybe the previous choice).
- So the Force's step colours are velocities, and selecting a level sets the velocity for new steps (our link page
  played the pad at that level instead: to change).
- User note on 22: the drum NOTE page may have shown one bank only because the program had only 16 pads loaded; the
  2x2 four-bank layout may appear with more pads. To check with a fuller program.

## 24. Real Force Q-link OLEDs while turning (2026-10-25, device capture `local/captures/qlinks.bin`, Force MPC 3.9.1)
Frames rendered to `local/captures/qlinks_frames.png`.
- **Idle:** name in the small font (rows 7-13) + outlined bar (rows 18-29, fill rows 21-26), as in section 20.
- **While a knob is touched or turned:** the display switches to the **value in a large font** (2 px strokes, about
  8 x 12 px per glyph, ink on rows 5-16, centred; e.g. "0.00dB", "-INF dB", "50L", "3R", "C", "5.0") above a
  **shorter bar**: outline rows 24-31 full width, fill rows 27-28 from x 3. It returns to the name view after release.
  Updates while turning are partial writes (pages 2-3 / small x ranges).
- **Pan (bipolar) parameters:** the bar is drawn from the centre: a small marker at the middle for "C", growing left
  or right of the centre for L / R values (not a fill from the left).
- `0A` setup (`<disp> 00 03 00 7f 00 00`) is resent to displays 2-7 when the page changes.
- The large font is not a bitmap table in the MPC binary (the small one is); MPC carries Roboto .ttf files, so it is
  probably rendered from a font. Plan: harvest glyphs from captures (digits, . - dB L R C INF seen), fall back to a
  scaled small font for the rest.
- During this session the Force's MPC once stopped answering the controller (input arrived, nothing sent back, OLEDs
  blank) after SHIFT + NOTE and the NOTE settings; `systemctl restart acvs` fixed it. Not caused by the link code
  (stock MPC, only addins); watch for it.

## 25. `#GetState` is not reachable from a controller script (2026-10-25, device, Live III MPC 3.10.0.49)
SHIFT + STEP SEQ probe (`local/captures/getstate_probe.txt`): `obj["#GetState"]` is nil on the sequence and clip
event lists, `currentSequence`, `clipMatrix`, `project`, and `mpc.GetState` is nil too. The script's objects are plain
tables of functions with no metatable, so the registrar seen offline (section 19) does not reach Lua scripts here.
Also seen: in Grid View the selected clip's event list has the notes (`GetSize()` 450) and the current sequence 0;
`currentTrack.GetType()` = "Drum"; `stepSequencer.GetCurrentMode()` = "Drum Seq"; loop 15360-184320 ticks.
Next route for real 32 steps: the shim reads the event list in memory (rb-tree at list+0x60, count +0x88, section 19),
captured when the script calls `events.GetSize()`; the event field offsets come from the serialiser at 0x2f972c0
(offline); events go to the script as sysex (`mappings.script.SetHandleSysex`).

## 26. MPC numbers its 16 Q-links column-major (2026-10-25, device, Live III MPC 3.10.0.49)
**Force knob order changed 2026-12-05** (user report: MPC Q-links 1-4 appeared on Force knobs 1, 5, 9, 13). The Force now
shows MPC's numbering: page 1 = Q-links 1-8 = script 12-15, 8-11; page 2 = 9-16 = script 4-7, 0-3 (knob k of bank b =
`4 * (3 - b) + k`). It no longer mirrors the Live III's knob rows described below. Offline tested; not yet confirmed on the device.
The Live III's 4 knobs in Q-link bank b (0-3) are script Q-links `4 * (3 - j) + b` (j = knob 0-3, left to right;
confirmed by the user: bank 1 = Cut Off, Resonance, Env Mod, Decay = 12, 8, 4, 0; bank 2 = 13, 9, 5, 1). A load or Q-link mode change updates all 16 at once, so the Force follows the Live III's bank only when exactly one
Q-link changes on its own. `qlinks[i].GetPosition()` follows the value (0-127)
when the Live III's knob turns. The Force knobs' relative CCs reach large steps when turned fast; applying them in
full (AddInfiniteCCToQLink) made values jump and wrap, so the script now twists with each step capped at 3.
- (2026-10-25, later) `GetPosition()` returns the previous value (one change behind), so a script cannot step the
  position itself reliably; `Twist` wraps at the ends. Back to MPC's own infinite-CC mapping, with flsurf capping each
  knob step at +1 / -1 (raw steps were 1-5 when turned fast; one stray opposite step seen). Some plugins page their
  Q-links (a "PAGE" Q-link changes every target), which also looks like jumping.

## 27. Reading a clip's notes from MPC's memory (2026-10-25, offline: 3.10.0.49 binary + QEMU aarch64 harness)
- `events.GetSize()` (lambda at 0x2f939a0): `wrapper = *(self + 0x98); list = wrapper->vtable[2]()` (the lookup; null throws
  "Event list does not exist"), then returns the count at `list + 0x88`. The list holds a `std::multiset` of events at
  `list + 0x60` (header `+0x68`, leftmost node `+0x78`, count `+0x88`); each node's event starts at `node + 0x20`.
- Event (offsets from the event): time int64 (ticks, 960 per quarter) `+0`; type byte `+8` (3 = note; IsNoteEvent is
  `type == 3`); velocity float 0-1 `+0x10` (MidiVelocity = trunc((v + sgn(v) / 254) * 127)); length int64 `+0x28`
  (NoteEnd = time + length); MIDI note byte `+0x30`; ratchet bits 32-34 of the qword at `+0x30` (+1); probability byte
  `+0x32`; modifier type byte `+0x31`. The serialiser is at 0x2f972c0.
- `CreateNoteEvent(note, timeCode, velocity, length, probability)` (0x2f9df08) builds the event, INSERTS it
  (0x1fa6e6c) and returns its encoded string (0x2f9dda0: a field object with version, time, type, channel, selected,
  muted ..., compressed and base64-wrapped: not reproducible offline). `DeleteEvent(encoded)` needs such a string.
- Patch: `spoof/stepsnap.c` replaces the `cbz x0, <error>` at 0x2f939bc with a `b` to a veneer in a page mapped within
  128 MB of it (`cbnz` + long `b` for the error path, then `stp`, `blr` the C reader, `ldp`, `b` back), so no jump
  into MPC's code is indirect (BTI-safe). It only patches if the 13 words 0x2f939a0-0x2f939d0 are exactly the
  expected ones (`spoof/check_orig.py`: matches 3.10.0.49, not 3.9.1), reads MPC's memory with `process_vm_readv`
  (pipe `write()` fallback), and a crash guard file turns it off after two starts that did not survive 30 s.
- `spoof/stepsnap_test.cpp` (in `build.sh`): a fake GetSize made of the real words, a real `std::multiset` with
  the same layout, patched and called under QEMU: counts, fields, per-step velocities, registers kept, null list, garbage
  pointers, the guard. Not yet run against MPC itself.

## 28. First device run of the stepsnap patch (2026-10-25, Live III, MPC 3.10.0.49)
- The patch installs at 0xaaaaada339bc (load bias 0xaaaaaaa00000, MPC runs without ASLR under `setarch -R`), the veneer
  at 0xaaaaaaa33000; MPC runs on, the crash guard clears itself after 30 s; reads of real clips work (lists of 100+ notes).
- Event times of a clip start at 0 (clip-relative): the first notes read were time 0, 240, 480 ... (note 38, 44, 51 ...).
  `PlayheadPosition` is global (sequence) time (bar ~32 = 123,840 while the clip is at bar 1): do not mix them.
- `CreateNoteEvent` returns strings of 2341-2373 characters. Sysex answers of that size from the library reach the script.
- In MPC's own step-sequencer mode the 16 MPC pads are the step buttons and their lights the step lights: `pads.Tap` toggles
  steps of the selected pad's lane there, and `pads.LightRGBColor` shows step states.

## 29. The Live III's pad-perform scale and root, read from MPC's memory (2026-10-25, device, MPC 3.10.0.49)
Scripts cannot see the scale (`padPerform`/`keyboardControl` in the script API are only the two hardware buttons; a name
walk of `mpc` found nothing). MPC's project serializer (0x17a7468) names the fields of its pad-perform settings object:
Type +0x208, ScaleBasedChord +0x388, ChromaticChord +0x3e0, **ScaleType +0x260, BaseNote +0x2b8**, BankBehaviour +0x4e8.
The note layout builder (0x16c1224, x0 = this) reads them via `this+0x118`, plus +0x330 (always 2 so far). The library
hooks that function's entry to keep `this` and reads the three ints (fault-safe) on every events poll.
Device readings: root 0 = A (C = 3, D = 5, F# = 9); scale types in MPC's list order with Chromatic first (Major 1,
Natural Minor 2, Dorian 6, Hungarian Gypsy 15). Sysex `F0 7D 53 07 <type> <root> <third> F7` to the script.

## 30. Port to stock MPC 3.10.1.8; Akai's MPK mini scripts; MPC's own Force controls (2026-11-05, device)
- **Offsets, 3.10.1.8 (build 38fdde70994):** events.GetSize 0x2fdb860 (patch site +0x1c), scale/root builder 0x16db5e4,
  event encoder 0x2fe5c60 (3.10.0.49: 0x2f939a0 / 0x16c1224 / 0x2f9dda0). Found by matching instruction words with
  PC-relative operands masked. The GetSize words are identical; the encoder's two adrp/ldr words differ. `stepsnap.c`
  has a table of builds and checks the code of each before patching. Scale/root struct offsets (+0x260, +0x2b8) were
  not re-verified separately beyond the builder matching.
- **Script signing is unchanged:** the 3.10.0.49 salt gives the right checksum for Akai's shipped `mpkMiniMkIV.lua` and
  for the Addin Restore script on 3.10.1.8. The salt is not at the old file offset in 3.10.1.8 (not located); the
  decode loop uses the same key.
- **Akai's scripts** (`/usr/share/Akai/SME0/Devices/Akai/`: only mpkMiniMkIV and mpkMiniPlusII) use the same API as
  ForceLink. New to us: `commandManager.Undo/Redo`, `sequencer.Stop/SetMetronomeEnabled`, `clipMatrix.StopAllClips`,
  `qlinks.SetQLinkFineAdjust`, `mappings.tracks.mutes.AddNoteToTrackMute`, `mappings.pads.AddNoteToMpcPad`.
- **`mpc.force.<name>`**: one control per Force button (arp, assignA/B, clip, clipStop, copy, crossfader, cursor*, dataDial,
  dec/inc, delete, edit, launch, load, master, matrix, menu, mixer, mute, navigate, note, pads, qlink(s), recArm,
  rowLaunch1-8, save, select, shift, solo, stepSeq, stop, stopAll, tap, trackAssign1-8, trackSelect1-8, undo), each with
  Press / Release / Hold / DoublePress / Help. ForceLink hands Force buttons on to these (MPC does what a real Force does).
  Scripts get no LED state from MPC for them: lights are dim / bright-while-held, or derived from readable state.
- **Per-track state** is in `mpc.tracks` (GetMute/SetMute, GetSolo/SetSolo, GetTrackRecordArmed/SetTrackRecordArmed(index));
  the 8 buttons under track select follow MUTE / SOLO / REC ARM / CLIP STOP with it. Track index = global matrix column
  (assumed 0-based; each press is logged).
- The combo is MAIN + MENU (Force: MATRIX + MENU) because 3.10.1 uses SHIFT + MENU; confirm window 8 s.

## 31. Latency and the USB-network experiment (2026-11-08, device)
- Note feel: `TCP_NODELAY` was already on everywhere. Measured Force to Live III over Wi-Fi: TCP RTT 31-50 ms (variance 10-26 ms), ping avg 24 ms, max 67 ms, no retransmits. The Wi-Fi hop (the devices sit on different subnets, 192.168.1.x / 192.168.2.x) is the main cost; the Lua hop on the Live III was not measured (`FLSURF_LAT=1` on flsurf, `FORCESPOOF_LAT=1` for the shim add logging).
- The Force's kernel (6.18.26) has DWC2 dual role, configfs, ECM/NCM/RNDIS built in; the Live III (6.18.44) has `cdc_ether` as a module.
- Wiring: the Force's USB-B jack goes through its internal "Force Hub"; `/sys/devices/platform/usb-mux/state` (`internal`/`external`) chooses whether the hub goes to the Force's own host controller or to the jack. The DWC2 gadget sits on hub port 7.
- Result: with the mux on `external` and an `ecm.usb0` gadget, the Live III got a USB Ethernet device: RTT 0.24-0.3 ms, max 1.6 ms, no loss. BUT the Force's pad/OLED controller ("Akai Pro Force", a USB device on the same hub) moves to the Live III with the hub, so flsurf loses it: pads, buttons and OLEDs go dead. Reverting the mux (and removing the gadget) restored it. So USB networking over the jack does not work while the Force is a surface.
- The Live III's address on the USB interface is flushed when MPC restarts (interface unmanaged).

## 32. USB mode (2026-11-08, device)
- With the mux on `external` the Live III sees the Force's hub: the controller shows up as ALSA card id `Force` (hw:N,0,0/1, same ports as on the Force), so the unchanged `flsurf` (now also built for aarch64, `flsurf.a64`) runs on the Live III. TCP RTT to the shim on localhost: 20-70 us. Playing feels good (user).
- The Force's own MPC (acvs) must stay stopped: when it starts it sets the mux back to `internal` and takes the controller.
- `forcelink usb on|off`, `usb.conf` on both devices; Force `link.sh` runs `flsurf -W -s switch.conf` (listener only), Live III `link.sh` runs a transient unit `forcelink-flsurf` (Restart=always, `-N -s`) so it follows the cable. Tested: link -> stock -> link by `forcelink`. MAIN + MENU on the Force in USB mode: to test by hand.

## 33. Can the Force play / edit a track other than the Live III's current one? (2026-11-14, device, MPC 3.10.1.8)
Independence probe (SHIFT + CLIP in MATRIX, `probeIndependence` in `ForceLink.lua`), output in the acvs journal (`INDEP` lines):
- `mpc.tracks` has `SetCurrentTrack`, `SetTrackInputPort`, `SetTrackInputChannel`, `SetTrackMonitorState`, but the matching
  getters called as `mpc.tracks.Get...(tracks, i)` all fail (`ERR <i>`), like the mute/solo names on `mpc.tracks` itself
  (FINDINGS 30). `tracks.normalTracks[i]` (the per-track objects that work) has colour, name, mute, solo, rec arm, pan,
  volume, sends 1-4, type: **no MIDI input port / channel / monitor**. So the script cannot route the Force's notes to a
  track by its MIDI input: NOTE on a non-current track is not possible from Lua alone.
- `aperture.SelectTrack(col)` moves MPC's current track (the Live III's screen follows): no separate "Force track" in MPC.
- The probe's restore (`aperture.SelectTrack` back after 3 s) logged "restored track 2" (index 2 = the track it started
  on), but the user saw the Live III stay on the probe's track: the restore's effect on the Live III is not confirmed.
- Note editing: `selectedClip.events` only (CreateNoteEvent / DeleteEvent / SetNote / SetNoteVelocity / MoveEvent /
  SetNoteRatchet / ... all on the selected clip); there is no per-clip events object in the script API.
- Routes left: (a) the user sets a track's MIDI input to the "Force Link" port / a channel and monitoring by hand in MPC,
  and the Force sends that track's notes on that channel (manual, plain notes, no drum virtual-pad mapping); (b) the
  library inside MPC (stepsnap) writes notes into another clip / sets the track's input fields from memory: the same
  native route as mpc-3-ce's step editor (offsets per MPC build).

## 34. The `mpc.tracks` functions take the track NAME: per-track MIDI input is reachable from Lua (2026-11-22, device, Live III MPC 3.10.1.12)
Lead from ryanmgilmore's Move script (mpc-control-script-move: `GetTrackRecordArmed(name)` on a Live II). `probeByName`
in `ForceLink.lua` (`BYNAME` journal lines), on the current track `Plugin 001` (index 0, a plugin track), MPC 3.10.1.12
(build f088e9c8427; the Live III had updated from 3.10.1.8):
- Called as `mpc.tracks.F(name, ...)` (dot, no self) every function tried works; `F(tracks, name)` fails (the error
  text is the name). FINDINGS 30 / 33 only tried index forms, so "they error in every form" was the argument type.
- Read: `GetTrackRecordArmed` true, `GetSolo` false, `GetMute` false, `GetTrackInputPort` 2147483645 (0x7FFFFFFD),
  `GetTrackInputChannel` 0, `GetTrackMonitorState` 2, `GetTrackOutputPort` 2147483637 (0x7FFFFFF5),
  `GetTrackOutputChannel` 16, `GetTrackVolume` 0.708 (-3 dB), `GetTrackPan` 0.5, `GetTrackColour` 16711935,
  `IsTrackMidiTriggered` true, `IsTrackMixable` true.
- Write (each set, read back, then restored, all confirmed by read-back): `SetTrackRecordArmed(name, false)`,
  `SetSolo(name, true)`, `SetMute(name, true)`, `SetTrackInputPort(name, 0)`, `SetTrackInputChannel(name, 1)`,
  `SetTrackMonitorState(name, 0)`. Setters return nothing.
- `mpc.tracks.Help(f)` returns nil.
- **Corrects FINDINGS 33:** a script can set any named track's MIDI input port, channel and monitoring, so route (a)
  can be automated: give the Force's track input = the "Force Link" port + a channel + monitoring on, without the
  user touching MPC's track settings, and the Force can play a track that is not the Live III's current one.
- **Port numbers (same day, `probePorts` watcher, `PORTS` journal lines):** with track 1's input set to Force Link by
  hand, `GetTrackInputPort(name)` = **-809768406** (0xCFBBEA2A); every other track 2147483645 (0x7FFFFFFD, the
  default, presumably All). Not an index, and not a Java/FNV-1a/djb2/CRC32 hash of "Force Link" or obvious variants:
  an ID MPC gives the port. **Stable:** the project saved with it, MPC restarted, project reloaded: track 1 still
  -809768406. The setting is saved in the project. (A first attempt that wasn't saved came back as 0x7FFFFFFD.)
  So the script can set a track's input to Force Link with `SetTrackInputPort(name, -809768406)`, or read the ID from
  any track the user set once. Untested: whether the ID is the same on another unit / after a firmware update, and
  what a script-set value does to routing (does the Force then play that track).
- Earlier open questions: 0x7FFFFFFD is probably "All" (a sentinel near INT_MAX, as is output 0x7FFFFFF5); real ports
  are small indices, but which index is "Force Link" is unknown. Next: set a track's input to Force Link by hand in
  MPC, read `GetTrackInputPort(name)`, and check the index stays the same across restarts. Also map the monitor values
  (2 seen; 0 set) to MPC's monitor menu, and whether channel 0 = All or channel 1. Track names need not be unique.

## 35. A controller script can load native code: `package.loadlib` (device, Live III, MPC 3.10.1.8 and 3.10.1.12)
OpenMPC's **Addin Restore** (open-mpc/mpc-vst-plugins `tools/mpc_patch/addin_restore`) and its Plugin Manager background
server are built on this, and run on every boot of the Live III here:
- In MPC's Lua VM `io` and `os` are **nil**, but `package.loadlib(path, symbol)` **works**: it dlopens a native library
  (aarch64 on Gen2) into the MPC process and returns a C function (a `lua_CFunction`) the script calls. `debug.getinfo(1, "S")`
  gives the script's own path, so the library can sit next to it.
- The native code runs inside MPC as MPC's user (root): it can read and write files, `fork`, and run commands. Addin
  Restore writes `/run` systemd drop-ins and restarts MPC; the Plugin Manager server starts a daemon. Anything spawned
  from inside MPC is in MPC's cgroup and dies when MPC restarts: start long-lived work with `systemd-run --unit=… --collect`.
- The signed checksum covers the `.lua` only, so the library can change without re-signing.
- A device script **needs no `input=`/`output=` lines**: Addin Restore's `.ini` has only `device`, `manufacturer`,
  `script`, `scriptVersion`, `checksum`, and its main chunk runs at every MPC start (journal `[addin-restore] script loaded`).
  So a script can be a boot hook with no controller at all.
- Consequence: several "no from Lua" walls (USB access, state dump, reading MPC's memory) have a way round from a
  device script: a loadlib'd library, with the same power and the same risks as an LD_PRELOAD shim (a crash takes MPC
  down; offsets per build), but no stick, SSH or root setup to install once the files are on internal storage.
- 2026-11-27: force-link's Live III side lost its boot step when the Live III moved from the boot stick to Addin
  Restore (the stick ran `forcespoof/boot.sh`). Addin Restore 1.3.0 (branch `addin-restore-boot-hooks`) adds
  `ADDIN_BOOT=<file>` in an addin's `addin.manifest`: `sh <file> boot` once per boot; forcelink's `link.sh boot` starts
  flsurf's unit in USB link mode.

## 36. HandleMIDISysex: MPC compiles the bytes into a Lua string literal (2026-11-29, device, Live III MPC 3.10.1.12)
The journal showed `sol: syntax error: [string "ForceLink.HandleMIDISysex('}S...")]: unfinished string` (also `invalid
escape sequence`): MPC calls a script's sysex handler by building Lua source with the message inside '...'. A data byte
0x0A, 0x0D or 0x5C (and by the same rule 0x27) is a syntax error and the message never arrives (2840 errors since
midnight; STEP SEQ rows took many seconds to appear). A sender must escape those bytes (stepsnap: 7E, byte ^ 0x40).

Script sysex also arrives slowly: in STEP SEQ the library answered every GetSize, alternating the clip's and the
sequence's lists, and states queued up (after 12 quick step entries the histogram replayed 48x1..48x12 one every
0.84 s, 11 s behind). Fix (same day): reply per list only on change, resend every 10 s, ask for the sequence list only
when the clip has none. Keep script-bound sysex to a few messages a second. (The exact delivery rate is not measured.)
After the fix the user reported step entry lagging about 1 s, down from more than 20 s.

## 37. `pads.IsPadVisible` does not reliably tell a drum plugin from a synth (2026-11-29, device, Live III MPC 3.10.1.12)
Used to spot plugins with a drum pad layout (all report Type "Plugin"; 2026-11-14: 6W6 all 16 pads true, a synth all
false). Not steady:
- A synth plugin track went from "not visible" to "visible" with the same track and clip selected, and just after an
  MPC start the same track read all 16 visible, then not, a second apart. STEP SEQ flipped between drum and melodic.
- Remembering "once not visible = melodic" misread a drum plugin (8W8) read while its track was being set up or the
  project was loading. (The script stopped asking after that, so whether it later read visible is unknown.)
- What changes the answer is unknown (the MPC screen in view is one guess). Don't build a mode on it without a manual
  override (ForceLink: SHIFT + STEP SEQ). Each call is a native call (a few ms): don't ask 16 of them on every tick.

## 38. `clipMatrix.GetColumns` is not a dependable track count (2026-11-29, device, Live III MPC 3.10.1.12)
It followed added tracks (1, 2, 3, 4) in earlier runs the same day, then in one run read 1, 0, 1 at load and never 2
although a second track had been added and `mpc.tracks.normalTracks[1]` had its name. Counting the named
`normalTracks[i]` from 0 (property reads, free) and taking the larger of the two fixed the Force's track buttons.

## 39. The record-armed track receives a controller's notes, whichever track is selected (2026-11-29, device, Live III)
With track 1 armed and track 2 selected from the script (`aperture.SelectTrack`), plain MIDI notes from the Force's pads
still played track 1: selecting a track from a script did not move the arm (the MPC's multi-record button showed off).
`mpc.tracks.normalTracks[i].SetRecArm(bool)` (dot call) works and reads back at once through `.RecArm.value`. ForceLink
moves the arm to the picked track when exactly one track is armed; the user confirmed the pads then follow.

## 40. Script clip rows: row 0 is the track's sequence (arrangement), clips are 1 up (2026-11-30, device, Live III 3.10.1.12)
`mpc.clipMatrix.GetSelectedClipRow()` and `TriggerClip(col, row)` number rows like the MPC Clip Bridge: 0 = the Main /
Sequence slot, 1 up = Clip Matrix slots. The selected row read by the script matched the bridge's `sel_row` (1, and 0
with the arrangement selected). `TriggerClip(1, 0)`, meant as "the first clip", returned true and switched track 2 to
its Arrangement (bridge `seq_mode=1`), leaving the clip stopped. Don't convert between the two numberings.
