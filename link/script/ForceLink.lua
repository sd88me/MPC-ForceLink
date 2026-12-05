-- ForceLink: an Akai Force (via flsurf on the Force + the "Force Link" port of forcespoof B mode) as an extra surface
-- for an MPC on 3.10. The Force shows its own 8x8 clip window, independent of what the MPC's own pads are doing.
-- v1 (2026-10-24): three pad modes, picked with the Force's MATRIX / NOTE / STEP SEQ buttons:
--   MATRIX           pads launch the clip under them; colours: clip = its colour (dim when stopped), blinking when queued
--   NOTE             pads play the MPC's own 64-pad mode: each Force pad is one quadrant of an MPC pad (2x2 Force pads
--                    per MPC pad, MPC pad 1 bottom-left); colours = the MPC pad colours. Quadrant order: QUAD below.
--   STEP SEQ         the top two rows mirror the MPC's 16 step-sequencer buttons (colours, brightness); a tap taps it
-- v0 matrix features:
--   row launch 1-8   launch the scene row; track select 1-8 select the track; track arm row 1-8 stop that track
--   arrows           move the 8x8 window (SHIFT: by 8)
--   Q-link knobs     the 8 MPC Q-links, names and values on the OLEDs
--   PLAY / REC       transport, PLAY lit while playing
-- Force note numbers: pads ch10 note 54 + row*8 + col (row 0 = top); buttons ch1 notes (FINDINGS 12.6).
-- Text to the Force's OLEDs: sysex 7D 46 <flcmd command> (flsurf draws it).

local deviceName = "ForceLink" -- must match the file name
local port = 0                 -- the one Force Link output
local dev = ForceLink

local PAD0, PADS = 54, 64
local BTN = {play = 0x52, stop = 0x51, rec = 0x49, shift = 0x31,
             up = 0x70, down = 0x71, left = 0x72, right = 0x73,
             matrix = 0x03, note = 0x04, step = 0x75, knobs = 0x01,
             undo = 0x43, stopAll = 0x5F, tap = 0x35}
-- NOTE mode: quadrant index for the position inside a 2x2 block (1 = top-left, 2 = top-right, 3 = bottom-left,
-- 4 = bottom-right). A guess until checked on the device.
local QUAD = {2, 3, 0, 1}   -- checked 2026-10-24: the MPC's quadrant 0/1 are the bottom row
-- Force buttons MPC already knows (mpc.force.<name>.Press / Release): handed straight to MPC, so they do what they do on
-- a real Force (COPY, DELETE, SELECT, MUTE, SOLO, ARP, ...; with SHIFT too, which is passed on as well)
local setLed          -- defined with the LED cache below
local PASS = {[0x34] = "select", [0x7A] = "copy", [0x26] = "delete", [0x76] = "arp", [0x5B] = "mute", [0x5C] = "solo",
              [0x5D] = "recArm", [0x5E] = "clipStop", [0x74] = "launch", [0x7B] = "assignA", [0x7C] = "assignB",
              [0x35] = "tap", [0x23] = "load", [0x24] = "save", [0x25] = "edit", [0x09] = "clip", [0x0B] = "mixer",
              [0x00] = "navigate", [0x05] = "master", [0x36] = "inc", [0x37] = "dec", [0x31] = "shift"}
-- The 8 buttons under the track-select row work like the real Force's: MUTE / SOLO / REC ARM / CLIP STOP pick what they do
local lowerMode = "clipStop"
local forceTrack        -- the track the Force has selected (global column); only the independent STEP SEQ leaves MPC's alone
-- A dialog on the MPC's screen (New Project, ...): project-scoped native calls can then abort MPC in a way pcall cannot
-- catch (COMMUNITY C6), so the Force's pads and buttons do nothing but SHIFT and the transport until it is closed.
local function popupOpen()
    local em = mpc.engineMode
    local ok, p = pcall(function() return em.CurrentPopup.value end)
    if not ok or p == nil then return false end
    p = tostring(p)
    return p ~= "" and p ~= "No Popup"
end
local function tui(t) if mpc.ui and mpc.ui.ShowTUIFeedback then pcall(mpc.ui.ShowTUIFeedback, t) end end
local function selectInMpc(idx)
    local cm = mpc.clipMatrix
    if idx and cm and cm.SelectTrack then
        local ok, err = pcall(cm.SelectTrack, idx)
        print("ForceLink: clipMatrix.SelectTrack(" .. tostring(idx) .. ") -> " .. tostring(ok) .. " " .. tostring(err))
    end
end
local LOWER = {mute = "mute", solo = "solo", recArm = "arm", clipStop = "clipStop"}
local heldBtn = {}      -- MPC does not tell scripts which button lights it would show: dim = available, bright while held
-- MATRIX: hold DELETE and tap a clip = delete it; hold COPY, tap a clip (source), then tap slots = copy it there (the source stays
-- until COPY is released). MPC's own COPY / DELETE presses are still passed on, but the pads are the script's, so it does the
-- edit itself with clipMatrix.DeleteClip / CopyClip (the same calls the Move script uses on a Live II).
local copySrc            -- {col, row} global, while COPY is held
local function pass(note, down)
    local c = PASS[note] and mpc.force and mpc.force[PASS[note]]
    if not c then return false end
    heldBtn[note] = down or nil
    if note == 0x7A and not down then copySrc = nil end
    if down and LOWER[PASS[note]] then lowerMode = LOWER[PASS[note]] end
    setLed(note, down and 3 or 1)
    local f = down and c.Press or c.Release
    if f then pcall(f) end
    return true
end
local mode = "matrix"
local ticks = 0 -- timer ticks (250 ms)
local stepSeq, stepTap, stepBright -- the step sequencer object and its functions, found in OnLoad
local LAUNCH0, TRACKSEL0, TRACKARM0 = 56, 96, 41

local aperture, clipProps -- found in OnLoad
local originCol, originRow -- the window's top-left in the global clip matrix (polling fallback)
local shift = false
local blinkOn = false
local padCache = {}

local function sysex(bytes) dev.midiOut.SendMIDISysex(bytes, port) end
local function text(cmd) sysex(string.char(0x7D, 0x46) .. cmd) end
local function led(cc, value) dev.midiOut.SendMIDICC(0, cc, value, port) end

local function argb(c)
    c = c or 0
    return math.floor(c / 65536) % 256, math.floor(c / 256) % 256, c % 256
end

-- the per-clip State enum (COMMUNITY C2; device 3.10.1.12: a stopped clip with content reads 2)
local STATE_NAMES = {[0] = "NoSlot", "Empty", "Ready", "WillPlay", "Playing", "WillStopPlaying", "WillRecord", "Recording",
                     "WillStopRecording", "WillOverdub", "Overdubbing", "WillStopOverdubbing"}
local function stateName(s)
    if type(s) == "number" then return STATE_NAMES[s] or tostring(s) end
    return tostring(s)
end

local FULL, DIM = 0.8, 0.15   -- playing / stopped clip brightness

-- global matrix position of a pad in the Force's window
local function globalPos(col, row)
    if aperture and aperture.ToGlobalColumn then
        local ok1, gc = pcall(aperture.ToGlobalColumn, col)
        local ok2, gr = pcall(aperture.ToGlobalRow, row)
        if ok1 and ok2 then return gc, gr end
    end
    return col + (originCol or 0), row + (originRow or 0)
end

local function trackOf(col) local gc = globalPos(col, 0); return gc end
-- per-track state lives on mpc.tracks.normalTracks[i] (0-based global column): Mute / Solo / RecArm properties and SetMute /
-- SetSolo / SetRecArm (the same names on mpc.tracks itself fail whatever the arguments)
local TRKMAP = {GetMute = "Mute", GetSolo = "Solo", GetTrackRecordArmed = "RecArm"}
local function trk(f, i, v)
    local t = mpc.tracks and mpc.tracks.normalTracks and mpc.tracks.normalTracks[i]
    if not t then return nil end
    local prop = TRKMAP[f]
    if prop then local p = t[prop]; return p and p.value end
    local setter = (f == "SetMute" and "SetMute") or (f == "SetSolo" and "SetSolo") or (f == "SetTrackRecordArmed" and "SetRecArm")
    if setter and t[setter] then
        local ok, err = pcall(t[setter], v)
        if not ok then print("ForceLink: " .. setter .. " failed: " .. tostring(err)) end
    end
end
-- A track picked on the Force for NOTE / STEP SEQ: an armed track receives the pads whichever track is selected, so when
-- exactly one track is armed the arm moves to the picked one. Several armed tracks are a choice of the user's: left alone.
local function followArm(i)
    local armed, exists = {}, false
    for n = 0, 127 do
        local ok, name = pcall(function() return mpc.tracks.normalTracks[n].Name.value end)
        if not ok or not name or name == "" then break end
        if n == i then exists = true end
        if trk("GetTrackRecordArmed", n) then armed[#armed + 1] = n end
    end
    if not exists or #armed ~= 1 or armed[1] == i then return end
    trk("SetTrackRecordArmed", i, true)
    trk("SetTrackRecordArmed", armed[1], false)
    print(string.format("ForceLink: record arm follows the Force: track %d -> %d (now %s, %s)", armed[1], i,
          tostring(trk("GetTrackRecordArmed", armed[1])), tostring(trk("GetTrackRecordArmed", i))))
end
local function lowerPress(col)
    if lowerMode == "clipStop" then if aperture then aperture.StopClipsOnTrack(col) end return end
    local i = trackOf(col)
    if lowerMode == "mute" then trk("SetMute", i, not trk("GetMute", i))
    elseif lowerMode == "solo" then trk("SetSolo", i, not trk("GetSolo", i))
    elseif lowerMode == "arm" then trk("SetTrackRecordArmed", i, not trk("GetTrackRecordArmed", i)) end
    print(string.format("ForceLink: lower %s col %d track %s: mute=%s solo=%s armed=%s", lowerMode, col, tostring(i),
          tostring((trk("GetMute", i))), tostring((trk("GetSolo", i))), tostring((trk("GetTrackRecordArmed", i)))))
end

-- clip presence and play state: 0 = no clip, 1 = stopped, 2 = playing, 3 = queued, 4 = recording.
-- Read from the clip's State property (free; the grid listens to it), not the global matrix's HasClip / ClipIs* functions
-- (each native function call costs about 2.9 ms, COMMUNITY C12). The matrix functions stay as the fallback when the property
-- is missing or checkStateOne() has seen it disagree with HasClip.
local STATUS_OF = {[2] = 1, [3] = 3, [4] = 2, [5] = 2, [6] = 3, [7] = 4, [8] = 4, [9] = 3, [10] = 2, [11] = 2}
local useState = true
local function stateOf(col, row)
    local p = clipProps and clipProps[col] and clipProps[col][row]
    local st = p and p.State and p.State.value
    return type(st) == "number" and st or nil
end
local function clipStatus(col, row)
    if useState then
        local st = stateOf(col, row)
        if st == 0 or st == 1 then return 0 end
        if st and STATUS_OF[st] then return STATUS_OF[st] end
    end
    local m = mpc.clipMatrix
    if not (m and m.HasClip) then return 0 end
    local gc, gr = globalPos(col, row)
    local ok, has = pcall(m.HasClip, gc, gr)
    if not (ok and has) then return 0, gc, gr end
    if m.ClipIsPlaying(gc, gr) or m.ClipIsRecording(gc, gr) then return 2, gc, gr end
    if m.ClipIsStopped(gc, gr) then return 1, gc, gr end
    return 3, gc, gr
end

local function paintPad(col, row)
    if mode ~= "matrix" then return end                 -- clip listeners fire on every page: only MATRIX shows clips
    local idx = row * 8 + col
    local r, g, b = 0, 0, 0
    local status, gc, gr = clipStatus(col, row)
    if status > 0 then
        local p = clipProps and clipProps[col] and clipProps[col][row]
        local cr, cg, cb = argb(p and p.Colour.value or mpc.clipMatrix.GetClipColour(gc, gr))
        if status == 4 then cr, cg, cb = 255, 0, 0 end                      -- recording: red
        local k = (status == 2 or status == 4) and FULL or status == 1 and DIM or (blinkOn and FULL or DIM)
        r, g, b = cr * k, cg * k, cb * k
    end
    r, g, b = math.floor(r / 2), math.floor(g / 2), math.floor(b / 2) -- 8 bit -> the controller's 7 bit
    local key = r * 65536 + g * 256 + b
    if padCache[idx] == key then return end
    padCache[idx] = key
    sysex(string.char(0x47, 0x7F, 0x40, 0x65, 0x00, 0x04, idx, r, g, b))
end

local function setPad(idx, r, g, b) -- 8-bit colour, cached
    r, g, b = math.floor(r / 2), math.floor(g / 2), math.floor(b / 2)
    local key = r * 65536 + g * 256 + b
    if padCache[idx] == key then return end
    padCache[idx] = key
    sysex(string.char(0x47, 0x7F, 0x40, 0x65, 0x00, 0x04, idx, r, g, b))
end

-- NOTE mode: Force pad (col, row) -> MPC pad index (0 = bottom-left) and quadrant index
local function padQuad(col, row)
    local pad = math.floor((7 - row) / 2) * 4 + math.floor(col / 2)
    return pad, QUAD[(row % 2) * 2 + (col % 2) + 1]
end

local function hexRGB(s) -- "FF0000", "#FF0000" or "{FF0000}": the first six hex digits
    s = tostring(s or ""):match("%x%x%x%x%x%x")
    if not s then return 0, 0, 0 end
    return tonumber(s:sub(1, 2), 16), tonumber(s:sub(3, 4), 16), tonumber(s:sub(5, 6), 16)
end

-- A pad's colour as r, g, b: the virtual pad's Colour property (0-based, every bank, free: COMMUNITY C14) first, the
-- pads.LightRGBColor function (1-based, ~2.9 ms a call: C12) only when the property is not there.
local function padRGB(vp0)
    local pads = mpc.controlSurface and mpc.controlSurface.pads
    local okp, c = pcall(function() return pads.virtual[vp0].Colour.value end)
    if okp and type(c) == "number" then return argb(c) end
    if not (pads and pads.LightRGBColor) then return 0, 0, 0 end
    local okl, hex = pcall(pads.LightRGBColor, vp0 + 1)
    if okl and hex and tostring(hex) ~= "" then return hexRGB(hex) end
    return 0, 0, 0
end

-- NOTE mode: flsurf renumbers the pads 36 + 8 * row-from-bottom + col.
-- Drum track: laid out like the real Force (MPC 3.10 ADA2PadMap2x2, FINDINGS 20): banks A bottom-left, B bottom-right,
-- C top-left, D top-right, each 4x4 numbered from the bottom-left; each note is mapped to its absolute program pad
-- (virtual pad 0-63), so hits ignore the MPC's selected bank and the program's note map, and colours are that pad's.
-- Other tracks: the notes reach the track as plain MIDI.
local noteDrum = nil -- layout applied: true = drum pads mapped, false = plain notes, nil = not in NOTE mode

local function forcePadToVirtual(col, fromBottom)
    local bank = (col >= 4 and 1 or 0) + (fromBottom >= 4 and 2 or 0)
    return bank * 16 + col % 4 + 4 * (fromBottom % 4)
end

-- A drum track, or a plugin MPC gives a drum pad layout (the 16-pad drum layout patch: 6W6, 8W8, CW-78, ...). MPC's own
-- answer: such a plugin's pads are visible pads (pads.IsPadVisible), a synth plugin in pad perform has none (device
-- 2026-11-14: 6W6 all 16 true, Felt Bass all 16 false; both Type "Plugin"). The answer for a synth is not steady
-- (device 2026-11-29: the same track, same clip, went from melodic to "visible"), so all 16 must be visible, and a track
-- once seen otherwise stays melodic until its name or preset changes.
-- Neither rule is reliable (an 8W8 track read before its plugin loaded stayed melodic), so SHIFT + STEP SEQ sets it by hand.
local padSeen = {melodic = {}, set = {}}   -- melodic[track/preset] = true; set[track name] = the hand choice; last = logged
-- STEP SEQ on the Force's own track (flsurf's "seq" page through the Clip Bridge; see "independent STEP SEQ" below):
-- avail = flsurf reached the bridge; on = the page is shown; drum[col] = the bridge's answer by plugin name
local indep = {avail = false, on = false, drum = {}, sent = {}}
local function isDrumTrack()
    local ok, t = pcall(function() return mpc.tracks.currentTrack.Type.value end)
    if not (ok and type(t) == "string") then return false end
    t = t:lower()
    if t:find("drum") then return true end
    if not t:find("plugin") then return false end
    local pads = mpc.controlSurface and mpc.controlSurface.pads
    if not (pads and pads.IsPadVisible) then return false end
    local function prop(name) local okp, v = pcall(function() return mpc.tracks.currentTrack[name].value end); return okp and tostring(v) or "" end
    local key = prop("Name") .. "/" .. prop("PluginPresetName")
    local hand = padSeen.set[prop("Name")]
    if hand ~= nil then return hand end
    local ci = tonumber(prop("Index"))             -- the plugin's name, read by the Clip Bridge: one of the drum layout patches?
    if ci and indep.drum[math.floor(ci)] ~= nil then return indep.drum[math.floor(ci)] end
    if not padSeen.melodic[key] then           -- each call costs ~3 ms: stop at the first hidden pad, none once known melodic
        for i = 1, 16 do
            local okv, v = pcall(pads.IsPadVisible, i)
            if not (okv and v == true) then padSeen.melodic[key] = true; break end
        end
    end
    local drum = not padSeen.melodic[key]
    local line = string.format("plugin track '%s': %s", key, drum and "drum (all 16 pads visible)" or "melodic")
    if line ~= padSeen.last then padSeen.last = line; print("ForceLink: " .. line) end
    return drum
end

-- Melodic tracks, as the real Force (FINDINGS 21): chromatic rows a 4th apart, keyBase at the bottom-left, roots
-- (C; the track's scale/root are not readable by scripts) in the track colour, other pads dim white. flsurf plays
-- the notes and copies each pad press on channel 16 (pad number) for the press colours.
local keyBase = 48
local heldPads = {}   -- pad index 0-63 -> true while pressed (melodic NOTE)
-- The Live III's pad-perform scale, read from MPC by the library (FINDINGS 29): root 0 = A, scale types in MPC's list order.
-- Chromatic = the 4ths layout; any other scale = the in-key layout (every pad a scale note, root bottom-left, each row 3
-- steps up). Unknown until the library reports it: chromatic, C.
local SCALES = {   -- semitone sets; the order is MPC's (device 2026-10-25: 1 Major, 2 Natural Minor, 6 Dorian, 15 Hungarian Gypsy)
    [0] = {0,1,2,3,4,5,6,7,8,9,10,11}, {0,2,4,5,7,9,11}, {0,2,3,5,7,8,10}, {0,2,3,5,7,8,11}, {0,2,4,7,9}, {0,3,5,7,10},
    {0,2,3,5,7,9,10}, {0,1,3,5,7,8,10}, {0,2,4,6,7,9,11}, {0,2,4,5,7,9,10}, {0,2,3,5,7,8,10}, {0,1,3,5,6,8,10},
    {0,3,5,6,7,10}, {0,1,4,5,7,8,10}, {0,2,3,6,7,8,10}, {0,2,3,6,7,8,11}, {0,1,4,5,6,8,11}, {0,2,4,5,7,8,9,11}, {0,2,4,6,8,10},
}
local function scaleSet() return SCALES[liveScale and liveScale.type or 0] or SCALES[0] end
local function rootClass() return liveScale and (liveScale.root + 9) % 12 or 0 end    -- pitch class 0-11, C = 0
local function inScaleMode() return liveScale ~= nil and liveScale.type ~= 0 and SCALES[liveScale.type] ~= nil end
local function rootNote() return keyBase - keyBase % 12 + rootClass() end
local function degreeNote(d)       -- the d-th scale step above the root (d >= 0)
    local set = scaleSet()
    return rootNote() + 12 * math.floor(d / #set) + set[d % #set + 1]
end
local function keyPitch(row, col)
    if inScaleMode() then return degreeNote(col + 3 * (7 - row)) end
    return keyBase + col + 5 * (7 - row)
end
local function melodicMapCommand()
    if inScaleMode() then
        local mask = 0
        for _, k in ipairs(scaleSet()) do mask = mask | (1 << k) end
        return string.format("notemap scale %d %d", rootNote(), mask)
    end
    return "notemap keys " .. keyBase
end

local function mapNoteLayout(drum)
    local m = dev.mappings.pads
    text(drum and "notemap on" or melodicMapCommand())
    for n = PAD0, PAD0 + PADS - 1 do                   -- the channel-16 copies: to the script on melodic tracks
        if drum then
            if dev.mappings.script.RemoveNoteToScript then dev.mappings.script.RemoveNoteToScript(15, n) end
        else
            dev.mappings.script.AddNoteToScript(15, n)
        end
    end
    heldPads = {}
    for fromBottom = 0, 7 do
        for col = 0, 7 do
            local note = 36 + 8 * fromBottom + col
            if drum then m.AddNoteToVirtualPad(9, note, forcePadToVirtual(col, fromBottom))
            elseif m.RemoveNoteToVirtualPad then m.RemoveNoteToVirtualPad(9, note) end
        end
    end
    noteDrum = drum
end

local function paintNote()
    local pads = mpc.controlSurface.pads
    local drum = isDrumTrack()
    if drum ~= noteDrum then mapNoteLayout(drum) end
    if drum then
        for row = 0, 7 do
            for col = 0, 7 do
                local r, g, b = padRGB(forcePadToVirtual(col, 7 - row))
                setPad(row * 8 + col, r, g, b)
            end
        end
        return
    end
    -- melodic: colours as captured from the real Force (7-bit values doubled for setPad)
    local held, heldClass = {}, {}
    for p in pairs(heldPads) do
        local n = keyPitch(math.floor(p / 8), p % 8)
        held[n] = true; heldClass[n % 12] = true
    end
    local tr, tg, tb = 0xCC, 0x0A, 0xCC                       -- root colour: the track's, else magenta as captured
    local okc, c = pcall(function() return mpc.tracks.currentTrack.Colour.value end)
    if okc and type(c) == "number" and c ~= 0 then tr, tg, tb = argb(c) end
    for row = 0, 7 do
        for col = 0, 7 do
            local n = keyPitch(row, col)
            if held[n] then setPad(row * 8 + col, 0, 254, 0)                  -- this note: bright green
            elseif heldClass[n % 12] then setPad(row * 8 + col, 0, 84, 34)    -- same note, other octave: dim green
            elseif n % 12 == rootClass() then setPad(row * 8 + col, tr, tg, tb)  -- the root
            else setPad(row * 8 + col, 50, 50, 50) end                        -- other notes: dim white
        end
    end
end

-- button LEDs (CC on the Force: 0 off, 1 dim, 3 bright), cached
local ledCache = {}
function setLed(cc, v)
    if ledCache[cc] == v then return end
    ledCache[cc] = v
    led(cc, v)
end

-- STEP SEQ page: 32 steps as two bars of MPC's own 16-step sequencer, plus pad select and 16 velocity levels.
-- Scripts cannot read sequence events, so the bar MPC's step sequencer is on (the playhead's bar) is live and the other
-- bar shows its last-seen state. Layout (Force rows from the top):
--   rows 0-1  bar A steps 1-16      rows 2-3  bar B steps 1-16 (A = 2 * pairIndex, B = A + 1)
--   rows 4-7, cols 0-3  the 16 MPC pads of the current bank (pad 1 bottom-left): tap selects and plays it
--   rows 4-7, cols 4-7  16 velocity levels for the selected pad (level 1 bottom-left .. 16 top-right): tap plays it
-- LEFT / RIGHT page through bar pairs.
local BAR_TICKS = 3840          -- 16 steps of 240 ticks (GetTCPeriod) at 960 PPQ, 4/4
local stepCache = {}            -- stepCache[bar][step 1..16] = {r, g, b}
local pairIndex = 0
local pendingTaps = {}          -- {bar, step}: taps on the bar MPC is not on, done when it gets there
local selectedPad = 0           -- 0-based MPC pad (current bank)
local selectedLevel = 16

local function call(f, ...) if f then local ok, r = pcall(f, ...); if ok then return r end end end

local function currentBar()
    local pos = call(mpc.sequencer.PlayheadPosition) or 0
    return math.floor(pos / BAR_TICKS)
end

local function numBars()
    local e = call(mpc.sequencer.GetEndOrLoop) or 2 * BAR_TICKS
    return math.max(1, math.floor((e + BAR_TICKS - 1) / BAR_TICKS))
end

local function readSteps(bar) -- the 16 lights of MPC's step sequencer into the cache for this bar
    local row = {}
    for i = 1, 16 do
        local r, g, b = 0, 0, 0
        if stepSeq and stepSeq.LightRGBColour then
            r, g, b = hexRGB(call(stepSeq.LightRGBColour, i))
            local k = stepBright and call(stepBright, i)
            if type(k) == "number" then r, g, b = r * k, g * k, b * k end
        end
        row[i] = {r, g, b}
    end
    stepCache[bar] = row
end

local function padIndex1(p) return p + 1 end -- the pads API counts from 1, like the step buttons

local lastLoggedBar
local function paintStepLegacy()
    local cur = currentBar()
    readSteps(cur)
    if cur ~= lastLoggedBar then                              -- what MPC's step lights show at each bar change
        lastLoggedBar = cur
        local lit = {}
        for i = 1, 4 do
            lit[#lit + 1] = i .. "=" .. tostring(call(stepSeq.LightRGBColour, i)) .. "/" .. tostring(stepBright and call(stepBright, i))
        end
        print("ForceLink: bar " .. cur .. " (pair " .. pairIndex .. ") steps " .. table.concat(lit, " "))
    end
    -- pending taps for the bar we are now on
    for i = #pendingTaps, 1, -1 do
        local t = pendingTaps[i]
        if t[1] == cur and ticks >= (t[3] or 0) then call(stepTap, t[2]); table.remove(pendingTaps, i); readSteps(cur) end
    end
    if mpc.sequencer.IsPlaying and call(mpc.sequencer.IsPlaying) then pairIndex = math.floor(cur / 2) end
    for half = 0, 1 do
        local bar = pairIndex * 2 + half
        local row = stepCache[bar]
        for i = 1, 16 do
            local c = row and row[i] or {0, 0, 0}
            local k = (bar == cur) and 1 or 0.6 -- the live bar a little brighter
            setPad(half * 16 + i - 1, c[1] * k, c[2] * k, c[3] * k)
        end
    end
    local pads = mpc.controlSurface.pads
    for p = 0, 15 do -- pad select: rows 4-7, cols 0-3, pad 1 bottom-left
        local row, col = 7 - math.floor(p / 4), p % 4
        local r, g, b = padRGB(p)
        if r + g + b == 0 and pads[p] then r, g, b = argb(pads[p].Colour.value) end
        if r + g + b == 0 then r, g, b = 160, 160, 160 end   -- unlit in this mode: dim white
        local k = (p == selectedPad) and 1 or 0.25
        setPad(row * 8 + col, r * k, g * k, b * k)
    end
    for l = 1, 16 do -- velocity levels: rows 4-7, cols 4-7, level 1 bottom-left
        local row, col = 7 - math.floor((l - 1) / 4), 4 + (l - 1) % 4
        local v = math.floor(255 * l / 16)
        local k = (l == selectedLevel) and 1 or 0.5
        setPad(row * 8 + col, v * k, v * 0.4 * k, 0) -- an orange ramp
    end
    setLed(BTN.left, pairIndex > 0 and 1 or 0)
    setLed(BTN.right, (pairIndex + 1) * 2 < numBars() and 1 or 0)
end

-- Selecting a pad: pads.Tap(index 1-based, velocity) is what MPC counts as a hit (LastHitPad follows; checked on the
-- device 2026-10-24), so step entry then edits that pad. The velocity only affects how it plays: the API has no way to
-- set the step sequencer's entry velocity, and MPC's 16 LEVELS button is a toggle that proved too fragile to drive.
local function playSelectedPad(level)
    local vel = math.max(1, math.floor(127 * level / 16))
    call(mpc.controlSurface.pads.Tap, padIndex1(selectedPad), vel)
end

-- a tap on MPC's own step button `step` (1-16) of bar `bar`: now if that bar is MPC's step view, else when it gets there
local function legacyTap(bar, step)
    if bar == currentBar() then
        call(stepTap, step)
    elseif call(mpc.sequencer.IsPlaying) then                    -- MPC's step buttons only edit the bar it is on: no
        if mpc.ui and mpc.ui.ShowTUIFeedback then                -- edit queued to fire later, behind the player's back
            mpc.ui.ShowTUIFeedback("Force STEP SEQ: playing, only bar " .. (currentBar() + 1) .. " can be edited")
        end
    else
        call(mpc.sequencer.JumpToPulse, bar * BAR_TICKS)         -- stopped: go to that bar; the tap waits until
        pendingTaps[#pendingTaps + 1] = {bar, step, ticks + 2}   -- MPC's step view is there (two timer ticks)
    end
end

local function stepPadPressedLegacy(i) -- i = Force pad index 0-63 in STEP mode
    local row, col = math.floor(i / 8), i % 8
    if row < 4 then
        local bar = pairIndex * 2 + math.floor(row / 2)
        local step = (row % 2) * 8 + col + 1
        legacyTap(bar, step)
    elseif col < 4 then
        selectedPad = (7 - row) * 4 + col
        playSelectedPad(selectedLevel)
    else
        selectedLevel = (7 - row) * 4 + (col - 4) + 1
        playSelectedPad(selectedLevel)
    end
    paintStepLegacy()
end


-- ---- STEP SEQ from real note data (the library patch, spoof/stepsnap.c; FINDINGS 27) ------------------------------
-- The library reads the clip's notes whenever the script asks events.GetSize(), and answers the view the script
-- subscribes to (F0 7D 53 ...): per step of the selected pad, the velocity of its note (0 = none). The page then is the
-- real Force's (FINDINGS 23): rows 0-3 the 32 steps (an empty step the pad's colour, very dim; a set one its velocity
-- colour; the playhead green), rows 4-7 cols 0-3 the pads (selected: white), cols 4-7 the 16 velocity levels.
-- Without the library (hello not received) or off a drum track in bank A, the legacy page above is used.
local STEP_TICKS, STEP_ORIGIN = 240, 0   -- 16th note at 960 PPQ; STEP_ORIGIN: tick of step 1 of bar 1 in the event list
local DEFAULT_NOTES = {36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51} -- this kit's A01-A16 (device 2026-10-25: pads 1-3 hold 36-38)
local snap = {on = false, byCount = {}, want = 0, src = nil, hist = {}, view = "", lastReply = -100, maxEnd = 0}
local fixedLevel                          -- nil: a new step gets the velocity it was tapped with
-- Deletes always use MPC's own encoded string of the note, asked from the library when the step is tapped: the script keeps
-- no copy of MPC's notes (a remembered string goes stale after an undo, a Live III edit or a track change).
local pendingDel = {}                     -- "note:tick" -> timer tick the string was asked for
local DEL_WAIT = 8                        -- ticks (2 s) an unanswered request is kept
local lastViewSent = -100
laneSelRef = nil      -- sendLaneSel, set below
applyLanesRef = nil   -- applyLanes, set below (global: used by HandleMIDISysex and contextChanged, defined earlier)
liveScale = nil   -- {type, root, third} from the library (global: HandleMIDISysex is defined before its users)

snapOffSaid = nil     -- the "note reader off" message was shown (global, like applyLanesRef)

local function bankA()
    local ok, b = pcall(function() return mpc.controlSurface.pads.CurrentBank.value end)
    return not ok or b == nil or b == 0
end

-- drum track: the pad's note; melodic track: lane p is the chromatic note keyBase + p (no scale: not readable by scripts)
local function padNote(p)
    if not isDrumTrack() then return math.max(0, math.min(127, inScaleMode() and degreeNote(p) or keyBase + p)) end
    return bankA() and DEFAULT_NOTES[p + 1] or nil
end

-- the answer for the list MPC counts now, else the latest one (right after an edit the count has moved on, the answer not yet)
local function snapRow() return snap.byCount[snap.want] or snap.last end

-- bar pairs the page can show: those holding notes, plus one more to add to (the clip's own length is not readable)
local function snapPairs() return math.floor((snap.maxEnd or 0) / (2 * BAR_TICKS)) + 2 end

-- The page is chosen when STEP SEQ is entered and stays until it is left (a page that flips between the two while you
-- work adds notes through MPC's step buttons): the real-data page whenever the library is there and the track is a
-- drum track in pad bank A; else the old one. In the real-data page a pad bank / track it cannot do shows a dim page.
local snapMode = false
local function useSnap() return snapMode end
local function snapSupported() return padNote(selectedPad) ~= nil end

local function put7(v, n) local t = {}; for i = n, 1, -1 do t[i] = v % 128; v = math.floor(v / 128) end; return string.char(table.unpack(t)) end
local function get7(b, i, n) local v = 0; for k = 0, n - 1 do v = v * 128 + (b:byte(i + k) or 0) end; return v end

local function windowStart() return STEP_ORIGIN + pairIndex * 2 * BAR_TICKS end

local function sendView(force)
    local note = padNote(selectedPad)
    if not note then return end
    local key = note .. ":" .. windowStart()
    if not force and key == snap.view and ticks - lastViewSent < 16 then return end
    if key ~= snap.view then snap.byCount, snap.last = {}, nil end     -- a row for another view must not show
    snap.view, lastViewSent = key, ticks
    sysex(string.char(0x7D, 0x53, 0x01, note) .. put7(windowStart(), 5) .. put7(STEP_TICKS, 2) .. string.char(32, snap.last and 0 or 1))   -- 1: nothing to show, send it all
end

-- ask MPC for the list sizes: each call makes the library read the list and answer
local function pollEvents()
    local c = mpc.clipMatrix and mpc.clipMatrix.selectedClip and mpc.clipMatrix.selectedClip.events
    local q = mpc.currentSequence and mpc.currentSequence.events
    local nc = c and call(c.GetSize) or 0
    local nq = nc == 0 and q and call(q.GetSize) or 0
    if nc ~= snap.lognc or nq ~= snap.lognq then
        snap.lognc, snap.lognq = nc, nq
        print(string.format("ForceLink: events: clip %d, sequence %d (pad %d = note %s, histogram %s)", nc, nq, selectedPad,
                            tostring(padNote(selectedPad)), (function() local t = {} for n, k in pairs(snap.hist or {}) do t[#t + 1] = n .. "x" .. k end return table.concat(t, " ") end)()))
    end
    -- the sequence list only when the clip has none: every GetSize makes the library report that list
    if nc > 0 then snap.want, snap.src = nc, c
    elseif nq > 0 then snap.want, snap.src = nq, q
    else snap.want, snap.src = 0, c or q end
end

function ForceLink.HandleMIDISysex(b)
    if type(b) == "string" and b:byte(1) == 0x7D and b:byte(2) == 0x54 then return indep.heard(b:sub(3)) end   -- flsurf's seq page
    if type(b) ~= "string" or b:byte(1) ~= 0x7D or b:byte(2) ~= 0x53 then return end
    -- undo stepsnap's escaping (7E, byte ~ 0x40): MPC builds a Lua literal from the bytes, so some must not travel raw
    b = b:gsub("\x7E(.)", function(c) return string.char(c:byte() ~ 0x40) end)
    local op = b:byte(3)
    if op == 0x03 and b:byte(4) == 0 then    -- the library is loaded but not patched in (crash guard, unknown MPC build)
        snap.on = false
        if not snapOffSaid then
            snapOffSaid = true
            print("ForceLink: stepsnap is off (crash guard or unknown MPC build): STEP SEQ uses MPC's own step mode")
            if mpc.ui and mpc.ui.ShowTUIFeedback then pcall(mpc.ui.ShowTUIFeedback, "ForceLink: note reader off, see the log") end
        end
    elseif op == 0x03 then
        if not snap.on then print("ForceLink: stepsnap active (library version " .. tostring(b:byte(4)) .. ")") end
        snap.on = true
    elseif op == 0x02 then
        local count, ns = get7(b, 6, 3), b:byte(9) or 0
        local row = {}
        for i = 0, ns - 1 do row[i] = b:byte(10 + i) or 0 end
        snap.byCount[count] = row
        snap.last = row
        snap.lastReply = ticks
        snap.on = true
    elseif op == 0x05 then                       -- MPC's own encoded string of a note, asked for to delete it
        local note, tick, len = b:byte(4), get7(b, 5, 5), get7(b, 10, 3)
        local key = note .. ":" .. tick
        if pendingDel[key] and snap.src then
            pendingDel[key] = nil
            local ok, err = pcall(snap.src.DeleteEvent, b:sub(13, 12 + len))
            print(string.format("ForceLink: step - note %d at %d (MPC's string, %d chars): %s %s", note, tick, len, tostring(ok), tostring(err)))
            pollEvents()
            sendView(true)
        end
    elseif op == 0x07 then                       -- the Live III's pad-perform scale type, root note, third field
        liveScale = {type = b:byte(4), root = b:byte(5), third = b:byte(6)}
        print(string.format("ForceLink: Live III pad perform: scale type %d, root %d, third field %d", liveScale.type, liveScale.root, liveScale.third))
        if mode == "note" and noteDrum == false then text(melodicMapCommand()); heldPads = {}; paintNote() end
        if mode == "step" and applyLanesRef then applyLanesRef() end
    elseif op == 0x04 then
        local h = {}
        local nn = b:byte(4) or 0
        for i = 0, nn - 1 do h[b:byte(5 + i * 3)] = get7(b, 6 + i * 3, 2) end
        snap.hist = h
        local t = {}
        for n, k in pairs(h) do t[#t + 1] = n .. "x" .. k end
        table.sort(t)
        local line = table.concat(t, " ")             -- logged only when a list's notes change (this arrives several times a second)
        if #t > 0 and line ~= snap.logHist then snap.logHist = line; print("ForceLink: notes in the list: " .. line) end
        snap.maxEnd = get7(b, 5 + nn * 3, 5)
    end
end

local function velColour(v)           -- the real Force's step colour for a velocity 1-127 (8-bit values for setPad)
    local t = v / 127
    return (67 + 60 * t) * 2, 59 * (1 - t) * 2, 0
end

-- the dimmest the controller shows with the colour's hue as far as it survives: brightest channel at 1 of 127, channels
-- under half of it off (setPad takes 8-bit values and halves them)
local function dimmest(r, g, b)
    local m = math.max(r, g, b)
    if m <= 0 then return 2, 2, 2 end
    local function ch(c) return (c * 2 >= m) and 2 or 0 end
    return ch(r), ch(g), ch(b)
end

local function paintStepSnap()
    local row = snapRow() or {}
    local pads = mpc.controlSurface.pads
    local pr, pg, pb = padRGB(selectedPad)
    if pr + pg + pb == 0 and pads[selectedPad] then pr, pg, pb = argb(pads[selectedPad].Colour.value) end
    if pr + pg + pb == 0 then pr, pg, pb = 160, 160, 160 end
    for st = 0, 31 do
        local v = row[st] or 0
        local r, g, b
        if v > 0 then r, g, b = velColour(v)
        else r, g, b = dimmest(pr, pg, pb) end
        setPad(st, r, g, b)
    end
    for p = 0, 15 do                                                  -- pads: rows 4-7, cols 0-3
        local prow, pcol = 7 - math.floor(p / 4), p % 4
        local r, g, b = padRGB(p)
        if r + g + b == 0 and pads[p] then r, g, b = argb(pads[p].Colour.value) end
        if r + g + b == 0 then r, g, b = 160, 160, 160 end
        if p == selectedPad then r, g, b = 254, 254, 254 else r, g, b = r * 0.25, g * 0.25, b * 0.25 end
        setPad(prow * 8 + pcol, r, g, b)
    end
    for l = 1, 16 do                                                  -- levels: rows 4-7, cols 4-7
        local lrow, lcol = 7 - math.floor((l - 1) / 4), 4 + (l - 1) % 4
        local r, g, b = velColour(math.floor(127 * l / 16 + 0.5))
        if fixedLevel == l then r, g, b = 254, 254, 254 end
        setPad(lrow * 8 + lcol, r, g, b)
    end
    setLed(BTN.left, pairIndex > 0 and 1 or 0)
    setLed(BTN.right, pairIndex + 1 < snapPairs() and 1 or 0)
end

local function paintStep()
    if indep.on then return end                                       -- flsurf paints the pads
    if not snapMode then return paintStepLegacy() end
    if snapSupported() then return paintStepSnap() end
    for p = 0, 63 do setPad(p, 6, 6, 6) end                           -- not a drum track in bank A: nothing to edit here
    setLed(BTN.left, 0); setLed(BTN.right, 0)
end

-- tap on step st (0-31): add a note at that tick, or remove it
local function toggleStep(st, tapVel)
    local note, row = padNote(selectedPad), snapRow() or {}
    local tick = windowStart() + st * STEP_TICKS
    local had = (row[st] or 0) > 0
    local ev = snap.src
    if not ev then return end
    local key = note .. ":" .. tick
    if not had then
        local vel = fixedLevel and math.floor(127 * fixedLevel / 16 + 0.5) or math.max(1, tapVel or 100)
        local ok, enc = pcall(ev.CreateNoteEvent, note, tick, vel / 127, STEP_TICKS // 2, 100)
        -- success returns MPC's encoded note (a string); a number came back on a track with no clip to write into
        print(string.format("ForceLink: step %d + note %d at %d vel %d: %s %s", st, note, tick, vel, tostring(ok),
              tostring(type(enc) == "string" and #enc or enc)))
        if (not ok or type(enc) ~= "string") and mpc.ui and mpc.ui.ShowTUIFeedback then
            pcall(mpc.ui.ShowTUIFeedback, "Step not added: press STEP SEQ to make a clip")
        end
    elseif not pendingDel[key] then               -- a set step: MPC's own string from the library, deleted when it arrives
        pendingDel[key] = ticks
        sysex(string.char(0x7D, 0x53, 0x06, note) .. put7(tick, 5) .. put7(STEP_TICKS, 2))
        print(string.format("ForceLink: step %d - note %d at %d: asked MPC's string", st, note, tick))
    end
    pollEvents()
    sendView(true)
end

-- Press(index, velocity) is documented to take the velocity; Tap(index, velocity) seemed to ignore it (all 16 levels
-- sounded alike), so the pad is pressed now and released on the next timer tick
local pendingRelease = {}
local readd = {}    -- lane notes taken off the script's pad mapping while auditioned: {note, at tick}
local ourHit            -- the pad number (1-based) we last pressed ourselves, to tell the Live III's own hits apart
local ourPressTick   -- timer tick of our last press: a last-hit change soon after it is ours, not the Live III's
local echoHit, echoTick     -- the pad number our press comes back as (see HandleMIDINoteOn)
local lastHitBase = 1    -- LastHitPad counts from 1, like Tap (checked against our own presses, see followLiveHit)
local function playSelected(level)
    local vel = math.max(1 / 127, math.min(1.0, level / 16))        -- a float 0-1 (ints above 1 all sounded as 1.0)
    if not isDrumTrack() then                                -- melodic lane: flsurf sends the note to the track as a pad press would
        local note = padNote(selectedPad)
        local rm, m = nil, dev.mappings.script
        if note >= PAD0 and note < PAD0 + PADS and m.RemoveNoteToScript then     -- else the script would swallow it as a pad
            rm = note; m.RemoveNoteToScript(9, note)
            readd[#readd + 1] = {note = note, at = ticks + 3}
        end
        text(string.format("audition %d %d", note, math.max(1, math.min(127, math.floor(level * 127 / 16 + 0.5)))))
        return
    end
    local pads = mpc.controlSurface.pads
    local idx = padIndex1(selectedPad)
    ourHit, ourPressTick = idx, ticks
    echoHit, echoTick = idx - 1, ticks                 -- MPC hands our own press back to the script as a pad note
    if pads.Press and pads.Release then
        call(pads.Press, idx, vel)
        pendingRelease[#pendingRelease + 1] = idx
    else
        call(pads.Tap, idx, vel)
    end
end

-- the Live III's last hit pad (MPC pads, 1-based like Tap): the page follows it, so notes played or overdubbed there show
local lastHit
local function followLiveHit()
    if not isDrumTrack() then return end
    local lh = call(mpc.controlSurface.pads.LastHitPad)
    if type(lh) ~= "number" then return end
    if lastHit == nil then lastHit = lh; return end
    if lh ~= lastHit then
        lastHit = lh
        local ours = ourPressTick ~= nil and ticks - ourPressTick <= 3
        if ours and ourHit then                                    -- our own press shows which base LastHitPad counts from
            if lh == ourHit then lastHitBase = 1 elseif lh == ourHit - 1 then lastHitBase = 0 end
            print("ForceLink: LastHitPad counts from " .. lastHitBase .. " (we pressed " .. ourHit .. ", it says " .. lh .. ")")
        end
        if ours then ourPressTick = nil end
        ourHit = nil
        local p = lh - lastHitBase
        if not ours and p >= 0 and p <= 15 and p ~= selectedPad and snapSupported() then
            selectedPad = p
            print("ForceLink: following the Live III's pad " .. lh)
            sendView(true)
            pollEvents()
        end
    end
end

-- Lanes: on the real-data STEP SEQ page flsurf plays the 16 lane pads itself ("notemap lanes", like NOTE mode: no round
-- trip through this script, the press velocity), and copies each press on channel 16 so the lane gets selected here.
-- Melodic tracks: the lane's pitch on channel 15 reaches the track as plain MIDI. Drum tracks (and drum-patched plugins):
-- channel-15 note 36 + lane is mapped to pad bank A's pad `lane`, so MPC plays it with its own pad -> note map.
-- An older flsurf ignores the command and the pads keep coming here (stepPadPressed auditions them as before).
local LANE_PADS = {}                      -- Force pad index -> lane 0-15 (rows 4-7, cols 0-3; lane 0 bottom-left)
local LEVEL_PADS = {}                     -- Force pad index -> level 1-16 (rows 4-7, cols 4-7; level 1 bottom-left)
for lane = 0, 15 do
    LANE_PADS[(7 - lane // 4) * 8 + lane % 4] = lane
    LEVEL_PADS[(7 - lane // 4) * 8 + 4 + lane % 4] = lane + 1
end
local laneSelSent
local lanesOn, lanesDrum, lanesCmd = false, false, nil
local function clearLanes()
    local m = dev.mappings
    if lanesDrum and m.pads.RemoveNoteToVirtualPad then for l = 0, 15 do m.pads.RemoveNoteToVirtualPad(14, 36 + l) end end
    lanesDrum = false
    if lanesOn then
        text("notemap off")
        if m.script.RemoveNoteToScript then
            for i in pairs(LANE_PADS) do m.script.RemoveNoteToScript(15, PAD0 + i) end
            for i in pairs(LEVEL_PADS) do m.script.RemoveNoteToScript(15, PAD0 + i) end
        end
    end
    lanesOn, lanesCmd, laneSelSent = false, nil, nil
end
-- the lane flsurf plays from the level pads (each at its level's velocity)
local function sendLaneSel()
    if lanesOn and laneSelSent ~= selectedPad then text("notemap lanesel " .. selectedPad); laneSelSent = selectedPad end
end
local function applyLanes()
    if not (mode == "step" and snapMode and snapSupported()) then return clearLanes() end
    local m = dev.mappings
    local drum = isDrumTrack()
    local notes = {}
    for l = 0, 15 do notes[l + 1] = drum and 36 + l or padNote(l) end
    local cmd = "notemap lanes " .. table.concat(notes, " ")
    if cmd == lanesCmd and drum == lanesDrum then return end
    if lanesDrum ~= drum and lanesDrum and m.pads.RemoveNoteToVirtualPad then
        for l = 0, 15 do m.pads.RemoveNoteToVirtualPad(14, 36 + l) end
    end
    if drum then for l = 0, 15 do m.pads.AddNoteToVirtualPad(14, 36 + l, l) end end
    lanesDrum = drum
    for i in pairs(LANE_PADS) do m.script.AddNoteToScript(15, PAD0 + i) end
    for i in pairs(LEVEL_PADS) do m.script.AddNoteToScript(15, PAD0 + i) end
    text(cmd)
    lanesOn, lanesCmd, laneSelSent = true, cmd, nil
    print("ForceLink: STEP SEQ lanes played by flsurf (" .. (drum and "drum pads" or "notes") .. "): " .. cmd)
    sendLaneSel()
end
-- flsurf's copy of a lane or level press: flsurf already played it; here the lane is selected / the level toggled
local function lanePressed(i)
    local level = LEVEL_PADS[i]
    if level then
        fixedLevel = (fixedLevel ~= level) and level or nil
        selectedLevel = level
        if isDrumTrack() then ourHit, ourPressTick = selectedPad + 1, ticks; echoHit, echoTick = selectedPad, ticks end
        return paintStep()
    end
    local lane = LANE_PADS[i]
    if not lane then return end
    if isDrumTrack() then                                   -- MPC's pad hit: ours, not the Live III's
        ourHit, ourPressTick = lane + 1, ticks
        echoHit, echoTick = lane, ticks
    end
    if lane ~= selectedPad then
        selectedPad = lane
        pollEvents()
        sendView(true)
    end
    sendLaneSel()
    paintStep()
end

applyLanesRef = applyLanes
laneSelRef = sendLaneSel

local function stepPadPressed(i, vel)
    if not snapMode then return stepPadPressedLegacy(i) end
    local row, col = math.floor(i / 8), i % 8
    local rec, od = call(mpc.sequencer.IsRecording), mpc.sequencer.OverdubState and mpc.sequencer.OverdubState.value
    print(string.format("ForceLink: pad %d (row %d col %d) pressed at velocity %d; recording=%s overdub=%s playing=%s", i, row, col,
                        vel or -1, tostring(rec), tostring(od), tostring(call(mpc.sequencer.IsPlaying))))
    if not snapSupported() then
        if mpc.ui and mpc.ui.ShowTUIFeedback then mpc.ui.ShowTUIFeedback("Force STEP SEQ: drum track, pad bank A only") end
        return
    end
    if row < 4 then
        toggleStep(row * 8 + col, vel)
    elseif col < 4 then
        selectedPad = (7 - row) * 4 + col
        sendLaneSel()
        playSelected(selectedLevel)
        pollEvents()
        sendView(true)
    else
        local l = (7 - row) * 4 + (col - 4) + 1
        fixedLevel = (fixedLevel ~= l) and l or nil
        selectedLevel = l
        playSelected(l)
    end
    paintStep()
end


local lastCols
local lastMpcTrack        -- MPC's current track at the last repaint
local function paintButtons()
    -- row launch: dim when the row has clips, bright when one of them plays; stop row: dim when the track has clips
    local rowState, colHas = {}, {}
    for row = 0, 7 do
        for col = 0, 7 do
            local s = clipStatus(col, row)
            if s > 0 then
                local live = (s == 2 or s == 4) and 3 or 1
                rowState[row] = math.max(rowState[row] or 1, live)
                colHas[col] = math.max(colHas[col] or 1, live)
            end
        end
    end
    -- how many tracks exist: the clip matrix's columns (the table mpc.tracks.normalTracks has 128 entries whatever the project holds)
    local ncols = mpc.clipMatrix and mpc.clipMatrix.GetColumns and call(mpc.clipMatrix.GetColumns)
    if type(ncols) ~= "number" or ncols <= 0 then ncols = mpc.tracks and mpc.tracks.SizeNormalTracks and call(mpc.tracks.SizeNormalTracks) end
    if type(ncols) ~= "number" or ncols <= 0 then ncols = mpc.tracks and mpc.tracks.GetCount and call(mpc.tracks.GetCount) end
    if type(ncols) ~= "number" then ncols = nil end
    -- the matrix's column count has stayed at 1 after a second track was added (device 2026-11-29): the named tracks count too
    pcall(function()
        local named = 0
        while named < 128 do
            local t = mpc.tracks.normalTracks[named]
            local name = t and t.Name and t.Name.value
            if not name or name == "" then break end
            named = named + 1
        end
        if named > (ncols or 0) then ncols = named end
    end)
    if ncols ~= lastCols then lastCols = ncols; print("ForceLink: tracks (matrix columns) = " .. tostring(ncols)) end
    for i = 0, 7 do
        setLed(LAUNCH0 + i, rowState[i] or 0)
        local gi = trackOf(i)
        local cur = mpc.tracks and mpc.tracks.currentTrack and mpc.tracks.currentTrack.Index
        -- a track picked on the Live III wins over an older pick on the Force (else NOTE / STEP SEQ jumped MPC back to it)
        -- the independent STEP SEQ page keeps the Force's own track, whatever the Live III picks
        if cur and (forceTrack == nil or not indep.on and (mode ~= "matrix" or cur.value ~= lastMpcTrack)) then forceTrack = cur.value end
        if cur then lastMpcTrack = cur.value end
        local sel = forceTrack == gi
        local exists = ncols ~= nil and gi < ncols and mpc.tracks and mpc.tracks.normalTracks and mpc.tracks.normalTracks[gi] ~= nil
        local tr = exists and mpc.tracks.normalTracks[gi]
        local tcol = tr and tr.Colour and tr.Colour.value
        local tr_, tg_, tb_ = argb(tcol)
        if tr_ + tg_ + tb_ == 0 then tr_, tg_, tb_ = 120, 120, 120 end
        -- the 16 RGB buttons under the pad grid are lit like pads: 72-79 track select, 64-71 the MUTE / SOLO / ARM / STOP row
        if not exists then
            setPad(72 + i, 0, 0, 0); setPad(64 + i, 0, 0, 0)
        else
            if sel then setPad(72 + i, 255, 255, 255) else setPad(72 + i, math.floor(tr_ * 0.35), math.floor(tg_ * 0.35), math.floor(tb_ * 0.35)) end
            local r, g, b = 0, 0, 0
            if lowerMode == "mute" then
                if trk("GetMute", gi) then r, g, b = 70, 20, 0 else r, g, b = 0, 255, 60 end
            elseif lowerMode == "solo" then
                if trk("GetSolo", gi) then r, g, b = 255, 200, 0 else r, g, b = 50, 40, 0 end
            elseif lowerMode == "arm" then
                if trk("GetTrackRecordArmed", gi) then r, g, b = 255, 0, 0 else r, g, b = 60, 0, 0 end
            else
                local ch = colHas[i]
                if ch then if ch >= 3 then r, g, b = 255, 120, 0 else r, g, b = 90, 40, 0 end end
            end
            setPad(64 + i, r, g, b)
        end
    end
    -- arrows: lit where the window can move
    if aperture then
        local function can(p) return p and p.value and 1 or 0 end
        if mode == "step" then                               -- STEP SEQ: UP / DOWN = octave (melodic tracks)
            local o
            if indep.on then o = indep.isDrum() and 0 or 1 else o = padSeen.drum and 0 or 1 end
            setLed(BTN.up, o); setLed(BTN.down, o)
        else setLed(BTN.up, can(aperture.CanMoveUp)); setLed(BTN.down, can(aperture.CanMoveDown)) end
        if not indep.on then setLed(BTN.left, can(aperture.CanMoveLeft)); setLed(BTN.right, can(aperture.CanMoveRight)) end
    end
end

-- What the Force pages show is tied to MPC's current track, selected clip and sequence. When any of them changes (the Live
-- III picks another track, a project loads, ...) every cache and every queued edit for the old one is dropped, and the
-- page is asked for again: nothing from the old context may be painted or written into the new one.
local lastContext
local lastTrackLine
local armedClip          -- {col, row}: STEP SEQ entered while stopped; launched by the next PLAY (Force or Live III)
local launchSelectedClip -- defined below
local function contextKey()
    local cm = mpc.clipMatrix
    local t = mpc.tracks and mpc.tracks.currentTrack
    local ti = t and t.Index and t.Index.value
    local seq = mpc.currentSequence and mpc.currentSequence.events
    padSeen.drum = isDrumTrack()
    return table.concat({tostring(ti), tostring(cm and call(cm.GetSelectedClipColumn)), tostring(cm and call(cm.GetSelectedClipRow)),
                         tostring(seq), tostring(padSeen.drum)}, "/")
end
local function contextChanged()
    local k = contextKey()
    if k == lastContext then return false end
    local first = lastContext == nil
    lastContext = k
    if first then return false end
    print("ForceLink: MPC context changed (" .. k .. "): caches and queued edits dropped")
    -- read-only: how currentTrack.Index lines up with normalTracks and the clip columns (projects with MIDI etc. tracks)
    pcall(function()
        local t, names = mpc.tracks, {}
        for i = 0, 15 do
            local n = t.normalTracks[i] and t.normalTracks[i].Name.value
            local arm = n and t.normalTracks[i].RecArm
            if n and n ~= "" then names[#names + 1] = i .. "='" .. n .. "'" .. (arm and arm.value and " (armed)" or "") end
        end
        local line = string.format("current Index=%s '%s' column=%s | normalTracks %s", tostring(t.currentTrack.Index.value),
            tostring(t.currentTrack.Name.value), tostring(mpc.clipMatrix and call(mpc.clipMatrix.GetSelectedClipColumn)),
            table.concat(names, " "))
        if line ~= lastTrackLine then lastTrackLine = line; print("ForceLink: TRACKS " .. line) end
    end)
    snap.byCount, snap.last, snap.view, snap.hist, snap.maxEnd = {}, nil, "", {}, 0
    pendingDel, pendingTaps, stepCache, heldPads = {}, {}, {}, {}
    pairIndex = 0
    padCache = {}
    if not indep.on then armedClip = nil end                          -- the page's armed clip is not MPC's selection
    local pl = mpc.sequencer and mpc.sequencer.Playing
    if indep.on then                                                  -- the page does not follow MPC's selection
        local cur = mpc.tracks and mpc.tracks.currentTrack and mpc.tracks.currentTrack.Index
        if cur and cur.value ~= indep.cur then indep.arm() end
        return true
    end
    if mode == "step" and not (pl and pl.value) then launchSelectedClip() end   -- stopped: arm the newly selected clip instead
    if mode == "step" and snapMode then sendView(true); pollEvents() end
    if mode == "step" and applyLanesRef then applyLanesRef() end
    return true
end

local function paintAll()
    if mode == "note" then return paintNote() end
    if indep.on then return paintButtons() end                        -- the track row shows the Force's track
    if mode == "step" then return paintStep() end
    for row = 0, 7 do for col = 0, 7 do paintPad(col, row) end end
    paintButtons()
end

-- pads go to the script (MATRIX, STEP SEQ) or, renumbered 36-99 by flsurf, to the selected track as plain notes (NOTE)
local function mapPads(toNotes)
    local m = dev.mappings
    if toNotes then
        for n = 36, PAD0 + PADS - 1 do if m.script.RemoveNoteToScript then m.script.RemoveNoteToScript(9, n) end end
        mapNoteLayout(isDrumTrack())
    else
        if noteDrum then mapNoteLayout(false) end    -- removes the drum pad mappings, but also sends flsurf a melodic layout
        text("notemap off")                          -- so this comes after it, or the pads go on playing notes
        if noteDrum == false and m.script.RemoveNoteToScript then
            for n = PAD0, PAD0 + PADS - 1 do m.script.RemoveNoteToScript(15, n) end
        end
        noteDrum = nil
        for n = PAD0, PAD0 + PADS - 1 do m.script.AddNoteToScript(9, n) end
    end
end

-- Like the Force: STEP SEQ on an empty clip slot makes a clip there
local function ensureClip()
    local cm = mpc.clipMatrix
    if not cm or not cm.GetSelectedClipColumn or not cm.CreateClip then return end
    local col, row = call(cm.GetSelectedClipColumn), call(cm.GetSelectedClipRow)
    if type(col) ~= "number" or type(row) ~= "number" or col < 0 or row < 0 then return end
    if call(cm.HasClip, col, row) then return end
    local ok = call(cm.CreateClip, col, row)
    print(string.format("ForceLink: no clip at %d,%d: CreateClip -> %s", col, row, tostring(ok)))
    if ok ~= false then call(cm.SelectClip, col, row) end
end

-- Like the Force: entering STEP SEQ while MPC plays launches the clip being edited (MPC's own launch, so it follows the
-- launch quantise). Stopped, the clip is armed instead: the next PLAY (the Force's or the Live III's) launches it.
-- A clip already playing or queued is left alone.
local function clipLaunchable(cm, col, row)
    return type(col) == "number" and type(row) == "number" and col >= 0 and row >= 0 and call(cm.HasClip, col, row)
       and not call(cm.ClipIsPlaying, col, row) and not call(cm.ClipIsRecording, col, row) and call(cm.ClipIsStopped, col, row)
end
launchSelectedClip = function()
    local cm = mpc.clipMatrix
    if popupOpen() or not cm or not cm.TriggerClip or not cm.GetSelectedClipColumn then return end
    local col, row = call(cm.GetSelectedClipColumn), call(cm.GetSelectedClipRow)
    if not clipLaunchable(cm, col, row) then return end
    local pl = mpc.sequencer and mpc.sequencer.Playing
    if not (pl and pl.value) then
        armedClip = {col, row}
        print(string.format("ForceLink: STEP SEQ arms clip %d,%d for the next PLAY", col, row))
        if mpc.ui and mpc.ui.ShowTUIFeedback then mpc.ui.ShowTUIFeedback("Force STEP SEQ: clip armed, starts with PLAY") end
        return
    end
    local ok, err = pcall(cm.TriggerClip, col, row)
    print(string.format("ForceLink: STEP SEQ launches clip %d,%d: %s %s", col, row, tostring(ok), tostring(err)))
end
-- PLAY with a clip armed: launch it (MPC starts the transport with it). Returns true when it did.
local function launchArmed(why)
    local a = armedClip
    armedClip = nil
    local cm = mpc.clipMatrix
    if popupOpen() or not (a and cm and cm.TriggerClip and mode == "step" and clipLaunchable(cm, a[1], a[2])) then return false end
    local ok, err = pcall(cm.TriggerClip, a[1], a[2])
    print(string.format("ForceLink: PLAY (%s) launches armed clip %d,%d: %s %s", why, a[1], a[2], tostring(ok), tostring(err)))
    return ok
end

local function setMode(newMode)
    if newMode == mode then return end
    if mode == "step" then clearLanes() end                       -- before NOTE's own notemap command
    if indep.on then indep.leave() end
    if newMode == "step" and forceTrack == nil then
        local cur = mpc.tracks and mpc.tracks.currentTrack and mpc.tracks.currentTrack.Index
        forceTrack = cur and cur.value
    end
    local own = newMode == "step" and indep.avail and forceTrack ~= nil     -- the Force's own track: MPC stays where it is
    if (newMode == "note") ~= (mode == "note") then mapPads(newMode == "note") end
    mode = newMode
    armedClip = nil
    if mode ~= "matrix" and not own then selectInMpc(forceTrack); followArm(forceTrack) end           -- these pages play / edit MPC's current track
    if mode == "step" and not own then ensureClip(); launchSelectedClip() end
    snapMode = false
    if own then
        indep.enter()
    elseif mode == "step" and snap.on and snapSupported() then
        snapMode = true
        -- the real-data page needs MPC in a pad mode, not its own step mode (there its pads are step buttons and
        -- its pad lights step lights): leave the mode alone, and start the conversation with the library
        snap.lastReply = ticks
        sendView(true)
        pollEvents()
        applyLanes()
    elseif mode == "step" and mpc.engineMode and mpc.engineMode.RequestModeChange then
        -- MPC's step sequencer only takes taps in its own mode: ask for it (name not documented; first that works)
        local cm = mpc.engineMode.CurrentMode
        for _, name in ipairs({"Step Sequencer", "Step Seq", "StepSequencer", "Step Sequence"}) do
            pcall(mpc.engineMode.RequestModeChange, name)
            if cm and tostring(cm.value):lower():find("step") then break end
        end
        print("ForceLink: step mode request -> CurrentMode " .. tostring(cm and cm.value))
    end
    led(BTN.matrix, mode == "matrix" and 3 or 1)
    led(BTN.note, mode == "note" and 3 or 1)
    led(BTN.step, mode == "step" and 3 or 1)
    padCache = {}
    paintAll()
end

local function listenGrid()
    if not clipProps then return end
    for col = 0, 7 do
        for row = 0, 7 do
            local p = clipProps[col] and clipProps[col][row]
            if p then
                p.Colour:listen(function() paintPad(col, row) end, deviceName)
                p.State:listen(function() paintPad(col, row); indep.slot(col, row) end, deviceName)
            end
        end
    end
end

-- Q-links: MPC has 16 in 4 banks of 4 (the Live III shows one bank on its 4 knobs). The Force shows 2 pages of 8,
-- independent of the Live III: page 1 = banks 1 + 2 (knobs 1-4, 5-8), page 2 = banks 3 + 4; KNOBS toggles.
local forcePage = 0
-- MPC numbers its 16 Q-links column-major from the right: the script's index 12-15 are MPC's Q-links 1-4, 8-11 are
-- 5-8, 4-7 are 9-12 and 0-3 are 13-16. The Force's knobs show them in that order: page 1 = Q-links 1-8, page 2 = 9-16.
local function knobBank(k) return forcePage * 2 + (k >= 4 and 1 or 0) end
local function knobQ(k) return 4 * (3 - knobBank(k)) + k % 4 end
local function knobOf(i) for k = 0, 7 do if knobQ(k) == i then return k end end end
local qlinkHeld = false -- SHIFT + KNOBS holds the MPC's Q-LINK button until KNOBS is released

-- MPC Q-link index, drawn on the Force OLED of its knob as the real Force draws it (FINDINGS 20, 24): idle, the name
-- and a bar; while the knob is touched (and half a second after), the value in the large font and a thin bar. Pan-like
-- values ("C", "12L", "5R") get a bar from the centre.
local touched, valueUntil = {}, {}   -- per Force knob 0-7
local function isPan(v) return v == "C" or (v and v:match("^%d+[LR]$") ~= nil) end

local function showQLink(i)
    local k = knobOf(i)
    if not k then return end
    local q = mpc.controlSurface.qlinks[i]
    if not q then return end
    local name = q.TargetName.value
    local value = q.ValueString.value or ""
    local ok, pos = pcall(q.GetPosition)
    if not ok or type(pos) ~= "number" then pos = -1 end
    local bi = isPan(value) and 1 or 0
    if not name or name == "" then
        text(string.format("qname %d Q-LINK %d|-1|0", k + 1, knobBank(k) * 4 + k % 4 + 1)) -- no target: MPC's Q-link number
    elseif touched[k] or (valueUntil[k] or -1) >= ticks then
        text(string.format("qval %d %s|%d|%d", k + 1, value, math.floor(pos), bi))
    else
        text(string.format("qname %d %s|%d|%d", k + 1, name, math.floor(pos), bi))
    end
end

-- Force knob touch (notes 0x53-0x5A): value view while touched, half a second after release
local function knobTouch(k, down)
    touched[k] = down or nil
    if not down then valueUntil[k] = ticks + 2 end
    showQLink(knobQ(k))
end

local function bindKnobs()
    local m = dev.mappings.controlSurface.qlinks
    local n = mpc.controlSurface.qlinks.GetNumQLinks()
    for k = 0, 7 do
        if m.RemoveInfiniteCCToQLink then m.RemoveInfiniteCCToQLink(0, 0x10 + k) end
        -- MPC's own relative Q-link handling (as for a real Force); flsurf caps each step at 1
        if knobQ(k) < n then m.AddInfiniteCCToQLink(0, 0x10 + k, knobQ(k)) end
        if knobQ(k) < n then showQLink(knobQ(k)) end
    end
end

local function listenQLinks()
    local n = math.min(16, mpc.controlSurface.qlinks.GetNumQLinks())
    for i = 0, n - 1 do
        local q = mpc.controlSurface.qlinks[i]
        q.TargetName:listen(function() showQLink(i) end, deviceName)
        q.ValueString:listen(function()
            showQLink(i)
        end, deviceName)
    end
    bindKnobs()
end

-- SHIFT + STEP SEQ: the selected plugin track is a drum track / a melodic one, whatever MPC's pads report
local function toggleDrum()
    if indep.on then return indep.toggleDrum() end
    local ok, name, kind = pcall(function() local t = mpc.tracks.currentTrack; return tostring(t.Name.value), tostring(t.Type.value) end)
    if not (ok and kind:lower():find("plugin")) then return end
    local drum = not isDrumTrack()
    padSeen.set[name] = drum
    print("ForceLink: plugin track '" .. name .. "' set by hand: " .. (drum and "drum" or "melodic"))
    if mpc.ui and mpc.ui.ShowTUIFeedback then mpc.ui.ShowTUIFeedback("Force: " .. name .. " = " .. (drum and "drum pads" or "melodic")) end
end

-- Octave on melodic tracks, as on the real Force: SHIFT + lower-row button 7 = down, 8 = up (NOTE and STEP SEQ share it)
local function octave(up)
    local drum
    if indep.on then drum = indep.isDrum() else drum = isDrumTrack() end
    if drum or (mode ~= "note" and mode ~= "step") then return false end
    local nb = keyBase + (up and 12 or -12)
    if nb < 0 or nb + 7 + 35 > 127 then return true end
    keyBase = nb
    heldPads = {}
    if indep.on then indep.send()
    elseif mode == "note" then text(melodicMapCommand()); paintNote()
    else
        if snap.on then sendView(true); pollEvents() end
        applyLanes()
        padCache = {}
        paintAll()
    end
    if mpc.ui and mpc.ui.ShowTUIFeedback then
        mpc.ui.ShowTUIFeedback("Force " .. (mode == "note" and "NOTE" or "STEP SEQ") .. ": octave " .. (math.floor(keyBase / 12) - 2))
    end
    return true
end

local function move(dir)
    if mode == "step" then                                   -- STEP SEQ: LEFT / RIGHT page through bar pairs
        if dir == "up" or dir == "down" then octave(dir == "up"); return end
        if indep.on then text("seq page " .. (dir == "left" and -1 or 1)); return end
        if dir == "left" and pairIndex > 0 then pairIndex = pairIndex - 1 end
        local limit = useSnap() and snapPairs() or math.ceil(numBars() / 2)
        if dir == "right" and pairIndex + 1 < limit then pairIndex = pairIndex + 1 end
        if snap.on then sendView(true) end
        padCache = {}
        paintAll()
        return
    end
    if mode == "note" and noteDrum == false and (dir == "up" or dir == "down") then   -- melodic NOTE: octave
        local nb = keyBase + (dir == "up" and 12 or -12)
        if nb >= 0 and nb + 7 + 35 <= 127 then
            keyBase = nb
            heldPads = {}
            text(melodicMapCommand())
            paintNote()
            if mpc.ui and mpc.ui.ShowTUIFeedback then mpc.ui.ShowTUIFeedback("Force NOTE: octave " .. (math.floor(keyBase / 12) - 2)) end
        end
        return
    end
    if not aperture then return end
    local n = shift and 8 or 1
    local fn = ({up = "MoveUp", down = "MoveDown", left = "MoveLeft", right = "MoveRight"})[dir]
    local ok, err = pcall(aperture[fn], n)
    print(string.format("ForceLink: %s(%d) %s origin %s,%s", fn, n, ok and "ok" or ("failed: " .. tostring(err)),
                        tostring(aperture.GetOriginX and aperture.GetOriginX()), tostring(aperture.GetOriginY and aperture.GetOriginY())))
    padCache = {}
    paintAll()
end


-- SHIFT + NOTE: walk what the script can reach, log every name that could hold the scale / root / pad layout
local function probeScale()
    local seen, hits, visited = {}, {}, 0
    local function walk(v, path, depth)
        if depth > 4 or visited > 4000 then return end
        local ty = type(v)
        if ty ~= "table" and ty ~= "userdata" then return end
        if seen[v] then return end
        seen[v] = true; visited = visited + 1
        local mt = ty == "userdata" and getmetatable(v) or nil
        local src = ty == "table" and v or (mt and type(mt.__index) == "table" and mt.__index) or nil
        if not src then return end
        for k, x in pairs(src) do
            local name = tostring(k)
            local p = path .. "." .. name
            if name:lower():find("scale") or name:lower():find("root") or name:lower():find("key") or name:lower():find("base")
               or name:lower():find("chrom") or name:lower():find("perform") or name:lower():find("layout") then
                local val = ""
                if type(x) ~= "function" and type(x) ~= "table" then val = " = " .. tostring(x) end
                if type(x) == "table" or type(x) == "userdata" then
                    local ok, vv = pcall(function() return x.value end)
                    if ok and vv ~= nil then val = " .value = " .. tostring(vv) end
                end
                hits[#hits + 1] = p .. " (" .. type(x) .. ")" .. val
            end
            walk(x, p, depth + 1)
        end
    end
    for _, nm in ipairs({"padPerform", "keyboardControl"}) do      -- found by the first run; dump them whole
        local o = mpc.controlSurface[nm]
        local src = type(o) == "table" and o or (getmetatable(o) and getmetatable(o).__index)
        if type(src) == "table" then
            for k, x in pairs(src) do
                local val = ""
                if type(x) ~= "function" then local ok, vv = pcall(function() return x.value end); val = ok and vv ~= nil and (" .value = " .. tostring(vv)) or (" = " .. tostring(x)) end
                print("ForceLink: probeScale " .. nm .. "." .. tostring(k) .. " (" .. type(x) .. ")" .. val)
            end
        else print("ForceLink: probeScale " .. nm .. " is " .. type(o)) end
    end
    walk(mpc, "mpc", 0)
    print("ForceLink: probeScale visited " .. visited .. " objects, " .. #hits .. " hits")
    for i = 1, math.min(#hits, 80) do print("ForceLink: probeScale " .. hits[i]) end
end

local sceneJob            -- {row, at}: scene duplicate, CopyRow one tick after InsertRows

local function duplicateClip(gc, gr)          -- SHIFT + COPY + pad: copy into the next empty slot below, same track
    local cm = mpc.clipMatrix
    if not (cm.HasClip and cm.CopyClip and call(cm.HasClip, gc, gr)) then return tui("Duplicate: no clip there") end
    local rows = cm.GetRows and call(cm.GetRows)
    for r = gr + 1, (type(rows) == "number" and rows or gr + 64) - 1 do
        if call(cm.HasClip, gc, r) == false then
            local ok, err = pcall(cm.CopyClip, gc, gr, gc, r)
            print("ForceLink: duplicate clip " .. gc .. "," .. gr .. " -> row " .. r .. ": " .. tostring(ok) .. " " .. tostring(err))
            return tui(ok and "Clip duplicated" or "Duplicate failed")
        end
    end
    tui("Duplicate: no empty slot below")
end

local function duplicateScene(row)            -- COPY + row launch: a new row below with a copy of this one
    local cm = mpc.clipMatrix
    if sceneJob or not (cm and cm.InsertRows and cm.CopyRow) then return end
    local _, gr = globalPos(0, row)
    local ok, err = pcall(cm.InsertRows, gr + 1, 1)
    print("ForceLink: duplicate scene " .. gr .. ": InsertRows " .. tostring(ok) .. " " .. tostring(err))
    if ok then sceneJob = {row = gr, at = ticks + 1} else tui("Duplicate scene failed") end
end

local function retrospectiveRecord()          -- the MPC's own SHIFT + REC (Preferences: Retrospective Record)
    local cs = mpc.controlSurface
    if not (cs and cs.shift and cs.record) then return end
    pcall(cs.shift.Hold)
    local ok = pcall(cs.record.Press)
    if cs.record.Release then pcall(cs.record.Release) end
    pcall(cs.shift.Release)
    print("ForceLink: retrospective record (SHIFT + REC): " .. tostring(ok))
end

local function toggleAutomation()             -- SHIFT + CLIP: automation Read <-> Write
    local p = mpc.project and mpc.project.GlobalAutomationFilterType
    if not p then return end
    local ok = pcall(function() p.value = p.value == "Read" and "Write" or "Read" end)
    tui(ok and ("Automation: " .. tostring(p.value)) or "Automation: not available")
end

local ALLOWED_IN_POPUP = {[BTN.shift] = true, [BTN.play] = true, [BTN.stop] = true}

function ForceLink.HandleMIDINoteOn(channel, note, velocity)
    if channel == 0 and note >= 0x53 and note <= 0x5A then return knobTouch(note - 0x53, velocity > 0) end
    if not (channel == 0 and ALLOWED_IN_POPUP[note]) and popupOpen() then
        if velocity > 0 then print("ForceLink: a dialog is open on the MPC: press ignored") end
        return
    end
    if channel == 15 and note >= PAD0 and note < PAD0 + PADS and mode == "step" then   -- STEP SEQ lanes: flsurf's copy
        if velocity > 0 and lanesOn then lanePressed(note - PAD0) end
        return
    end
    if channel == 15 and note >= PAD0 and note < PAD0 + PADS then        -- melodic NOTE: flsurf's copy of a press
        heldPads[note - PAD0] = velocity > 0 or nil
        if mode == "note" then paintNote() end
        return
    end
    if channel == 9 and note >= PAD0 and note < PAD0 + PADS then
        local i = note - PAD0
        if mode == "step" then
            local echo = echoTick ~= nil and ticks - echoTick <= 2 and (i == echoHit or i == echoHit + 1)
            print(string.format("ForceLink: ch9 note %d (pad %d) velocity %d%s", note, i, velocity, echo and " [echo of our press, ignored]" or ""))
            if velocity > 0 and not echo then stepPadPressed(i, velocity) end
        elseif aperture and mode == "matrix" and velocity > 0 and (heldBtn[0x26] or heldBtn[0x7A]) and mpc.clipMatrix then
            local gc, gr = globalPos(i % 8, math.floor(i / 8))
            local cm = mpc.clipMatrix
            if heldBtn[0x7A] and shift and not heldBtn[0x26] then
                duplicateClip(gc, gr)
            elseif heldBtn[0x26] then
                local ok, err = pcall(cm.DeleteClip, gc, gr)
                print("ForceLink: DeleteClip(" .. gc .. "," .. gr .. ") -> " .. tostring(ok) .. " " .. tostring(err))
                tui(ok and "Clip deleted" or "Delete failed")
            elseif not copySrc then
                if cm.HasClip and pcall(cm.HasClip, gc, gr) and cm.HasClip(gc, gr) then
                    copySrc = {gc, gr}
                    tui("Copy: tap a slot")
                else tui("Copy: no clip there") end
            else
                local ok, err = pcall(cm.CopyClip, copySrc[1], copySrc[2], gc, gr)
                print("ForceLink: CopyClip(" .. copySrc[1] .. "," .. copySrc[2] .. " -> " .. gc .. "," .. gr .. ") -> " .. tostring(ok) .. " " .. tostring(err))
                tui(ok and "Clip copied" or "Copy failed")
            end
        elseif aperture then
            -- select and launch, as Akai's own scripts do: STEP SEQ (and MPC's edit views) then follow the clip just launched
            if aperture.SelectClip then pcall(aperture.SelectClip, i % 8, math.floor(i / 8)) end
            aperture.TriggerClip(i % 8, math.floor(i / 8))
        end
    elseif channel == 0 then
        if note == BTN.shift then
            shift = true
            pass(note, true)
            local fq = dev.mappings.controlSurface.qlinks            -- SHIFT = fine adjust on the Q-link knobs
            if fq and fq.SetQLinkFineAdjust then pcall(fq.SetQLinkFineAdjust, true) end
        elseif note == BTN.matrix then setMode("matrix")
        elseif note == BTN.note and shift then probeScale()
        elseif note == BTN.note then setMode("note")
        elseif note == BTN.step and shift then toggleDrum()
        elseif note == BTN.step and indep.on then indep.again()
        elseif note == BTN.step and mode == "step" then       -- STEP SEQ again: a clip for the track now selected
            ensureClip(); launchSelectedClip()
            if snapMode then sendView(true); pollEvents() end
            padCache = {}; paintAll()
        elseif note == BTN.step then setMode("step")
        elseif note == BTN.knobs then
            if not shift then
                forcePage = 1 - forcePage                     -- KNOBS: Q-link page 1 (banks 1-2) <-> 2 (banks 3-4)
                bindKnobs()
            else
                -- SHIFT + KNOBS: try to open the MPC's Q-link mode menu (its Q-LINK button held); result logged
                local q = mpc.controlSurface.qlink
                local ok, err = false, "no qlink button"
                if q and q.Hold then ok, err = pcall(q.Hold) end
                qlinkHeld = ok
                print("ForceLink: qlink Hold " .. tostring(ok) .. " " .. tostring(err))
            end
        elseif note == BTN.play then
            local pl = mpc.sequencer.Playing
            if (pl and pl.value) or not launchArmed("Force") then mpc.sequencer.TogglePlay() end
        elseif note == BTN.rec and shift then retrospectiveRecord()
        elseif note == BTN.rec then mpc.sequencer.Record()
        elseif note == BTN.stop then call(mpc.sequencer.Stop)
        elseif note == BTN.stopAll then if mpc.clipMatrix then call(mpc.clipMatrix.StopAllClips) end
        elseif note == BTN.undo then                          -- UNDO; SHIFT + UNDO = redo
            local cm = mpc.commandManager
            if cm then call(shift and cm.Redo or cm.Undo) end
        elseif note == 0x09 and shift then toggleAutomation()
        elseif note == BTN.tap and shift then                 -- SHIFT + TAP TEMPO: metronome on/off
            local sq = mpc.sequencer
            if sq.SetMetronomeEnabled and sq.MetronomeEnabled then call(sq.SetMetronomeEnabled, not sq.MetronomeEnabled.value) end
        elseif note == BTN.up then move("up") elseif note == BTN.down then move("down")
        elseif note == BTN.left then move("left") elseif note == BTN.right then move("right")
        elseif note >= LAUNCH0 and note < LAUNCH0 + 8 then
            if heldBtn[0x7A] then duplicateScene(note - LAUNCH0)
            elseif aperture then aperture.TriggerRow(note - LAUNCH0) end
        elseif note >= TRACKSEL0 and note < TRACKSEL0 + 8 then
            if indep.on then return indep.pick(trackOf(note - TRACKSEL0)) end
            forceTrack = trackOf(note - TRACKSEL0)
            if aperture then
                aperture.SelectTrack(note - TRACKSEL0)
                if mode ~= "matrix" then followArm(forceTrack) end     -- NOTE / STEP SEQ play and edit this track
            end
        elseif note >= TRACKARM0 and note < TRACKARM0 + 8 then
            local c = note - TRACKARM0
            if shift and c >= 6 then print("ForceLink: SHIFT + lower button " .. (c + 1) .. (isDrumTrack() and ": drum track, no octave" or ": octave")) end
            if not (shift and c >= 6 and octave(c == 7)) then lowerPress(c) end
        else pass(note, true)
        end
    end
end

function ForceLink.HandleMIDINoteOff(channel, note, velocity)
    if channel == 0 and note >= 0x53 and note <= 0x5A then return knobTouch(note - 0x53, false) end
    if channel == 15 and note >= PAD0 and note < PAD0 + PADS then
        heldPads[note - PAD0] = nil
        if mode == "note" then paintNote() end
        return
    end
    if channel == 0 and note == BTN.shift then
        shift = false
        pass(note, false)
        local fq = dev.mappings.controlSurface.qlinks
        if fq and fq.SetQLinkFineAdjust then pcall(fq.SetQLinkFineAdjust, false) end
    end
    if channel == 0 and note ~= BTN.shift and PASS[note] then pass(note, false) end
    if channel == 0 and note == BTN.knobs and qlinkHeld then
        local q = mpc.controlSurface.qlink
        if q and q.Release then pcall(q.Release) end
        qlinkHeld = false
    end
end

function ForceLink.HandleMIDICC(channel, cc, value) end


local function recLed()      -- REC bright while recording or overdubbing; UNDO / STOP / STOP ALL / KNOBS dim
    local rs, od = mpc.sequencer.RecordState, mpc.sequencer.OverdubState
    local on = (rs and rs.value) or (od and od.value)
    setLed(BTN.rec, on and 3 or 1)
    for _, b in ipairs({BTN.undo, BTN.stop, BTN.stopAll}) do setLed(b, 1) end
    for n in pairs(PASS) do setLed(n, heldBtn[n] and 3 or 1) end
    for n, name in pairs(PASS) do if LOWER[name] then setLed(n, (LOWER[name] == lowerMode or heldBtn[n]) and 3 or 1) end end
    local me = mpc.sequencer.MetronomeEnabled
    setLed(BTN.tap, ((me and me.value) or heldBtn[BTN.tap]) and 3 or 1)
    setLed(BTN.knobs, forcePage == 1 and 3 or 1)                 -- KNOBS: dim on Q-link page 1, bright on page 2
end

-- Once a second, one clip slot: its State property must agree with the matrix's HasClip. Three disagreements in a row = the
-- enum differs on this build: fall back to the matrix functions (and say so in the log).
local verifyIdx, verifyBad = 0, 0
local function checkStateOne()
    if not useState or not clipProps then return end
    local col, row = verifyIdx % 8, verifyIdx // 8
    verifyIdx = (verifyIdx + 1) % 64
    local st, m = stateOf(col, row), mpc.clipMatrix
    if not (st and m and m.HasClip) then return end
    local gc, gr = globalPos(col, row)
    local ok, has = pcall(m.HasClip, gc, gr)
    if not ok or type(has) ~= "boolean" then return end
    local says = st >= 2 and st <= 11
    if says == has then verifyBad = 0; return end
    verifyBad = verifyBad + 1
    print(string.format("ForceLink: clip %d,%d State=%s (%s) but HasClip=%s (%d)", col, row, tostring(st), stateName(st), tostring(has), verifyBad))
    if verifyBad >= 3 then
        useState = false
        print("ForceLink: the clip State enum does not match HasClip on this build: back to the matrix functions")
        padCache = {}
        paintAll()
    end
end

-- ---- independent STEP SEQ -------------------------------------------------------------------------------------------
-- flsurf (on the Live III) shows and edits the clip of the Force's track through the Clip Bridge: it owns the 64 pads
-- while the page is on. Here: which track, its colour, the lane notes, drum / melodic, whether lane pads may sound, and
-- the buttons. MPC's own selection is never moved from this page.
local function trackProp(col, name)
    local ok, v = pcall(function() return mpc.tracks.normalTracks[col][name].value end)
    if ok then return v end
end
function indep.isDrum()
    local name = tostring(trackProp(forceTrack, "Name") or "")
    if padSeen.set[name] ~= nil then return padSeen.set[name] end
    local kind = tostring(trackProp(forceTrack, "Type") or ""):lower()
    return kind:find("drum") ~= nil or indep.drum[forceTrack] == true
end
-- lane pads play through MPC only when what they play would reach the Force's track: it is the one armed track, or
-- nothing is armed and MPC's current track is it
local function canAudition()
    local armed, mine = 0, false
    for n = 0, 127 do
        local name = trackProp(n, "Name")
        if not name or name == "" then break end
        if trackProp(n, "RecArm") then armed = armed + 1; if n == forceTrack then mine = true end end
    end
    if armed > 0 then return armed == 1 and mine end
    local cur = mpc.tracks.currentTrack and mpc.tracks.currentTrack.Index
    return cur ~= nil and cur.value == forceTrack
end
local function once(key, cmd, again)
    if again or indep.sent[key] ~= cmd then indep.sent[key] = cmd; text(cmd) end
end
local function drumPads(on)                    -- drum audition: channel-15 note 36 + lane plays MPC's pad `lane`
    if on == (indep.pads or false) then return end
    local m = dev.mappings.pads
    for l = 0, 15 do
        if on then m.AddNoteToVirtualPad(14, 36 + l, l)
        elseif m.RemoveNoteToVirtualPad then m.RemoveNoteToVirtualPad(14, 36 + l) end
    end
    indep.pads = on
end
-- the lane pads as NOTE mode colours them: melodic, the root notes in the track colour and the others dim white; drum,
-- the pad colours (readable for MPC's current track only: remembered by track name; else the drum patch's red)
function indep.colours(drum, tr, tg, tb)
    local name = tostring(trackProp(forceTrack, "Name") or "")
    local cur = mpc.tracks.currentTrack and mpc.tracks.currentTrack.Index
    local here = cur ~= nil and cur.value == forceTrack
    local plugin = tostring(trackProp(forceTrack, "Type") or ""):lower():find("plugin") ~= nil
    indep.padCols = indep.padCols or {}
    local seen = indep.padCols[name] or {}
    indep.padCols[name] = seen
    local out = {}
    for l = 0, 15 do
        local r, g, b = 50, 50, 50
        if drum then
            if here then
                local pr, pg, pb = padRGB(l)
                if pr + pg + pb > 0 then seen[l] = {pr, pg, pb} end
            end
            if seen[l] then r, g, b = seen[l][1], seen[l][2], seen[l][3]
            elseif plugin then r, g, b = 254, 0, 0
            else r, g, b = tr, tg, tb end
        else
            local n = inScaleMode() and degreeNote(l) or keyBase + l
            if n % 12 == rootClass() then r, g, b = tr, tg, tb end
        end
        out[l + 1] = string.format("%02x%02x%02x", r, g, b)
    end
    return "seq colours " .. table.concat(out, " ")
end
-- when the Live III is on the page's track too, the single record arm goes to it (the lane pads play the armed track).
-- Only as the page or either selection changes, so an arm set by hand afterwards stays; another track: left alone.
function indep.arm()
    local cur = mpc.tracks.currentTrack and mpc.tracks.currentTrack.Index
    indep.cur = cur and cur.value
    if indep.cur == forceTrack then followArm(forceTrack) end
end
function indep.send(again)
    if not indep.on then return end
    local r, g, b = argb(trackProp(forceTrack, "Colour"))
    if r + g + b == 0 then r, g, b = 160, 160, 160 end
    once("show", string.format("seq show %d %d %d %d %d", forceTrack, indep.pref, r // 2, g // 2, b // 2), again)
    local notes = {}
    for l = 0, 15 do notes[l + 1] = math.max(0, math.min(127, inScaleMode() and degreeNote(l) or keyBase + l)) end
    once("lanes", "seq lanes " .. table.concat(notes, " "), again)
    local hand = padSeen.set[tostring(trackProp(forceTrack, "Name") or "")]
    once("kind", "seq kind " .. (hand == nil and "auto" or hand and "drum" or "melodic"), again)
    local drum = indep.isDrum()
    once("colours", indep.colours(drum, r, g, b), again)
    local audible = canAudition()
    drumPads(audible and drum)
    once("audition", "seq audition " .. (audible and 1 or 0), again)
end
-- the clip row asked for first: the row selected in MPC (mpc.clipMatrix and the bridge number rows alike: 0 is the
-- sequence, clips are 1 up)
local function preferredRow()
    local cm = mpc.clipMatrix
    local row = cm and cm.GetSelectedClipRow and call(cm.GetSelectedClipRow)
    return type(row) == "number" and row >= 1 and row or 1
end
-- as STEP SEQ always has: an empty slot selected in MPC on the page's track gets a new clip, launched (or armed for the
-- next PLAY when stopped). Returns true when it made one.
function indep.newClip()
    local cm = mpc.clipMatrix
    if popupOpen() or not (cm and cm.GetSelectedClipColumn and cm.CreateClip and cm.HasClip) then return false end
    local col, row = call(cm.GetSelectedClipColumn), call(cm.GetSelectedClipRow)
    if col ~= forceTrack or type(row) ~= "number" or row < 1 or call(cm.HasClip, col, row) then return false end
    ensureClip()
    if not call(cm.HasClip, col, row) then return false end
    launchSelectedClip()
    return true
end
-- STEP SEQ pressed on the page: a new clip for a selected empty slot, else start the shown one
function indep.again()
    if not indep.newClip() then return indep.launch() end
    indep.pref, indep.row = preferredRow(), nil
    indep.send()
end
function indep.enter()
    indep.on, indep.sent, indep.row = true, {}, nil
    indep.newClip()
    indep.pref = preferredRow()
    indep.arm()
    indep.send()
    print("ForceLink: independent STEP SEQ on track " .. forceTrack)
end
function indep.leave()
    indep.on, indep.tapCol = false, nil
    text("seq off")
    drumPads(false)
    padCache = {}
end
local DOUBLE_MS = 400
local function nowMs()
    local ok, t = pcall(function() return dev.timer.Now() end)
    return ok and type(t) == "number" and t or ticks * 250
end
-- a track button on the page: one press moves only the Force; a second press of it right after selects the track on the
-- Live III too (the record arm then follows, indep.arm)
function indep.pick(col)
    local name = col and trackProp(col, "Name")
    if not name or name == "" then return end
    local now = nowMs()
    local double = col == indep.tapCol and now - indep.tapAt <= DOUBLE_MS
    indep.tapCol, indep.tapAt = not double and col or nil, now
    if double then return selectInMpc(col) end
    forceTrack, indep.sent, indep.row = col, {}, nil
    indep.arm()
    indep.send()
    paintAll()
end
-- the page's clip started (STEP SEQ pressed again, or the first note made it): MPC's own launch, only while playing
function indep.launch()
    local cm, pl = mpc.clipMatrix, mpc.sequencer and mpc.sequencer.Playing
    local row = indep.row                                   -- row 0 is the sequence: never launched from here
    if popupOpen() or not (pl and pl.value and cm and cm.TriggerClip and row and row >= 1) then return end
    if not clipLaunchable(cm, forceTrack, row) then return end
    local ok, err = pcall(cm.TriggerClip, forceTrack, row)
    print(string.format("ForceLink: independent STEP SEQ launches clip %d,%d: %s %s", forceTrack, row, tostring(ok), tostring(err)))
end
function indep.toggleDrum()
    local name = tostring(trackProp(forceTrack, "Name") or "")
    if name == "" then return end
    local drum = not indep.isDrum()
    padSeen.set[name] = drum
    print("ForceLink: track '" .. name .. "' set by hand: " .. (drum and "drum" or "melodic"))
    tui("Force: " .. name .. " = " .. (drum and "drum pads" or "melodic"))
    indep.send()
end
-- The playhead. Scripts cannot read a clip's own position, so it is counted from the sequence's playhead since the clip
-- was seen to start, on that beat; a clip not seen starting is taken to be in step with the sequence.
indep.starts, indep.waiting = {}, {}
function indep.pos()                          -- the playhead, carried on over the sequence's loop
    local sq = mpc.sequencer
    local p = sq.PlayheadPosition and call(sq.PlayheadPosition)
    if type(p) ~= "number" then return nil end
    if indep.last and p < indep.last then
        local len = (call(sq.GetEndOrLoop) or 0) - (call(sq.GetLoopStart) or 0)
        indep.loops = (indep.loops or 0) + (len > 0 and len or indep.last)
    end
    indep.last = p
    return math.floor(p + (indep.loops or 0))
end
function indep.running()
    local pl = mpc.sequencer and mpc.sequencer.Playing
    if pl and pl.value then return true end
    indep.starts, indep.waiting, indep.last, indep.loops = {}, {}, nil, nil   -- the next PLAY starts everything together
    return false
end
function indep.saw(col, row, playing)
    local key = col .. "," .. row
    if not playing then
        indep.waiting[key], indep.starts[key] = true, nil
    elseif indep.waiting[key] then
        local p = indep.pos()
        if p then
            indep.waiting[key], indep.starts[key] = nil, math.floor((p + 120) / 960) * 960
            print(string.format("ForceLink: clip %s started on tick %d", key, indep.starts[key]))
        end
    end
end
function indep.slot(col, row)                 -- a clip of the matrix window changed state (global rows, as TriggerClip)
    if not indep.running() then return end
    local s, gc, gr = stateOf(col, row), globalPos(col, row)
    if s and gc and gr then indep.saw(gc, gr, s == 4 or s == 5 or (s >= 7 and s <= 11)) end
end
function indep.clock()
    local running = indep.running()
    local p = running and indep.pos()
    if not indep.on then return end
    local cm, row = mpc.clipMatrix, indep.row
    local playing = p and row and row >= 1 and cm and cm.ClipIsPlaying and call(cm.ClipIsPlaying, forceTrack, row) == true
    if running and row and row >= 1 then indep.saw(forceTrack, row, playing) end
    if not playing then return once("clock", "seq clock -1 0") end
    local bpm = call(mpc.sequencer.GetBPM) or 120
    local t = math.max(0, indep.pos() - (indep.starts[forceTrack .. "," .. row] or 0))
    indep.sent.clock = nil
    text(string.format("seq clock %d %d", t, math.floor(bpm * 100 + 0.5)))
end
-- flsurf's lines (plain text: no byte MPC cannot pass to a script, FINDINGS 36)
function indep.heard(line)
    local what, a, b = line:match("^(%a+) (%d+) ?(%d*)$")
    a, b = tonumber(a), tonumber(b)
    if what == "avail" then
        if indep.avail ~= (a == 1) then print("ForceLink: Clip Bridge " .. (a == 1 and "available" or "not available")) end
        indep.avail = a == 1
        if indep.on then
            if indep.avail then indep.sent = {}; indep.send() else setMode("matrix"); tui("Clip Bridge gone: STEP SEQ closed") end
        end
    elseif what == "drum" and b then
        indep.drum[a] = b == 1
        if indep.on then indep.send() end
    elseif (what == "row" or what == "made") and b and indep.on and a == forceTrack then
        indep.row = b
        if what == "made" then indep.launch() end
    end
end

function ForceLink.HandleTimer()
    blinkOn = not blinkOn
    ticks = ticks + 1
    if ticks % 4 == 0 then pcall(checkStateOne) end
    if sceneJob and ticks >= sceneJob.at then
        local job = sceneJob
        sceneJob = nil
        if not popupOpen() then
            local ok, err = pcall(mpc.clipMatrix.CopyRow, job.row, job.row + 1)
            print("ForceLink: duplicate scene " .. job.row .. ": CopyRow " .. tostring(ok) .. " " .. tostring(err))
            tui(ok and "Scene duplicated" or "Duplicate scene failed")
        end
    end
    for i = #readd, 1, -1 do
        if ticks >= readd[i].at then
            if mode == "step" then dev.mappings.script.AddNoteToScript(9, readd[i].note) end
            table.remove(readd, i)
        end
    end
    for i = #pendingRelease, 1, -1 do
        call(mpc.controlSurface.pads.Release, pendingRelease[i])
        table.remove(pendingRelease, i)
    end
    contextChanged()
    if indep.on then indep.send(ticks % 16 == 0) elseif not indep.avail and ticks % 20 == 2 then text("seq hello") end
    indep.clock()
    for key, at in pairs(pendingDel) do                -- the library never answered: drop it, the next tap asks again
        if ticks - at > DEL_WAIT then pendingDel[key] = nil; print("ForceLink: no string for " .. key .. ", delete dropped") end
    end
    if snap.on then
        if mode == "note" and ticks % 4 == 0 then pollEvents() end       -- each poll lets the library look at the scale
        if mode == "step" and snapMode then
            followLiveHit()
            if laneSelRef then laneSelRef() end         -- the lane followed a Live III hit: the level pads play it now
            sendView(false)
            pollEvents()
        end
    elseif ticks % 16 == 0 then
        sendView(true)               -- the library's hello at MPC's start may have come before we listened: ask again
    end
    if aperture and not clipProps then
        -- window position, by whichever getter this firmware has (reported once in the log)
        for _, n in ipairs({"GetOriginX", "GetColumn", "GetX"}) do
            if aperture[n] then local ok, v = pcall(aperture[n]); if ok and type(v) == "number" then originCol = v; break end end
        end
        for _, n in ipairs({"GetOriginY", "GetRow", "GetY"}) do
            if aperture[n] then local ok, v = pcall(aperture[n]); if ok and type(v) == "number" then originRow = v; break end end
        end
    end
    if ticks % 8 == 0 then padCache = {}; ledCache = {} end -- resend everything every 2 s (the link may have reconnected)
    for k = 0, 7 do                                   -- value view ended: back to the name
        if valueUntil[k] and valueUntil[k] < ticks and not touched[k] then valueUntil[k] = nil; showQLink(knobQ(k)) end
    end
    if ticks % 16 == 0 then for k = 0, 7 do showQLink(knobQ(k)) end end -- and the OLEDs every 4 s
    recLed()
    paintAll()
end

-- one-time report of what the script found, to MPC's log (journalctl -u acvs) and screen
local function report()
    local parts = {"aperture=" .. tostring(aperture), "clipProps=" .. tostring(clipProps),
                   "dev.clipMatrixAperture=" .. tostring(dev.clipMatrixAperture),
                   "mpc.clipMatrix=" .. tostring(mpc.clipMatrix)}
    if mpc.clipMatrix then
        for k, v in pairs(mpc.clipMatrix) do parts[#parts + 1] = "clipMatrix." .. tostring(k) .. "=" .. type(v) end
    end
    if aperture then
        local names = {}
        for k, v in pairs(aperture) do names[#names + 1] = tostring(k) .. "=" .. type(v) end
        table.sort(names)
        parts[#parts + 1] = "aperture{" .. table.concat(names, ",") .. "}"
    end
    for name, obj in pairs({stepSequencer = stepSeq, padMappings = dev.mappings.pads, scriptMappings = dev.mappings.script}) do
        if obj then
            local names = {}
            for k, v in pairs(obj) do names[#names + 1] = tostring(k) .. "=" .. type(v) end
            table.sort(names)
            parts[#parts + 1] = name .. "{" .. table.concat(names, ",") .. "}"
        end
    end
    parts[#parts + 1] = "stepTap=" .. tostring(stepTap ~= nil) .. " stepBright=" .. tostring(stepBright ~= nil)
    -- member lists for the next steps (Q-link modes, per-quadrant colours, 32-step page), one log line each
    local function members(name, obj)
        if type(obj) ~= "table" then print("ForceLink: members " .. name .. " = " .. type(obj)); return end
        local names = {}
        for k, v in pairs(obj) do names[#names + 1] = tostring(k) .. "=" .. type(v) end
        table.sort(names)
        print("ForceLink: members " .. name .. " {" .. table.concat(names, ",") .. "}")
    end
    local cs = mpc.controlSurface
    members("mpc", mpc)
    members("controlSurface", cs)
    members("pads", cs.pads)
    members("pads[0]", cs.pads and cs.pads[0])
    members("qlinks", cs.qlinks)
    members("qlinks[0]", cs.qlinks and cs.qlinks[0])
    members("stepSequencerControl", mpc.stepSequencerControl)
    members("currentSequence", mpc.currentSequence)
    members("selectedClip", mpc.clipMatrix and mpc.clipMatrix.selectedClip)
    members("tracks.currentTrack", mpc.tracks and mpc.tracks.currentTrack)
    members("currentSequence.events", mpc.currentSequence and mpc.currentSequence.events)
    members("selectedClip.events", mpc.clipMatrix and mpc.clipMatrix.selectedClip and mpc.clipMatrix.selectedClip.events)
    members("force", mpc.force)
    members("tracks", mpc.tracks)
    members("tracks[0]", mpc.tracks and mpc.tracks[0])
    members("tracks[1]", mpc.tracks and mpc.tracks[1])
    members("engineMode", mpc.engineMode)
    members("project", mpc.project)
    members("aperture.trackProperties", aperture and aperture.trackProperties)
    for _, n in ipairs({"copy", "mute", "solo", "arp", "undo", "play", "record"}) do members("cs." .. n, cs[n]) end
    for _, n in ipairs({"undo", "copy", "delete", "arp", "mute", "solo", "recArm", "clipStop", "select", "launch", "assignA", "tap", "matrix", "pads"}) do
        members("force." .. n, mpc.force and mpc.force[n])
    end
    members("controlSurface.qlink", cs.qlink)
    members("sequencer", mpc.sequencer)
    members("currentInstrument", mpc.tracks and mpc.tracks.currentTrack and mpc.tracks.currentTrack.currentInstrument)
    for p = 0, 3 do
        local ok, hex = pcall(cs.pads.LightRGBColor, p)
        print("ForceLink: pads.LightRGBColor(" .. p .. ") = " .. tostring(ok) .. " " .. tostring(hex))
    end
    -- how existing events are read: size, then whatever indexing gives
    local ev = mpc.currentSequence and mpc.currentSequence.events
    if ev then
        local ok, n = pcall(ev.GetSize)
        print("ForceLink: currentSequence.events.GetSize() = " .. tostring(ok) .. " " .. tostring(n))
        for _, i in ipairs({0, 1}) do
            local e = ev[i]
            print("ForceLink: events[" .. i .. "] = " .. type(e) .. " " .. tostring(e))
            if type(e) == "table" then members("events[" .. i .. "]", e) end
        end
    end
    local okp, pos = pcall(mpc.sequencer.PlayheadPosition)
    print("ForceLink: PlayheadPosition() = " .. tostring(okp) .. " " .. tostring(pos))
    for _, where in ipairs({"buttons", "button"}) do
        local b = cs[where]
        if type(b) == "table" then
            members("controlSurface." .. where, b)
            if b.GetButtons then
                local ok, list = pcall(b.GetButtons)
                local names = {}
                if ok and type(list) == "table" then for _, v in pairs(list) do names[#names + 1] = tostring(v) end end
                print("ForceLink: button names " .. table.concat(names, ","))
            end
        end
    end
    if mpc.clipMatrix and mpc.clipMatrix.Help then
        local ok, h = pcall(mpc.clipMatrix.Help)
        if ok and h then print("ForceLink: clipMatrix.Help " .. tostring(h)) end
    end
    if aperture and aperture.Help then
        local ok, h = pcall(aperture.Help)
        if ok and h then print("ForceLink: aperture.Help " .. tostring(h)) end
    end
    local p = clipProps and clipProps[0] and clipProps[0][0]
    if p then parts[#parts + 1] = "clip00 colour=" .. tostring(p.Colour.value) .. " state=" .. tostring(p.State.value) end
    print("ForceLink: " .. table.concat(parts, " "))
end

local loaded
function ForceLink.OnLoad()
    if loaded then                      -- MPC can call OnLoad again for the same device: register once, just repaint
        print("ForceLink: OnLoad again, repainting only")
        padCache, ledCache = {}, {}
        return paintAll()
    end
    loaded = true
    -- flsurf is a separate program and keeps its "pads are notes" setting across an MPC restart: a script that starts in MATRIX
    -- must not inherit NOTE / STEP SEQ's (the Force's pads then played the current track as plain notes)
    text("notemap off")
    text("seq off")
    if dev.mappings.script.SetHandleSysex then dev.mappings.script.SetHandleSysex(true) end      -- stepsnap's answers
    -- the step sequencer object and its tap / brightness functions (names checked at run time, logged by report())
    stepSeq = mpc.controlSurface.stepSequencer
    if stepSeq then
        for _, n in ipairs({"Tap", "Press", "PressButton", "TapButton"}) do
            if type(stepSeq[n]) == "function" then stepTap = stepSeq[n]; break end
        end
        for _, n in ipairs({"LightBrightness", "Brightness", "LightLevel"}) do
            if type(stepSeq[n]) == "function" then stepBright = stepSeq[n]; break end
        end
    end
    -- the per-device aperture: where exactly it lives is checked here and reported on the MPC screen
    aperture = dev.clipMatrixAperture or (mpc.clipMatrix and mpc.clipMatrix.clipMatrixAperture)
    -- 3.10.0.49: the per-device clip, scene and track properties hang off the aperture itself
    clipProps = (aperture and aperture.clipProperties) or dev.clipProperties or
                (mpc.clipMatrix and mpc.clipMatrix.clipProperties)
    mpc.ui.ShowTUIFeedback("ForceLink: aperture " .. (aperture and "ok" or "MISSING") ..
                           ", clips " .. (clipProps and "ok" or "MISSING"))
    if aperture then
        aperture.SetColumns(8)
        aperture.SetRows(8)
        aperture.SetLabel("Force")
        if aperture.SetFollowsTUI then pcall(aperture.SetFollowsTUI, false) end -- our own window, not the screen's
        aperture.Show()
    end
    for n = PAD0, PAD0 + PADS - 1 do dev.mappings.script.AddNoteToScript(9, n) end
    -- every button note and the encoder go to the script, so nothing but NOTE-mode pads reaches the track as MIDI
    for n = 0, 127 do dev.mappings.script.AddNoteToScript(0, n) end
    dev.mappings.script.AddCCToScript(0, 0x64)
    for i = 0, 7 do
        dev.mappings.script.AddNoteToScript(0, LAUNCH0 + i)
        dev.mappings.script.AddNoteToScript(0, TRACKSEL0 + i)
        dev.mappings.script.AddNoteToScript(0, TRACKARM0 + i)
    end
    listenGrid()
    listenQLinks()
    led(BTN.play, mpc.sequencer.Playing.value and 3 or 1)
    mpc.sequencer.Playing:listen(function(p)
        led(BTN.play, p and 3 or 1)
        if p and armedClip then launchArmed("Live III") end    -- PLAY on the Live III: the armed clip joins in
    end, deviceName)
    led(BTN.matrix, 3); led(BTN.note, 1); led(BTN.step, 1)
    -- REC lit while recording (bright) or overdubbing; UNDO / STOP / STOP ALL dim
    for _, n in ipairs({"RecordState", "OverdubState"}) do
        local p = mpc.sequencer[n]
        if p and p.listen then pcall(p.listen, p, recLed, deviceName) end
    end
    local em = mpc.engineMode and mpc.engineMode.CurrentMode
    if em and em.listen then pcall(em.listen, em, function(v) print("ForceLink: engine mode -> " .. tostring(v)) end, deviceName) end
    recLed()
    paintAll()
    report()
    dev.timer.Start(250)
end

function ForceLink.OnUnload()
    loaded = false
    dev.timer.Stop()
    mpc.sequencer.Playing:stopListening(deviceName)
    for _, n in ipairs({"RecordState", "OverdubState"}) do
        local p = mpc.sequencer[n]
        if p and p.stopListening then pcall(p.stopListening, p, deviceName) end
    end
    for row = 0, 7 do for col = 0, 7 do
        sysex(string.char(0x47, 0x7F, 0x40, 0x65, 0x00, 0x04, row * 8 + col, 0, 0, 0))
    end end
    if aperture then aperture.Hide() end
end
