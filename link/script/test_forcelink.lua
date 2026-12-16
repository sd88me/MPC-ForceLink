-- Offline test of ForceLink.lua against a mock of the MPC 3.10 scripting API (lua5.4 test_forcelink.lua).
-- The mock only models what the script uses; names and places follow Akai's MPC SDK api-reference.md (MPC 3.11),
-- which agree with MPC 3.10.0.49's registered API strings.
local sent, calls = {}, {}
local function prop(v)
    local p = {value = v, fns = {}}
    function p:listen(fn, owner) self.fns[#self.fns + 1] = fn end
    function p:stopListening(owner) self.fns = {} end
    function p:set(x) self.value = x; for _, f in ipairs(self.fns) do f(x) end end
    return p
end

local clips = {}
for c = 0, 7 do
    clips[c] = {}
    for r = 0, 7 do clips[c][r] = {Colour = prop(0), State = prop(1)} end   -- 1 = Empty
end
clips[0][1] = {Colour = prop(0xFFFF0000), State = prop(2)}        -- red clip, Ready (stopped)

local aperture = {}
for _, f in ipairs({"SetColumns", "SetRows", "SetLabel", "Show", "Hide", "TriggerClip", "TriggerRow", "SelectClip",
                    "StopClipsOnTrack", "SelectTrack", "MoveUp", "MoveDown", "MoveLeft", "MoveRight"}) do
    aperture[f] = function(...) calls[#calls + 1] = f .. " " .. table.concat({...}, ",") end
end

local qlinks = {GetNumQLinks = function() return 8 end}
qlinks.GetNumQLinks = function() return 16 end
local twists = {}
for i = 0, 15 do qlinks[i] = {TargetName = prop("Q" .. i), ValueString = prop(tostring(i)), GetPosition = function() return i * 8 end,
                              SetPosition = function(p) twists[#twists + 1] = i .. "=" .. p end} end

local padmap = {}
local mpcPads = {}
for i = 0, 15 do mpcPads[i] = {Colour = prop(0)} end
mpcPads[0] = {Colour = prop(0xFF00FF00)}                         -- MPC pad 1 green
local stepTaps = {}
local stepSequencer = {
    LightRGBColour = function(i) return i == 1 and "FF0000" or "000000" end,
    LightBrightness = function(i) return 1.0 end,
    Tap = function(i) stepTaps[#stepTaps + 1] = i end,
}

ForceLink = {
    midiOut = {
        SendMIDISysex = function(b, port) sent[#sent + 1] = b end,
        SendMIDICC = function(ch, cc, v, port) sent[#sent + 1] = string.format("CC %d %d", cc, v) end,
    },
    mappings = {
        script = {AddNoteToScript = function(ch, n) if ch == 15 then padmap["c16:" .. n] = true else padmap[n] = "script" end end, AddCCToScript = function(ch, cc) calls[#calls + 1] = "cc " .. cc end,
                  RemoveNoteToScript = function(ch, n) if ch == 15 then padmap["c16:" .. n] = nil else padmap[n] = nil end end},
        pads = {AddNoteToMpcPadQuadrant = function(ch, n, pad, q) padmap[n] = "quad " .. pad .. "/" .. q end,
                RemoveNoteToMpcPadQuadrant = function(ch, n) padmap[n] = nil end,
                RemoveNoteToMpcPad = function() end},
        controlSurface = {qlinks = {AddInfiniteCCToQLink = function(ch, cc, q) calls[#calls + 1] = "qlink " .. cc .. "->" .. q end,
                                   RemoveInfiniteCCToQLink = function() end}},
    },
    timer = {Start = function() end, Stop = function() end},
    clipMatrixAperture = aperture,
}
aperture.ToGlobalColumn = function(c) return c end
aperture.clipProperties = clips            -- <dev>.clipMatrixAperture.clipProperties[column][row]
aperture.ToGlobalRow = function(r) return r end
aperture.CanMoveUp, aperture.CanMoveDown = prop(false), prop(true)
aperture.CanMoveLeft, aperture.CanMoveRight = prop(false), prop(false)
createdClips = {}
local function colour(c, r) return clips[c] and clips[c][r] and clips[c][r].Colour.value or 0 end
mpc = {
    clipMatrix = {
        HasClip = function(c, r) return colour(c, r) ~= 0 end,
        GetClipColour = colour,
        ClipIsPlaying = function(c, r) return clips[c][r].State.value == 4 end,
        ClipIsRecording = function() return false end,
        ClipIsStopped = function(c, r) return clips[c][r].State.value == 2 end,
        DeleteClip = function(c, r) calls[#calls + 1] = "DeleteClip " .. c .. "," .. r end,
        CreateClip = function(c, r) createdClips[#createdClips + 1] = c .. "," .. r; return true end,
        CopyClip = function(a, b, c, d) calls[#calls + 1] = "CopyClip " .. a .. "," .. b .. "," .. c .. "," .. d end,
    },
    controlSurface = {qlinks = qlinks, pads = mpcPads, stepSequencer = stepSequencer},
    sequencer = {Playing = prop(false), TogglePlay = function() calls[#calls + 1] = "TogglePlay" end,
                 Record = function() calls[#calls + 1] = "Record" end},
    ui = {ShowTUIFeedback = function(t) calls[#calls + 1] = "TUI " .. t end},
    force = {copy = {Press = function() calls[#calls + 1] = "force.copy Press" end, Release = function() end},
             delete = {Press = function() calls[#calls + 1] = "force.delete Press" end, Release = function() end}},
}

dofile("ForceLink.lua")
local fails = 0
local function check(name, ok) print(string.format("%-44s %s", name, ok and "ok" or "FAIL")); if not ok then fails = fails + 1 end end
local function has(list, pat) for _, v in ipairs(list) do if v:find(pat, 1, true) then return true end end return false end
local function padMsg(idx, r, g, b) return string.char(0x47, 0x7F, 0x40, 0x65, 0x00, 0x04, idx, r, g, b) end

ForceLink.OnLoad()
check("OnLoad tells flsurf notemap off", has(sent, string.char(0x7D, 0x46) .. "notemap off"))
check("aperture found and set to 8x8", has(calls, "TUI ForceLink: aperture ok, clips ok") and has(calls, "SetColumns 8"))
check("stopped clip painted dim red (row 1 col 0)", has(sent, padMsg(8, 19, 0, 0)))
check("row launch 2 dim (row has a clip), 1 off", has(sent, "CC 57 1") and has(sent, "CC 56 0"))
check("arrows: only DOWN lit", has(sent, "CC 113 1") and has(sent, "CC 112 0"))
check("empty slot painted off", has(sent, padMsg(9, 0, 0, 0)))
check("page 1: knobs 1-8 = MPC Q-links 1-8 (script 12-15, 8-11)", has(calls, "qlink 16->12") and has(calls, "qlink 19->15")
      and has(calls, "qlink 20->8") and has(calls, "qlink 23->11"))
check("OLED 1 shows the Live III's knob 1 of bank 1 (Q-link 12)", has(sent, string.char(0x7D, 0x46) .. "qname 1 Q12|96|0"))

sent, calls = {}, {}
ForceLink.HandleMIDINoteOn(9, 54 + 8, 127)            -- pad row 1 col 0
check("pad press triggers clip (0,1)", has(calls, "TriggerClip 0,1"))
check("pad press selects the clip before launching it", has(calls, "SelectClip 0,1"))
sent, calls = {}, {}
ForceLink.HandleMIDINoteOn(0, 0x26, 127); ForceLink.HandleMIDINoteOn(9, 54 + 8, 127); ForceLink.HandleMIDINoteOff(0, 0x26, 0)
check("DELETE + pad deletes the clip, no launch", has(calls, "DeleteClip 0,1") and not has(calls, "TriggerClip"))
sent, calls = {}, {}
ForceLink.HandleMIDINoteOn(0, 0x7A, 127)
ForceLink.HandleMIDINoteOn(9, 54 + 9, 127)            -- empty slot: no source
check("COPY + empty slot: no source", has(calls, "TUI Copy: no clip there") and not has(calls, "CopyClip"))
ForceLink.HandleMIDINoteOn(9, 54 + 8, 127)            -- clip (0,1): source
ForceLink.HandleMIDINoteOn(9, 54 + 16 + 3, 127)       -- slot (3,2)
ForceLink.HandleMIDINoteOn(9, 54 + 16 + 4, 127)       -- slot (4,2): source stays
check("COPY: source then two targets", has(calls, "CopyClip 0,1,3,2") and has(calls, "CopyClip 0,1,4,2") and not has(calls, "TriggerClip"))
ForceLink.HandleMIDINoteOff(0, 0x7A, 0)
sent, calls = {}, {}
ForceLink.HandleMIDINoteOn(9, 54 + 8, 127)
check("after COPY released: pad launches again", has(calls, "TriggerClip 0,1") and not has(calls, "CopyClip"))
sent, calls = {}, {}
sent, calls = {}, {}
ForceLink.HandleMIDINoteOn(0, 56 + 2, 127)            -- row launch 3
check("row launch 3 triggers row 2", has(calls, "TriggerRow 2"))
ForceLink.HandleMIDINoteOn(0, 0x31, 127); ForceLink.HandleMIDINoteOn(0, 0x71, 127); ForceLink.HandleMIDINoteOff(0, 0x31, 0)
check("SHIFT + DOWN moves the window by 8", has(calls, "MoveDown 8"))
ForceLink.HandleMIDINoteOn(0, 0x52, 127)
check("PLAY toggles play", has(calls, "TogglePlay"))
mpc.sequencer.Playing:set(true)
check("PLAY LED lit while playing", has(sent, "CC 82 3"))

sent = {}
clips[0][1].State:set(4)                               -- Playing
check("playing clip bright red", has(sent, padMsg(8, 102, 0, 0)))
qlinks[14].ValueString:set("50%")                      -- knob 3 (MPC Q-link 3)
check("Q-link value change redraws OLED 3 (name view)", has(sent, string.char(0x7D, 0x46) .. "qname 3 Q14|112|0"))
-- touching a Force knob shows the value view; pan values get a centre bar; half a second after release, the name
sent = {}
ForceLink.HandleMIDINoteOn(0, 0x53, 127)
check("touch knob 1: value view", has(sent, string.char(0x7D, 0x46) .. "qval 1 12|96|0"))
qlinks[12].ValueString:set("12L")
check("pan value: centre bar", has(sent, string.char(0x7D, 0x46) .. "qval 1 12L|96|1"))
ForceLink.HandleMIDINoteOff(0, 0x53, 0); sent = {}
ForceLink.HandleTimer(); ForceLink.HandleTimer(); ForceLink.HandleTimer()
check("released: back to the name view", has(sent, string.char(0x7D, 0x46) .. "qname 1 Q12|96|1"))
qlinks[12].ValueString:set("12")
-- a Live III knob turning does not move the Force's page (no following)
calls = {}
qlinks[3].ValueString:set("9.7"); ForceLink.HandleTimer()
check("Live III changes leave the Force's Q-link mapping alone", not has(calls, "qlink "))

-- NOTE mode on a melodic track (the real Force's layout, FINDINGS 21): rows a 4th apart from C (48) bottom-left
sent, calls = {}, {}
ForceLink.HandleMIDINoteOn(0, 0x04, 127)
check("NOTE: flsurf keys layout from 48", has(sent, string.char(0x7D, 0x46) .. "notemap keys 48"))
check("NOTE: NOTE LED lit, MATRIX dim", has(sent, "CC 4 3") and has(sent, "CC 3 1"))
check("NOTE: pad notes go to the track, their ch 16 copies to the script", padmap[54] == nil and padmap[54 + 56] == nil
      and padmap["c16:110"] and padmap["c16:54"])
check("NOTE: root C bottom-left in the track colour, C# dim white", has(sent, padMsg(56, 102, 5, 102)) and has(sent, padMsg(57, 25, 25, 25)))
-- C one row up is col 7 (48 + 5 + 7 = 60): also a root
check("NOTE: next C at row 6 col 7", has(sent, padMsg(55, 102, 5, 102)))
sent = {}
ForceLink.HandleMIDINoteOn(15, 110, 100)                -- press bottom-left (C 48)
check("press: the pad bright green, other Cs dim green", has(sent, padMsg(56, 0, 127, 0)) and has(sent, padMsg(55, 0, 42, 17)))
ForceLink.HandleMIDINoteOff(15, 110, 0)
check("release: back to the root colour", has(sent, padMsg(56, 102, 5, 102)))
sent = {}; ForceLink.HandleMIDINoteOn(0, 0x70, 127)    -- UP: octave up
check("UP in melodic NOTE: octave up (keys 60)", has(sent, string.char(0x7D, 0x46) .. "notemap keys 60"))
ForceLink.HandleMIDINoteOn(0, 0x71, 127)               -- DOWN: back

-- NOTE on a drum track: the real Force's 2x2 bank layout (A bottom-left, B bottom-right, C top-left, D top-right)
local vpad = {}
local vpad15 = {}                                   -- channel 15 (index 14): the STEP SEQ drum lanes
ForceLink.mappings.pads.AddNoteToVirtualPad = function(ch, n, p) if ch == 14 then vpad15[n] = p else vpad[n] = p end end
ForceLink.mappings.pads.RemoveNoteToVirtualPad = function(ch, n) if ch == 14 then vpad15[n] = nil else vpad[n] = nil end end
mpcPads.LightRGBColor = function(i) return i == 1 and "00FF00" or i == 17 and "FF0000" or "000000" end
mpc.tracks = {currentTrack = {Type = prop("Drum")}}
sent = {}
ForceLink.HandleTimer()
check("NOTE drum: corners map to banks A/B/C/D", vpad[36] == 0 and vpad[39] == 3 and vpad[40] == 16 and vpad[68] == 32
      and vpad[72] == 48 and vpad[99] == 63 and vpad[45] == 5)
check("NOTE drum: bank A pad 1 = virtual pad 1 (green), bank B pad 1 = virtual pad 17 (red)", has(sent, padMsg(60, 127, 0, 0))
      and has(sent, padMsg(56, 0, 127, 0)) and has(sent, string.char(0x7D, 0x46) .. "notemap on"))
mpc.tracks.currentTrack.Type:set("Keygroup")
ForceLink.HandleTimer()
check("NOTE keygroup: drum pad mapping removed", next(vpad) == nil)

-- STEP SEQ mode: pads back to the script, row 0 shows steps, tap taps
sent = {}
ForceLink.HandleMIDINoteOn(0, 0x75, 127)
check("STEP: pads mapped back to the script", padmap[54] == "script" and padmap[54 + 56] == "script")
check("STEP: flsurf note layout switched off", has(sent, string.char(0x7D, 0x46) .. "notemap off"))
check("STEP: step 1 red on pad 0, step 2 off", has(sent, padMsg(0, 127, 0, 0)) and has(sent, padMsg(1, 0, 0, 0)))
ForceLink.HandleMIDINoteOn(9, 54 + 9, 127)            -- pad 9 = step 10
check("STEP: pad tap taps step 10", stepTaps[#stepTaps] == 10)
local jumps, padHits = {}, {}
mpc.sequencer.JumpToPulse = function(p) jumps[#jumps + 1] = p end
mpc.sequencer.IsPlaying = function() return false end
mpc.controlSurface.pads.Press = function(i, v) padHits[#padHits + 1] = i .. "@" .. math.floor(v * 127 + 0.5) end   -- velocity 0-1
mpc.controlSurface.pads.Release = function() end
ForceLink.HandleMIDINoteOn(9, 54 + 16 + 2, 127)            -- row 2 col 2: bar B (bar 1) step 3, stopped
check("STEP: bar B tap while stopped jumps to bar 2 (tap waits for it)", jumps[#jumps] == 3840 and stepTaps[#stepTaps] ~= 3)
mpc.sequencer.IsPlaying = function() return true end
mpc.sequencer.PlayheadPosition = function() return 0 end
local nTaps, nJumps = #stepTaps, #jumps
calls = {}
for _ = 1, 8 do ForceLink.HandleTimer() end                 -- the stopped-case tap may fire; then a tap while playing
nTaps = #stepTaps
ForceLink.HandleMIDINoteOn(9, 54 + 16 + 5, 127)            -- bar B step 6 while bar A plays
for _ = 1, 8 do ForceLink.HandleTimer() end
check("STEP: bar B tap while playing is refused with a message, not queued for later",
      #stepTaps == nTaps and #jumps == nJumps and has(calls, "TUI Force STEP SEQ: playing, only bar 1 can be edited"))
mpc.sequencer.IsPlaying = function() return false end
ForceLink.HandleMIDINoteOn(9, 54 + 7 * 8 + 1, 127)         -- bottom row col 1: MPC pad 2
check("STEP: pad select plays pad 2 (1-based) at level 16", padHits[#padHits] == "2@127")
ForceLink.HandleMIDINoteOn(9, 54 + 7 * 8 + 4, 127)         -- bottom row col 4: level 1
check("STEP: velocity level 1 plays the selected pad softly", padHits[#padHits] == "2@8")   -- 1/16 of full velocity
ForceLink.HandleMIDINoteOn(0, 0x03, 127)
check("MATRIX again: clip pad repainted", has(sent, padMsg(8, 102, 0, 0)))

-- STEP SEQ from real note data (the library patch, stepsnap): mock the library's side of the conversation
-- clip creation, the Live III's last hit pad, Press / Release
local selCol, selRow, createdClips, selectedClips = 5, 5, {}, {}
mpc.clipMatrix.GetSelectedClipColumn = function() return selCol end
mpc.clipMatrix.GetSelectedClipRow = function() return selRow end
mpc.clipMatrix.CreateClip = function(c, r) createdClips[#createdClips + 1] = c .. "," .. r; return true end
mpc.clipMatrix.SelectClip = function(c, r) selectedClips[#selectedClips + 1] = c .. "," .. r end
local liveHit, presses, releases = 1, {}, {}
mpc.controlSurface.pads.LastHitPad = function() return liveHit end
mpc.controlSurface.pads.Press = function(i, v) presses[#presses + 1] = i .. "@" .. v end
mpc.controlSurface.pads.Release = function(i) releases[#releases + 1] = i end
local modeReq = 0
mpc.engineMode = {CurrentMode = prop("Grid View"), RequestModeChange = function() modeReq = modeReq + 1 end}
local evN, evcalls = 5, {}
local function mkEvents()
    return {GetSize = function() return evN end,
            CreateNoteEvent = function(note, tick, vel, len, prob)
                evcalls[#evcalls + 1] = string.format("create %d %d %.3f %d %d", note, tick, vel, len, prob)
                return "ENC" .. note .. ":" .. tick
            end,
            DeleteEvent = function(e) evcalls[#evcalls + 1] = "delete " .. e end}
end
mpc.clipMatrix.selectedClip = {events = mkEvents()}
mpc.currentSequence = {events = {GetSize = function() return 0 end}}
mpc.tracks.currentTrack.Type:set("Drum")
local function reply(count, vels)
    local v = {}
    for i = 1, 32 do v[i] = vels[i - 1] or 0 end
    ForceLink.HandleMIDISysex(string.char(0x7D, 0x53, 0x02, 0, 1, math.floor(count / 16384), math.floor(count / 128) % 128, count % 128, 32,
                                          table.unpack(v)))
end
ForceLink.HandleMIDINoteOn(0, 0x75, 127)                        -- STEP SEQ
check("stepsnap: before the library is there, STEP SEQ asks MPC for its step mode (legacy)", modeReq > 0)
modeReq = 0
ForceLink.HandleMIDINoteOn(9, 54 + 7 * 8 + 0, 100)              -- select pad 1 (bottom-left) on the legacy page
sent = {}
for _ = 1, 16 do ForceLink.HandleTimer() end
check("stepsnap: without hello a view (note 36 = pad A01, start 0, 240 ticks, 32 steps) is sent every 4 s",
      has(sent, string.char(0x7D, 0x53, 0x01, 36, 0, 0, 0, 0, 0, 1, 112, 32)))
ForceLink.HandleMIDISysex(string.char(0x7D, 0x53, 0x03, 1))      -- the library says hello
ForceLink.HandleMIDINoteOn(0, 0x03, 127)                        -- MATRIX
ForceLink.HandleMIDINoteOn(0, 0x75, 127)                        -- and STEP SEQ again: now the real-data page is chosen
ForceLink.HandleTimer()
reply(5, {[0] = 100, [9] = 127})
sent = {}
ForceLink.HandleTimer()
check("stepsnap: step 1 shows its velocity colour (100), step 10 full red (127)", has(sent, padMsg(0, 114, 12, 0)) and has(sent, padMsg(9, 127, 0, 0)))
check("stepsnap: an empty step is the dimmest light, in the pad's colour (green)", has(sent, padMsg(1, 0, 1, 0)))
ForceLink.HandleMIDINoteOn(9, 54 + 2, 90)                       -- empty step 3, tapped at velocity 90
check("stepsnap: an empty step gets a note at its tick with the tapped velocity", evcalls[#evcalls] == "create 36 480 0.709 120 100")
stepTaps[#stepTaps + 1] = 0
ForceLink.HandleMIDINoteOn(9, 54 + 0, 100)                      -- step 1 is set, not ours: MPC's own button
check("stepsnap: a set step of MPC's: the library is asked for MPC's own string (note 36, tick 0, 240 window)",
      has(sent, string.char(0x7D, 0x53, 0x06, 36, 0, 0, 0, 0, 0, 1, 112)))
ForceLink.HandleMIDISysex(string.char(0x7D, 0x53, 0x05, 36, 0, 0, 0, 0, 0, 0, 0, 5) .. "HELLO")
check("stepsnap: and DeleteEvent gets that string when it arrives", evcalls[#evcalls] == "delete HELLO")
evN = 6; reply(6, {[0] = 100, [2] = 90, [9] = 127})
ForceLink.HandleTimer()                                          -- MPC counts 6 events now
sent = {}
ForceLink.HandleMIDINoteOn(9, 54 + 2, 100)                      -- step 3 is set (we made it): no remembered string either
check("stepsnap: a set step we made is also deleted by MPC's own string, asked now", has(sent, string.char(0x7D, 0x53, 0x06, 36, 0, 0, 0, 3, 96, 1, 112)))
ForceLink.HandleMIDINoteOn(9, 54 + 2, 100)                      -- a second tap before the answer
check("stepsnap: a second tap while the string is on its way asks nothing more", #evcalls == 2)
ForceLink.HandleMIDISysex(string.char(0x7D, 0x53, 0x05, 36, 0, 0, 0, 3, 96, 0, 0, 7) .. "ENC36:x")
check("stepsnap: and deletes it when it arrives", evcalls[#evcalls] == "delete ENC36:x")
ForceLink.HandleMIDISysex(string.char(0x7D, 0x53, 0x05, 36, 0, 0, 0, 3, 96, 0, 0, 7) .. "ENC36:x")
check("stepsnap: a string nobody asked for deletes nothing", #evcalls == 3)
sent = {}
ForceLink.HandleMIDINoteOn(9, 54 + 7 * 8 + 1, 100)              -- pad select: bottom row col 1 = pad 2 (note 37)
check("stepsnap: selecting pad 2 subscribes to note 37", has(sent, string.char(0x7D, 0x53, 0x01, 37, 0, 0, 0, 0, 0, 1, 112, 32)))
ForceLink.HandleMIDINoteOn(9, 54 + 4 * 8 + 7, 100)              -- level 16 (top-right of the bottom-right pads)
reply(6, {})
ForceLink.HandleMIDINoteOn(9, 54 + 5, 20)                       -- step 6, pad 2
check("stepsnap: a chosen level fixes the entry velocity (16 = full)", evcalls[#evcalls] == "create 37 1200 1.000 120 100")
ForceLink.HandleMIDINoteOn(9, 54 + 4 * 8 + 7, 100)              -- level 16 again: back to the tapped velocity
ForceLink.HandleTimer()
presses, releases = {}, {}
ForceLink.HandleMIDINoteOn(9, 54 + 7 * 8 + 4, 100)              -- level 1 (bottom-left of the bottom-right pads)
ForceLink.HandleMIDINoteOn(9, 54 + 4 * 8 + 7, 100)              -- level 16
ForceLink.HandleMIDINoteOn(9, 54 + 4 * 8 + 7, 100)              -- level 16 again
check("stepsnap: a level pad presses the selected pad (2) with that level as a float 0-1 (1/16, 1)", presses[1] == "2@0.0625" and presses[2] == "2@1.0")
ForceLink.HandleTimer()
check("stepsnap: and releases it on the next timer tick", #releases == 3 and releases[1] == 2)
-- the Live III's own pad hits move the page to that pad
for _ = 1, 6 do ForceLink.HandleTimer() end                     -- a second or more later: a hit by the Live III itself
liveHit = 5                                                      -- a Live III pad 5 (A05 = note 40)
sent = {}
ForceLink.HandleTimer()
check("stepsnap: a pad hit on the Live III (pad 5) moves the page to its note 40", has(sent, string.char(0x7D, 0x53, 0x01, 40)))
liveHit = 5; sent = {}
ForceLink.HandleTimer()
check("stepsnap: the same pad again changes nothing (no new view sent)", not has(sent, string.char(0x7D, 0x53, 0x01)))
ForceLink.HandleMIDINoteOn(9, 54 + 7 * 8 + 1, 100)              -- back to pad 2 (note 37) on the Force
liveHit = 2; ForceLink.HandleTimer()
for _ = 1, 30 do ForceLink.HandleTimer() end                    -- no answers for 7 s: the page stays (no MPC step buttons)
stepTaps[#stepTaps + 1] = 0
evcalls = {}
ForceLink.HandleMIDINoteOn(9, 54 + 3, 100)
check("stepsnap: without answers the real-data page stays: no MPC step button, the tap adds a note", stepTaps[#stepTaps] == 0 and #evcalls == 1)
-- lanes: on the real-data page flsurf plays the 16 lane pads (keygroup here: pitches; drum: virtual pads 0-15)
do
    ForceLink.HandleMIDINoteOn(0, 0x03, 127)
    sent = {}
    ForceLink.HandleMIDINoteOn(0, 0x75, 127)                     -- STEP SEQ again (drum track)
    local laneCmd
    for i = #sent, 1, -1 do local x = sent[i]; if x:find("notemap lanes ", 1, true) then laneCmd = x; break end end
    check("lanes: entering the real-data page tells flsurf the 16 lanes (drum: 36 + lane, MPC maps them to pads 1-16)",
          laneCmd ~= nil and laneCmd:find("notemap lanes 36 37 38", 1, true) ~= nil and vpad15[36] == 0 and vpad15[51] == 15)
    check("lanes: the lane pads' copies (ch 16) go to the script", padmap["c16:" .. (54 + 7 * 8)] == true)
    evcalls = {}; local prs = #presses
    sent = {}
    ForceLink.HandleMIDINoteOn(15, 54 + 7 * 8 + 2, 100)          -- flsurf's copy: lane 2 (bottom row, col 2)
    ForceLink.HandleTimer()
    check("lanes: a lane press selects the lane, writes nothing, plays nothing itself", #evcalls == 0 and #presses == prs)
    check("lanes: and the page asks for lane 2's view (pad 3 = note 38)", has(sent, string.char(0x7D, 0x53, 0x01, 38)))
    check("lanes: the level pads are told to play the selected lane (lanesel 2)", has(sent, string.char(0x7D, 0x46) .. "notemap lanesel 2"))
    local prs2 = #presses
    ForceLink.HandleMIDINoteOn(15, 54 + 4 * 8 + 7, 100)          -- flsurf's copy of level 16 (top-right of the level pads)
    evcalls = {}; reply(evN, {})
    ForceLink.HandleMIDINoteOn(9, 54 + 5, 20)                    -- a step tap now uses level 16
    check("lanes: a level copy fixes the entry level without playing anything itself", #presses == prs2 and evcalls[1] and evcalls[1]:find(" 1.000 ", 1, true) ~= nil)
    ForceLink.HandleMIDINoteOn(15, 54 + 4 * 8 + 7, 100)          -- level 16 again: unfixed
    ForceLink.HandleMIDINoteOn(0, 0x03, 127)
    check("lanes: leaving STEP SEQ hands the pads back (notemap off, drum lane mappings removed)", next(vpad15) == nil)
    ForceLink.HandleMIDINoteOn(0, 0x75, 127)
    ForceLink.HandleMIDINoteOn(9, 54 + 7 * 8 + 1, 100)           -- back to lane 1 through the old path (an old flsurf)
end
-- a plugin with MPC's drum pad layout (16-pad patch) counts as a drum track; a synth plugin does not
local visible = false
mpc.controlSurface.pads.IsPadVisible = function(i) return visible end
mpc.tracks.currentTrack.Type:set("Plugin")
ForceLink.HandleTimer()
evcalls = {}; reply(evN, {})
ForceLink.HandleMIDINoteOn(9, 54 + 3, 100)
check("drum patch: a synth plugin (no visible pads) gets scale/melodic lanes (pad 2 = 49)", evcalls[1] and evcalls[1]:match("^create 49 ") ~= nil)
visible = true                                               -- the same synth now reports visible pads (seen on the device)
ForceLink.HandleTimer()
evcalls = {}; reply(evN, {})
ForceLink.HandleMIDINoteOn(9, 54 + 3, 100)
check("drum patch: a track once seen melodic stays melodic when its pads turn visible", evcalls[1] and evcalls[1]:match("^create 49 ") ~= nil)
local oldName = mpc.tracks.currentTrack.Name
mpc.tracks.currentTrack.Name = prop("6W6")                    -- another track / plugin
ForceLink.HandleTimer()
evcalls = {}; reply(evN, {})
ForceLink.HandleMIDINoteOn(9, 54 + 3, 100)
check("drum patch: a plugin with visible pads (6W6) is a drum track: pad 2 = note 37", evcalls[1] and evcalls[1]:match("^create 37 ") ~= nil)
check("lanes: on a drum track the lanes go to MPC's pads (ch 15 note 36 + lane -> virtual pad lane)", vpad15[36 + 5] == 5)
visible = false
mpc.tracks.currentTrack.Name = oldName
mpc.controlSurface.pads.IsPadVisible = nil
mpc.tracks.currentTrack.Type:set("Keygroup")
local logged2, realPrint2 = {}, print
print = function(x) logged2[#logged2 + 1] = tostring(x) end
sent = {}
ForceLink.HandleTimer()
print = realPrint2
local dropped = false
for _, l in ipairs(logged2) do if l:find("context changed", 1, true) then dropped = true end end
check("context: a drum track turned keygroup drops the caches and asks for the new lane's view (pad 2 = note 49)",
      dropped and has(sent, string.char(0x7D, 0x53, 0x01, 49, 0, 0, 0, 0, 0, 1, 112, 32)))
evcalls = {}
reply(evN, {})
ForceLink.HandleMIDINoteOn(9, 54 + 3, 100)
check("stepsnap: on a keygroup track a tap writes the lane's note (keyBase 48 + pad 2 = 49)", evcalls[1] and evcalls[1]:match("^create 49 720 ") ~= nil)
local function shiftLower(c) ForceLink.HandleMIDINoteOn(0, 0x31, 127); ForceLink.HandleMIDINoteOn(0, 41 + c, 127)
                             ForceLink.HandleMIDINoteOff(0, 41 + c, 0); ForceLink.HandleMIDINoteOff(0, 0x31, 0) end
sent = {}
shiftLower(7)                                                    -- SHIFT + lower button 8: octave up
check("stepsnap: SHIFT + lower button 8 moves the keygroup lane an octave up (pad 2 = 61)", has(sent, string.char(0x7D, 0x53, 0x01, 61)))
shiftLower(6)
sent = {}
shiftLower(6)                                                    -- SHIFT + lower button 7 again: 36 + 1 = 37
check("stepsnap: SHIFT + lower button 7 moves it an octave down (pad 2 = 37)", has(sent, string.char(0x7D, 0x53, 0x01, 37)))
shiftLower(7)                                                    -- back to 48
sent = {}
ForceLink.HandleMIDINoteOn(0, 0x70, 127)                         -- UP in STEP SEQ: octave up
check("stepsnap: UP in STEP SEQ moves the keygroup lane an octave up (pad 2 = 61)", has(sent, string.char(0x7D, 0x53, 0x01, 61)))
sent = {}
ForceLink.HandleMIDINoteOn(0, 0x71, 127)                         -- DOWN: back
check("stepsnap: DOWN in STEP SEQ moves it back (pad 2 = 49)", has(sent, string.char(0x7D, 0x53, 0x01, 49)))
ForceLink.HandleMIDINoteOn(0, 0x03, 127)
modeReq = 0
ForceLink.HandleMIDINoteOn(0, 0x75, 127)                        -- STEP SEQ entered on a keygroup track: the real-data page too
check("stepsnap: STEP SEQ entered on a keygroup track keeps MPC's mode (real-data page)", modeReq == 0)
ForceLink.HandleMIDINoteOn(0, 0x03, 127)                        -- MATRIX again
mpc.tracks.currentTrack.Type:set("Drum")
sent = {}
modeReq = 0
ForceLink.HandleMIDINoteOn(0, 0x75, 127)                        -- STEP SEQ with the library there: no mode request
check("stepsnap: with the library there MPC's mode is left alone", modeReq == 0)
check("STEP SEQ on an empty clip slot creates a clip there and selects it", createdClips[#createdClips] == "5,5" and selectedClips[#selectedClips] == "5,5")
-- entering STEP SEQ launches the selected clip when it is stopped, and leaves a playing one alone
local triggered = {}
mpc.clipMatrix.TriggerClip = function(c, r) triggered[#triggered + 1] = c .. "," .. r end
selCol, selRow = 0, 1; clips[0][1].State:set(2)                  -- the red clip, stopped
mpc.sequencer.Playing.value = false
ForceLink.HandleMIDINoteOn(0, 0x03, 127); ForceLink.HandleMIDINoteOn(0, 0x75, 127)
check("STEP SEQ with MPC stopped launches nothing yet (the clip is armed)", #triggered == 0 and has(calls, "TUI Force STEP SEQ: clip armed, starts with PLAY"))
local toggles = 0
mpc.sequencer.TogglePlay = function() toggles = toggles + 1 end
ForceLink.HandleMIDINoteOn(0, 0x52, 127)                         -- the Force's PLAY
check("Force PLAY with a clip armed launches that clip (MPC starts with it), no separate TogglePlay", triggered[1] == "0,1" and toggles == 0)
ForceLink.HandleMIDINoteOn(0, 0x52, 127)
check("the next PLAY is a normal PLAY again", toggles == 1 and #triggered == 1)
triggered = {}
ForceLink.HandleMIDINoteOn(0, 0x03, 127); ForceLink.HandleMIDINoteOn(0, 0x75, 127)   -- armed again
mpc.sequencer.Playing:set(true)                                  -- PLAY pressed on the Live III
check("PLAY on the Live III launches the armed clip", triggered[1] == "0,1")
mpc.sequencer.Playing:set(false)
triggered = {}
ForceLink.HandleMIDINoteOn(0, 0x03, 127); ForceLink.HandleMIDINoteOn(0, 0x75, 127)   -- armed again
ForceLink.HandleMIDINoteOn(0, 0x03, 127)                         -- leave STEP SEQ: disarmed
mpc.sequencer.Playing:set(true); mpc.sequencer.Playing:set(false)
check("leaving STEP SEQ disarms the clip", #triggered == 0)
ForceLink.HandleMIDINoteOn(0, 0x75, 127)                         -- back into STEP SEQ, stopped: armed again
mpc.sequencer.Playing.value = true
triggered = {}
ForceLink.HandleMIDINoteOn(0, 0x03, 127); ForceLink.HandleMIDINoteOn(0, 0x75, 127)
check("STEP SEQ while MPC plays launches the selected clip when it is stopped", triggered[#triggered] == "0,1" and #triggered == 1)
clips[0][1].State:set(4)                                         -- now playing
ForceLink.HandleMIDINoteOn(0, 0x03, 127); ForceLink.HandleMIDINoteOn(0, 0x75, 127)
check("STEP SEQ leaves a playing clip alone (no second launch)", #triggered == 1)
clips[0][1].State:set(2); selCol, selRow = 5, 5; mpc.sequencer.Playing.value = false
ForceLink.HandleMIDINoteOn(0, 0x03, 127); ForceLink.HandleMIDINoteOn(0, 0x75, 127)
mpc.clipMatrix.TriggerClip = nil
check("stepsnap: and the view (pad 2 = note 37) is sent at once", has(sent, string.char(0x7D, 0x53, 0x01, 37)))
ForceLink.HandleMIDISysex(string.char(0x7D, 0x53, 0x04, 1, 37, 0, 5, 0, 0, 0, 34, 24))     -- notes: 37 x5; last note ends at 4440
sent = {}
ForceLink.HandleMIDINoteOn(0, 0x73, 127)                        -- RIGHT: the next bar pair (notes end in the first)
check("stepsnap: RIGHT pages to bar pair 2 (ticks 7680) because one more pair can be added to",
      has(sent, string.char(0x7D, 0x53, 0x01, 37, 0, 0, 0, 60, 0, 1, 112, 32)))
sent = {}
ForceLink.HandleMIDINoteOn(0, 0x73, 127)
check("stepsnap: but no further", not has(sent, string.char(0x7D, 0x53, 0x01, 37, 0, 0, 0, 120)))
ForceLink.HandleMIDINoteOn(0, 0x72, 127)                        -- LEFT: back
ForceLink.HandleMIDINoteOn(0, 0x03, 127)

-- KNOBS toggles the Q-link page; SHIFT + KNOBS holds the MPC Q-LINK button
local qbtn = {}
mpc.controlSurface.qlink = {Hold = function() qbtn[#qbtn + 1] = "hold" end, Release = function() qbtn[#qbtn + 1] = "release" end}
sent, calls = {}, {}
qlinks[4].TargetName:set("")                            -- no target: shown by MPC's number
ForceLink.HandleMIDINoteOn(0, 0x01, 127); ForceLink.HandleMIDINoteOff(0, 0x01, 0)
check("KNOBS: page 2, knobs 1, 2, 5 = script Q-links 4, 5, 0", has(calls, "qlink 16->4") and has(calls, "qlink 20->0")
      and has(sent, string.char(0x7D, 0x46) .. "qname 2 Q5|40|0")
      and has(sent, string.char(0x7D, 0x46) .. "qname 5 Q0|0|0"))
check("an empty Q-link shows MPC's number (page 2 knob 1 = Q-LINK 9)", has(sent, string.char(0x7D, 0x46) .. "qname 1 Q-LINK 9|-1|0"))
ForceLink.HandleMIDINoteOn(0, 0x31, 127); ForceLink.HandleMIDINoteOn(0, 0x01, 127); ForceLink.HandleMIDINoteOff(0, 0x01, 0)
ForceLink.HandleMIDINoteOff(0, 0x31, 0)
check("SHIFT + KNOBS holds the MPC Q-LINK button, release on KNOBS up", qbtn[1] == "hold" and qbtn[2] == "release")

mpc.currentSequence = {events = {GetSize = function() return 1 end, ["#GetState"] = function()
    return {NumEvents = 1, Events = {["Event 0"] = {TypeString = "Note", Time = 0, NoteEvent = {Note = 36, Velocity = 100, Length = 60}}}}
end}}
mpc.engineMode = mpc.engineMode or {GetAvailableModes = function() return {} end, CurrentMode = prop("Standalone")}
mpc.tracks = mpc.tracks or {currentTrack = {GetType = function() return 0 end}}

-- clip State drives the pads and the row LEDs (no HasClip / ClipIs* calls), recording is red, and a State enum that
-- disagrees with HasClip falls back to the matrix functions
sent = {}
local polled = 0
local realHas = mpc.clipMatrix.HasClip
clips[0][1].Colour:set(0xFF00FF00)                      -- a green clip
clips[0][1].State:set(4)
check("playing green clip is green", has(sent, padMsg(8, 0, 102, 0)))
sent = {}
clips[0][1].State:set(7)                                -- Recording: red whatever the clip colour
check("recording clip is red, not its own colour", has(sent, padMsg(8, 102, 0, 0)))
clips[0][1].Colour:set(0xFFFF0000)
clips[0][1].State:set(2)
sent = {}
mpc.clipMatrix.HasClip = function(c, r) polled = polled + 1; return realHas(c, r) end
ForceLink.HandleTimer(); ForceLink.HandleTimer(); ForceLink.HandleTimer(); ForceLink.HandleTimer()
check("a timer tick paints from State: at most one HasClip (the consistency check)", polled <= 1)
local logged3, realPrint3 = {}, print
print = function(x) logged3[#logged3 + 1] = tostring(x) end
for c = 0, 7 do for r = 0, 7 do clips[c][r].Colour.value = 0xFF00FF00; clips[c][r].State.value = 1 end end   -- State says Empty, HasClip says yes
mpc.clipMatrix.HasClip = realHas
for _ = 1, 16 do ForceLink.HandleTimer() end
print = realPrint3
local fellBack = false
for _, l in ipairs(logged3) do if l:find("back to the matrix functions", 1, true) then fellBack = true end end
check("State disagrees with HasClip three times: falls back to the matrix", fellBack)

-- 2026-11-29: note reader off, dialog open, OnLoad twice, clip/scene duplicate, retrospective record, automation
local function N(ch, note, v) ForceLink.HandleMIDINoteOn(ch, note, v or 127) end
local function Off(ch, note) ForceLink.HandleMIDINoteOff(ch, note, 0) end
N(0, 0x03); Off(0, 0x31)                                 -- MATRIX, SHIFT released
calls = {}
ForceLink.HandleMIDISysex(string.char(0x7D, 0x53, 0x03, 0))
ForceLink.HandleMIDISysex(string.char(0x7D, 0x53, 0x03, 0))
local said = 0
for _, c in ipairs(calls) do if c:find("note reader off", 1, true) then said = said + 1 end end
check("hello version 0: the reader-off message, once", said == 1)
local popup = prop("New Project")
mpc.engineMode = {CurrentPopup = popup}
mpc.clipMatrix.StopAllClips = function() calls[#calls + 1] = "StopAllClips" end
calls = {}
N(9, 54 + 8); N(0, 0x5F); N(0, 56 + 2)
check("dialog open: pads, STOP ALL and row launch do nothing", not has(calls, "TriggerClip") and not has(calls, "StopAllClips") and not has(calls, "TriggerRow"))
calls = {}
mpc.sequencer.TogglePlay = function() calls[#calls + 1] = "TogglePlay" end
N(0, 0x52)
check("dialog open: PLAY still works", has(calls, "TogglePlay"))
popup.value = "No Popup"
calls = {}
N(9, 54 + 8)
check("dialog closed: pads work again", has(calls, "TriggerClip 0,1"))
calls = {}
ForceLink.OnLoad()
check("OnLoad twice: no second registration", not has(calls, "SetColumns"))
-- duplicate clip: SHIFT + COPY + pad goes to the next empty slot below
clips[0][1].Colour.value = 0xFFFF0000
mpc.clipMatrix.GetRows = function() return 8 end
mpc.clipMatrix.HasClip = function(c, r) return r == 1 or r == 2 end
calls = {}
N(0, 0x31); N(0, 0x7A); N(9, 54 + 8); Off(0, 0x7A); Off(0, 0x31)
check("SHIFT + COPY + pad duplicates into the next empty slot", has(calls, "CopyClip 0,1,0,3") and has(calls, "TUI Clip duplicated") and not has(calls, "TriggerClip"))
mpc.clipMatrix.InsertRows = function(r, n) calls[#calls + 1] = "InsertRows " .. r .. "," .. n end
mpc.clipMatrix.CopyRow = function(a, b) calls[#calls + 1] = "CopyRow " .. a .. "," .. b end
calls = {}
N(0, 0x7A); N(0, 56 + 2); Off(0, 0x7A)
check("COPY + row launch inserts a row first, no launch", has(calls, "InsertRows 3,1") and not has(calls, "CopyRow") and not has(calls, "TriggerRow"))
ForceLink.HandleTimer()
check("... and copies the scene into it on the next tick", has(calls, "CopyRow 2,3"))
local cs = mpc.controlSurface
local function btn(n) return {Hold = function() calls[#calls + 1] = n .. " Hold" end, Press = function() calls[#calls + 1] = n .. " Press" end,
                              Release = function() calls[#calls + 1] = n .. " Release" end} end
cs.shift, cs.record = btn("cs.shift"), btn("cs.record")
calls = {}
N(0, 0x31); N(0, 0x49); Off(0, 0x31)
check("SHIFT + REC: retrospective record, not record", has(calls, "cs.shift Hold") and has(calls, "cs.record Press") and has(calls, "cs.shift Release") and not has(calls, "Record"))
mpc.project = {GlobalAutomationFilterType = prop("Read")}
N(0, 0x31); N(0, 0x09); Off(0, 0x31)
check("SHIFT + CLIP: automation Read to Write", mpc.project.GlobalAutomationFilterType.value == "Write")

-- 2026-11-29: a Live III track pick wins over the Force's older one; STEP SEQ again makes a clip; a numeric CreateNoteEvent
mpc.tracks = mpc.tracks or {}
mpc.tracks.currentTrack = mpc.tracks.currentTrack or {Type = prop("Drum")}
mpc.tracks.currentTrack.Index = prop(0)
mpc.clipMatrix.SelectTrack = function(i) calls[#calls + 1] = "cm.SelectTrack " .. i end
N(0, 0x03)                                              -- MATRIX
ForceLink.HandleTimer()
N(0, 96 + 0)                                            -- Force picks track 1
mpc.tracks.currentTrack.Index.value = 3                 -- then the Live III picks track 4
ForceLink.HandleTimer()
calls = {}
N(0, 0x75)
check("STEP SEQ keeps the Live III's newer track pick", has(calls, "cm.SelectTrack 3") and not has(calls, "cm.SelectTrack 0"))
mpc.clipMatrix.HasClip = function() return false end
mpc.clipMatrix.GetSelectedClipColumn = function() return 3 end
mpc.clipMatrix.GetSelectedClipRow = function() return 0 end
mpc.clipMatrix.CreateClip = function(c, r) calls[#calls + 1] = "CreateClip " .. c .. "," .. r; return true end
calls = {}
N(0, 0x75)
check("STEP SEQ pressed again makes a clip on the empty slot", has(calls, "CreateClip 3,0"))

-- escaped stepsnap bytes are decoded: a note histogram with note 39 (quote) arrives escaped
local logged4, realPrint4 = {}, print
print = function(x) logged4[#logged4 + 1] = tostring(x) end
ForceLink.HandleMIDISysex(string.char(0x7D, 0x53, 0x04, 1, 0x7E, 0x27 ~ 0x40, 0, 2, 0, 0, 0, 0, 5))
print = realPrint4
check("escaped note 39 in a histogram is decoded", has(logged4, "notes in the list: 39x2"))

-- SHIFT + STEP SEQ sets a plugin track drum / melodic by hand; the track rows count named tracks
mpc.tracks.currentTrack.Type = prop("Plugin")
mpc.tracks.currentTrack.Name = prop("Hand")
mpc.controlSurface.pads.IsPadVisible = function() return false end
local logged5, realPrint5 = {}, print
print = function(x) logged5[#logged5 + 1] = tostring(x) end
N(0, 0x31); N(0, 0x75); ForceLink.HandleMIDINoteOff(0, 0x31, 0)
ForceLink.HandleTimer()
N(0, 0x31); N(0, 0x75); ForceLink.HandleMIDINoteOff(0, 0x31, 0)
mpc.tracks.normalTracks = {[0] = {Name = prop("A")}, [1] = {Name = prop("B")}}
mpc.clipMatrix.GetColumns = function() return 1 end
ForceLink.HandleTimer(); N(0, 0x03); ForceLink.HandleTimer()
print = realPrint5
check("SHIFT + STEP SEQ sets a plugin track to drum", has(logged5, "plugin track 'Hand' set by hand: drum"))
check("SHIFT + STEP SEQ again sets it back to melodic", has(logged5, "plugin track 'Hand' set by hand: melodic"))
check("a second named track counts although the matrix reports one column", has(logged5, "tracks (matrix columns) = 2"))
-- normalTracks.Count (Akai's reference) is read instead of walking the names, when it is there
do
    local logged, realPrint = {}, print
    print = function(x) logged[#logged + 1] = tostring(x) end
    local reads = 0
    local function track(name)   -- counts reads of Name only
        local t = {Name = prop(name)}
        return setmetatable({}, {__index = function(_, k) if k == "Name" then reads = reads + 1 end; return t[k] end})
    end
    local nt = {[0] = track("A"), [1] = track("B"), [2] = track("C")}
    nt.Count = prop(3)
    mpc.tracks.normalTracks = nt
    reads = 0
    ForceLink.HandleTimer()
    print = realPrint
    check("track count from normalTracks.Count, no name walk", has(logged, "tracks (matrix columns) = 3") and reads == 0)
    mpc.tracks.normalTracks = nt
end

-- the record arm follows a Force track pick (NOTE / STEP SEQ) while exactly one track is armed
local function armTrack(name, on)
    local tr = {Name = prop(name), RecArm = prop(on)}
    tr.SetRecArm = function(v) tr.RecArm.value = v end
    return tr
end
mpc.tracks.normalTracks = {[0] = armTrack("A", true), [1] = armTrack("B", false), [2] = armTrack("C", false)}
local function armed() local s = "" for i = 0, 2 do s = s .. (mpc.tracks.normalTracks[i].RecArm.value and "1" or "0") end return s end
calls = {}; N(0, 0x03); N(0, 96 + 1)
check("MATRIX: a track pick selects the track on the Live III", has(calls, "SelectTrack 1"))
check("arm: a track pick in MATRIX leaves the arm alone", armed() == "100")
N(0, 0x75)
check("arm: entering STEP SEQ arms the track the Force picked", armed() == "010")
N(0, 96 + 2)
check("arm: a track pick in STEP SEQ moves the single arm", armed() == "001")
N(0, 96 + 5)
check("arm: picking a track that does not exist keeps the arm", armed() == "001")
mpc.tracks.normalTracks[0].RecArm.value = true
N(0, 96 + 1)
check("arm: with two tracks armed nothing moves", armed() == "101")

-- independent STEP SEQ: the Force's own track through flsurf's seq page; MPC's selection is not moved
do
local function tr(name, kind, armedOn)
    local x = armTrack(name, armedOn); x.Type = prop(kind); x.Colour = prop(0x0080FF); return x
end
mpc.tracks.normalTracks = {[0] = tr("A", "Plugin", true), [1] = tr("B", "Plugin", false)}
mpc.tracks.currentTrack.Index = prop(0)
mpc.tracks.currentTrack.Name = prop("A")
local function cmd(c) return string.char(0x7D, 0x46) .. c end
local function seq(line) ForceLink.HandleMIDISysex(string.char(0x7D, 0x54) .. line) end
local selects, triggers = 0, {}
aperture_SelectTrack_calls = 0
local oldSel = mpc.clipMatrix.SelectTrack
mpc.clipMatrix.SelectTrack = function() selects = selects + 1 end
N(0, 0x03); N(0, 96 + 0)                                          -- MATRIX, Force on track 1
seq("avail 1"); seq("drum 0 0"); seq("drum 1 1")
sent = {}; selects = 0
N(0, 96 + 1); N(0, 0x75)                                          -- pick track 2 in MATRIX, then STEP SEQ
check("indep: STEP SEQ shows the Force's track on flsurf's page", has(sent, cmd("seq show 1 ")))
check("indep: MPC's track selection is not moved", selects == 0)
check("indep: the arm stays on MPC's track", armed == nil or (mpc.tracks.normalTracks[0].RecArm.value and not mpc.tracks.normalTracks[1].RecArm.value))
check("indep: lane notes and automatic drum / melodic are sent", has(sent, cmd("seq lanes ")) and has(sent, cmd("seq kind auto")))
check("indep: no audition while another track is armed", has(sent, cmd("seq audition 0")))
check("indep: a drum plugin not on MPC's current track gets the patch's red lanes", has(sent, cmd("seq colours fe0000 fe0000")))
sent = {}; ForceLink.HandleTimer()
check("indep: an unchanged page is not resent every tick", not has(sent, cmd("seq show")))
sent = {}; mpc.tracks.currentTrack.Index.value = 0; ForceLink.HandleTimer(); N(0, 0x73)
check("indep: RIGHT pages the flsurf page", has(sent, cmd("seq page 1")))
sent = {}; N(0, 96 + 0)
check("indep: a track pick moves only the Force", has(sent, cmd("seq show 0 ")) and selects == 0)
check("indep: its own armed track may sound", has(sent, cmd("seq audition 1")))
check("indep: melodic lanes: a root in the track colour, the next note dim white", has(sent, cmd("seq colours 0080ff 323232")) or has(sent, cmd("seq colours 323232")))
sent = {}; N(0, 0x70)
check("indep: UP sends the lanes an octave up", has(sent, cmd("seq lanes 6")))
N(0, 0x71)
sent = {}; N(0, 96 + 1); N(0, 0x31); N(0, 0x75); ForceLink.HandleMIDINoteOff(0, 0x31, 0)
check("indep: SHIFT + STEP SEQ sets the Force's track by hand", has(sent, cmd("seq kind melodic")))
mpc.clipMatrix.HasClip = function() return true end
mpc.clipMatrix.ClipIsPlaying = function() return false end
mpc.clipMatrix.ClipIsRecording = function() return false end
mpc.clipMatrix.ClipIsStopped = function() return true end
mpc.clipMatrix.TriggerClip = function(c, r) triggers[#triggers + 1] = c .. "," .. r end
mpc.sequencer.Playing = prop(true)
seq("made 1 3")
check("indep: a clip made by the first note is launched (same row number as the bridge)", triggers[1] == "1,3")
seq("row 1 0"); N(0, 0x75)
check("indep: the sequence row is never launched", #triggers == 1)
seq("row 1 2"); N(0, 0x75)
check("indep: STEP SEQ again launches the shown clip", triggers[2] == "1,2")
local oldRow = mpc.clipMatrix.GetSelectedClipRow
mpc.clipMatrix.GetSelectedClipRow = function() return 3 end
N(0, 0x03); sent = {}; N(0, 0x75)
check("indep: MPC's selected clip row is asked for as it is", has(sent, cmd("seq show 1 3 ")))
mpc.clipMatrix.GetSelectedClipRow = oldRow
do  -- an empty slot selected on the page's track: STEP SEQ makes the clip there and launches it
local cm = mpc.clipMatrix
local old = {cm.GetSelectedClipColumn, cm.GetSelectedClipRow, cm.HasClip, cm.CreateClip, cm.SelectClip}
local made, have = {}, {}
cm.GetSelectedClipColumn = function() return 1 end
cm.GetSelectedClipRow = function() return 4 end
cm.HasClip = function(c, r) return have[c .. "," .. r] == true end
cm.CreateClip = function(c, r) made[#made + 1] = c .. "," .. r; have[c .. "," .. r] = true; return true end
cm.SelectClip = function() end
N(0, 0x03); N(0, 96 + 1); triggers = {}; sent = {}; N(0, 0x75)
check("indep: STEP SEQ on a selected empty slot makes the clip", made[1] == "1,4" and #made == 1)
check("indep: ... launches it and shows that row", triggers[1] == "1,4" and has(sent, cmd("seq show 1 4 ")))
have = {}; made, triggers = {}, {}; N(0, 0x75)
check("indep: STEP SEQ again with the slot empty makes and launches it", made[1] == "1,4" and triggers[1] == "1,4")
have = {}; made, triggers = {}, {}; mpc.sequencer.Playing.value = false; N(0, 0x75)
check("indep: stopped, the new clip waits", made[1] == "1,4" and #triggers == 0)
mpc.sequencer.Playing.value = true
cm.GetSelectedClipColumn = function() return 0 end
have = {}; made = {}; N(0, 0x75)
check("indep: another track's empty slot is left alone", #made == 0)
cm.GetSelectedClipColumn, cm.GetSelectedClipRow, cm.HasClip, cm.CreateClip, cm.SelectClip = table.unpack(old)
end
do  -- both on the same track while another is armed: the arm moves there, once
local a, b = mpc.tracks.normalTracks[0].RecArm, mpc.tracks.normalTracks[1].RecArm
a.value, b.value = true, false
mpc.tracks.currentTrack.Index.value = 0; ForceLink.HandleTimer(); N(0, 96 + 1)
check("indep: a pick away from the Live III's track leaves the arm", a.value and not b.value)
sent = {}; mpc.tracks.currentTrack.Index.value = 1; ForceLink.HandleTimer(); ForceLink.HandleTimer()
check("indep: the Live III selecting the page's track moves the arm to it", b.value and not a.value)
check("indep: ... and the lane pads may sound", has(sent, cmd("seq audition 1")))
a.value, b.value = true, false; ForceLink.HandleTimer(); ForceLink.HandleTimer()
check("indep: an arm set by hand afterwards stays", a.value and not b.value)
N(0, 0x03); N(0, 0x75)
check("indep: opening the page on the selected track takes the arm", b.value and not a.value)
a.value, b.value = true, false; mpc.tracks.currentTrack.Index.value = 0; ForceLink.HandleTimer(); N(0, 96 + 0)
end
do  -- double press of a track button selects it on the Live III; a single press never does
local clock, dev = 10000, nil
dev = ForceLink; local oldNow = dev.timer.Now
dev.timer.Now = function() return clock end
N(0, 0x03); N(0, 0x75); clock = clock + 1000; selects = 0; N(0, 96 + 1)
check("indep: one press leaves the Live III where it is", selects == 0)
clock = clock + 900; N(0, 96 + 1)
check("indep: two slow presses too", selects == 0)
clock = clock + 200; sent = {}; N(0, 96 + 1)
check("indep: a double press selects the track on the Live III", selects == 1 and not has(sent, cmd("seq off")))
clock = clock + 100; N(0, 96 + 1)
check("indep: a third quick press starts over", selects == 1)
clock = clock + 100; N(0, 96 + 0)
check("indep: quick presses of two different buttons are not a double", selects == 1)
clock = clock + 100; N(0, 96 + 5); clock = clock + 100; N(0, 96 + 5)
check("indep: a double press on a track that does not exist does nothing", selects == 1)
dev.timer.Now = oldNow
end
sent = {}; for _ = 1, 8 do ForceLink.HandleTimer() end
local first = has(sent, "CC 1 3") and 3 or 1
check("KNOBS is lit", has(sent, "CC 1 " .. first))
sent = {}; N(0, 0x01); ForceLink.HandleTimer()
check("KNOBS changes brightness with the Q-link page", has(sent, "CC 1 " .. (4 - first)))
sent = {}; N(0, 0x01); ForceLink.HandleTimer()
check("KNOBS back again", has(sent, "CC 1 " .. first))
do  -- playhead: ticks since the shown clip started, from the sequence's playhead
local sq, cm = mpc.sequencer, mpc.clipMatrix
local old = {sq.PlayheadPosition, sq.GetEndOrLoop, sq.GetLoopStart, sq.GetBPM, cm.ClipIsPlaying, sq.Playing.value}
local pos, playing = 0, false
sq.PlayheadPosition = function() return pos end
sq.GetEndOrLoop = function() return 7680 end
sq.GetLoopStart = function() return 0 end
sq.GetBPM = function() return 128 end
cm.ClipIsPlaying = function() return playing end
sq.Playing.value = false; ForceLink.HandleTimer(); sq.Playing.value = true
seq("row " .. 0 .. " 2")
local shown
for _, m in ipairs(sent) do local c = tostring(m):match("seq show (%d)") if c then shown = c end end
N(0, 96 + 0); seq("row 0 2")
playing = true; pos = 960; sent = {}; ForceLink.HandleTimer()
check("playhead: a clip already playing counts with the sequence", has(sent, cmd("seq clock 960 12800")))
playing = false; pos = 3000; sent = {}; ForceLink.HandleTimer()
check("playhead: a stopped clip has none", has(sent, cmd("seq clock -1 0")))
sent = {}; ForceLink.HandleTimer()
check("playhead: said once", not has(sent, cmd("seq clock")))
playing = true; pos = 3900; sent = {}; ForceLink.HandleTimer()
check("playhead: a clip seen starting counts from that beat", has(sent, cmd("seq clock 60 12800")))
pos = 7600; ForceLink.HandleTimer(); pos = 200; sent = {}; ForceLink.HandleTimer()
check("playhead: carries on over the sequence's loop", has(sent, cmd("seq clock 4040 12800")))
sq.Playing.value = false; sent = {}; ForceLink.HandleTimer()
check("playhead: none while stopped", has(sent, cmd("seq clock -1 0")))
sq.Playing.value = true; pos = 480; sent = {}; ForceLink.HandleTimer()
check("playhead: after a new PLAY the clips are in step again", has(sent, cmd("seq clock 480 12800")))
sq.PlayheadPosition, sq.GetEndOrLoop, sq.GetLoopStart, sq.GetBPM, cm.ClipIsPlaying, sq.Playing.value = table.unpack(old)
end
sent = {}; N(0, 0x03)
check("indep: leaving the page hands the pads back", has(sent, cmd("seq off")))
sent = {}; N(0, 0x75); seq("avail 0")
check("indep: a lost bridge closes the page", has(sent, cmd("seq off")))
selects = 0; N(0, 0x75)
check("indep: without the bridge STEP SEQ selects the track in MPC as before", selects == 1)
N(0, 0x03)
mpc.clipMatrix.SelectTrack = oldSel
mpc.tracks.currentTrack.Type = prop("Drum")
N(0, 0x04)                                                        -- NOTE on a drum track
sent = {}; N(0, 0x03)                                             -- back to MATRIX
local last
for _, m in ipairs(sent) do if tostring(m):find("notemap", 1, true) then last = m end end
check("MATRIX after drum NOTE: the last pad layout flsurf gets is off", last == cmd("notemap off"))
end

-- MIXER: the 8 knobs set the volume / pan / sends of the tracks in the Force's window (normalTracks, Akai's reference)
do
    local function mt(name, vol, db, pan)
        local t = {Name = prop(name), Type = prop("Plugin"), Volume = prop(vol), VolumeDB = prop(db), Pan = prop(pan),
                   Send1 = prop(0), Send2 = prop(0), Send3 = prop(0), Send4 = prop(0)}
        for _, k in ipairs({"Volume", "Pan", "Send1", "Send2", "Send3", "Send4"}) do t["Set" .. k] = function(v) t[k].value = v end end
        return t
    end
    local function cmd(c) return string.char(0x7D, 0x46) .. c end
    local saved = mpc.tracks.normalTracks
    local nt = {[0] = mt("Bass", 0.5, -6, 0.5), [1] = mt("Keys", 1.0, 6, 0.3)}
    nt.Count = prop(2)
    mpc.tracks.normalTracks = nt
    calls, sent = {}, {}
    N(0, 0x0B)
    check("MIXER: the knob CCs go to the script", has(calls, "cc 16") and has(calls, "cc 23"))
    check("MIXER: OLED 1 = VOL of track 1", has(sent, cmd("qname 1 VOL Bass|64|0")))
    check("MIXER: OLED 3 blank past the last track", has(sent, cmd("qname 3 |-1|0")))
    check("MIXER: its LED lit", has(sent, "CC 11 3"))
    ForceLink.HandleMIDINoteOff(0, 0x0B, 0)
    sent = {}
    ForceLink.HandleMIDICC(0, 0x10, 1); ForceLink.HandleMIDICC(0, 0x10, 1)
    check("MIXER: knob 1 two steps up = volume 0.52", math.abs(nt[0].Volume.value - 0.52) < 1e-9)
    check("MIXER: value view in dB", has(sent, cmd("qval 1 -6.0 dB|66|0")))
    ForceLink.HandleMIDICC(0, 0x11, 1)
    check("MIXER: volume stops at the top", nt[1].Volume.value == 1.0)
    ForceLink.HandleMIDICC(0, 0x12, 1)                           -- knob 3: no track, nothing happens
    sent = {}
    N(0, 0x01)                                                   -- KNOBS: next = pan
    check("MIXER: KNOBS -> pan (knob 2 still in its value view)", has(sent, cmd("qval 2 20L|38|1")) and has(calls, "TUI Force knobs: mixer PAN"))
    sent = {}
    ForceLink.HandleMIDICC(0, 0x11, 1)
    check("MIXER: pan 0.31 shown as 19L, bipolar", math.abs(nt[1].Pan.value - 0.31) < 1e-9 and has(sent, cmd("qval 2 19L|39|1")))
    nt[0].Pan.value = 0.496; ForceLink.HandleMIDICC(0, 0x10, 1)
    check("MIXER: pan stops at the centre", nt[0].Pan.value == 0.5)
    sent = {}
    qlinks[12].ValueString:set("77")
    check("MIXER: a Q-link change leaves the OLEDs alone", not has(sent, "Q12"))
    nt[1].Name.value = "Lead"; sent = {}; for _ = 1, 4 do ForceLink.HandleTimer() end
    check("MIXER: value view ends, a rename on the MPC shows", has(sent, cmd("qname 2 PAN Lead|39|1")))
    check("MIXER: its LED does not flicker", not has(sent, "CC 11 1"))
    calls, sent = {}, {}
    N(0, 0x0B)                                                   -- MIXER again: back to the Q-links
    check("MIXER off: Q-links mapped again, OLED 1 = Q-link", has(calls, "qlink 16->") and has(sent, "qname 1 Q"))
    local before = nt[0].Volume.value
    ForceLink.HandleMIDICC(0, 0x10, 1)
    check("MIXER off: knob CCs no longer move the volume", nt[0].Volume.value == before)
    ForceLink.HandleMIDINoteOff(0, 0x0B, 0)
    mpc.tracks.normalTracks = saved
end

-- OnUnload / OnLoad: MPC keeps mappings and listeners across OnUnload and calls OnLoad again on reconnection (Akai's
-- script-lifecycle.md), so OnUnload has to undo everything and a second OnLoad must not stack listeners
do
    local sm = ForceLink.mappings.script
    local sysexOn, ccRemoved, reset = true, false, false
    sm.SetHandleSysex = function(v) sysexOn = v end
    sm.RemoveCCToScript = function(ch, cc) ccRemoved = ch == 0 and cc == 0x64 end
    ForceLink.ResetControls = function() reset = true end
    N(0, 0x04)                                                    -- NOTE mode on: pad quadrants mapped
    local p = clips[0][1].State
    local before = #p.fns
    ForceLink.OnUnload()
    check("unload: clip listeners removed", #p.fns == 0 and #qlinks[0].TargetName.fns == 0)
    local left = 0
    for k, v in pairs(padmap) do if v == "script" or tostring(k):sub(1, 4) == "c16:" then left = left + 1 end end
    check("unload: script note mappings removed", left == 0)
    check("unload: sysex off, encoder CC removed, direct mappings reset", sysexOn == false and ccRemoved and reset)
    ForceLink.OnLoad()
    check("reload: one listener per clip property again, not two", #p.fns == before and before > 0)
    check("reload: sysex handled again", sysexOn == true)
end

print(fails == 0 and "ALL OK" or "FAILURES")
os.exit(fails == 0 and 0 or 1)
