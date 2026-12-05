-- FarmHand Telemetry :: Commands
--
-- Executes a command from the plugin against the game, WITHOUT keystrokes, so it
-- is immune to the user's keybindings. Two mechanisms, verified 21 Jul 2026:
--   1. DIRECT function call on the controlled vehicle (startMotor, setCruiseControlMaxSpeed, ...)
--   2. Named INPUTACTION raised via the vehicle's registered action event (LOWER_IMPLEMENT, TOGGLE_AI, ...)
--
-- Direct is preferred where a function exists (exact state, e.g. cruise = exactly 15).
-- Named actions cover the rest and run the game's own bound callback regardless of key.
--
-- A command is { name = "cruiseSet", value = 15 }. The name maps to a handler here.

FarmHandCommands = {}

local function log(fmt, ...)
    local ok, msg = pcall(string.format, fmt, ...)
    print("[FarmHand] CMD " .. (ok and msg or tostring(fmt)))
end

local dumpedStructure = {}
local dumpedActions = {}

--- When a named action can't be found on the vehicle, dump EVERY action name the
--- vehicle actually has registered. Ground truth for the real InputAction names
--- (LOWER_IMPLEMENT vs IMPLEMENT_LOWER, etc.) instead of guessing.
---
--- Reads the name straight off each event entry (entry.actionName): FS25's
--- InputAction resolves names through a metatable, so pairs(InputAction) yields
--- nothing and reversing it would report zero. Dumps once PER missing name, so
--- the list is captured at the moment that specific action is pressed.
-- Resolve an actionEvents entry to the input action NAME it represents.
-- Shared by the dump and by raiseActionOn: they used to resolve differently,
-- which is how an action could be listed as registered and still not be found.
local function entryActionName(entry)
    local n = nil
    if type(entry) == "table" then
        n = entry.actionName
        if n == nil and g_inputBinding ~= nil and g_inputBinding.events ~= nil then
            local ev = g_inputBinding.events[entry.actionEventId or entry[1]]
            if type(ev) == "table" then n = ev.actionName end
        end
    elseif (type(entry) == "string" or type(entry) == "number")
        and g_inputBinding ~= nil and g_inputBinding.events ~= nil then
        local ev = g_inputBinding.events[entry]
        if type(ev) == "table" then n = ev.actionName end
    end
    return n
end

--- The human-readable text FS itself shows for an action event, if any.
---
--- Same shape as entryActionName above, reading contextDisplayText instead of
--- actionName. That is the string the game puts in its own F1 help bar, so where
--- it is filled in it is exactly what the player already reads in game.
---
--- DIAGNOSTIC ONLY for now (3 Sep 2026): the question is whether FS populates it
--- for IMPLEMENT_EXTRA / EXTRA2 / EXTRA3, whose deck keys are stuck reading
--- "Function 1/2/3" because what they do is entirely machine-defined. Registered
--- is not the same as populated, and this whole plugin has been bitten twice
--- this week by assuming an API answers - so it gets dumped and READ before
--- anything is built on it.
local function entryDisplayText(entry)
    local t = nil
    if type(entry) == "table" then
        t = entry.contextDisplayText
        if t == nil and g_inputBinding ~= nil and g_inputBinding.events ~= nil then
            local ev = g_inputBinding.events[entry.actionEventId or entry[1]]
            if type(ev) == "table" then t = ev.contextDisplayText end
        end
    elseif (type(entry) == "string" or type(entry) == "number")
        and g_inputBinding ~= nil and g_inputBinding.events ~= nil then
        local ev = g_inputBinding.events[entry]
        if type(ev) == "table" then t = ev.contextDisplayText end
    end
    if type(t) ~= "string" or t == "" then return nil end
    return t
end

--- JSON-escape a string. Local rather than borrowed from Collectors: this is
--- localised GAME text on a machine that may be modded, so it can contain a
--- quote or a backslash, and one unescaped character corrupts the whole frame
--- for every key on the deck. Cross-file load order is not worth risking for it.
local function jsonEsc(str)
    str = tostring(str)
    str = str:gsub("%\\", "\\\\"):gsub('"', '\\"'):gsub("\n", " "):gsub("\r", "")
    return str
end

local dumpedDisplayText = {}

--- Log actionName -> contextDisplayText once per distinct pair, for the actions
--- whose deck label is generic. Once per pair, so driving around does not flood
--- the log the way a per-frame dump would.
local function noteDisplayText(name, text)
    local key = tostring(name) .. "=" .. tostring(text)
    if dumpedDisplayText[key] then return end
    dumpedDisplayText[key] = true
    log("LABEL %s -> %s", tostring(name), text == nil and "(none)" or ('"' .. text .. '"'))
end

local function dumpRegisteredActions(vehicle, missingName)
    if dumpedActions[missingName] then return end
    dumpedActions[missingName] = true
    local names, seen = {}, {}
    pcall(function()
        for specName, spec in pairs(vehicle) do
            if type(specName) == "string" and specName:sub(1, 5) == "spec_" and type(spec) == "table" then
                local ae = spec.actionEvents
                if type(ae) == "table" then
                    for id, entry in pairs(ae) do
                        local n = nil
                        if type(entry) == "table" then
                            n = entry.actionName
                            -- indirect form: entry points into g_inputBinding.events
                            if n == nil and g_inputBinding ~= nil and g_inputBinding.events ~= nil then
                                local ev = g_inputBinding.events[entry.actionEventId or entry[1]]
                                if type(ev) == "table" then n = ev.actionName end
                            end
                        elseif (type(entry) == "string" or type(entry) == "number")
                            and g_inputBinding ~= nil and g_inputBinding.events ~= nil then
                            local ev = g_inputBinding.events[entry]
                            if type(ev) == "table" then n = ev.actionName end
                        end
                        n = n or ("id#" .. tostring(id))
                        if not seen[n] then seen[n] = true; names[#names + 1] = n end
                    end
                end
            end
        end
    end)
    table.sort(names)
    log("ACTIONS missing '%s' -- vehicle has %d registered: %s", tostring(missingName), #names, table.concat(names, ", "))
end

--- Dump the actual shape of one action-event entry, once, so we stop guessing.
-- Keyed by ACTION NAME. It used to be one global boolean, so the first action
-- to reach it printed and every later one stayed invisible - which is why cut
-- length's own entry shape was never once logged across four attempts to fix it
-- (3 Aug).
local function dumpActionEventStructure(entry, eventId, resolved, actionName)
    local key = actionName or "?"
    if dumpedStructure[key] then return end
    dumpedStructure[key] = true
    log("STRUCT for %s", key)
    log("STRUCT entry type=%s value=%s", type(entry), tostring(entry))
    if type(entry) == "table" then
        local ek = {}
        for k, v in pairs(entry) do ek[#ek+1] = string.format("%s:%s", tostring(k), type(v)) end
        log("STRUCT entry keys: %s", table.concat(ek, ", "))
    end
    if type(resolved) == "table" then
        local keys = {}
        for k, v in pairs(resolved) do keys[#keys+1] = string.format("%s:%s", tostring(k), type(v)) end
        log("STRUCT resolved-event keys: %s", table.concat(keys, ", "))
    end
    log("STRUCT g_inputBinding.events present=%s  resolved=%s",
        tostring(g_inputBinding ~= nil and g_inputBinding.events ~= nil), type(resolved))
end

--- Last resort: fire straight from the game's own dispatch table.
--
-- spec.actionEvents entries come in several shapes and a Volvo EC250DL uses one
-- we could not reach a callback through, even after finding the right entry by
-- name (in-game, 3 Aug). g_inputBinding.events is the table the game ITSELF walks
-- when a key is pressed, so an event living there is by definition callable.
local function raiseFromInputBinding(actionName, targetObj, tapRelease)
    local raised = false
    pcall(function()
        if g_inputBinding == nil or g_inputBinding.events == nil then return end
        -- Fire it on ITS OWN target, whatever that is.
        --
        -- The first version required ev.targetObject to be the vehicle, and that
        -- is exactly why cut length still did nothing on a Volvo EC250DL: the
        -- action belongs to the HARVESTER HEAD, not the machine carrying it, so
        -- the one callable event was skipped every time (in-game, 3 Aug).
        --
        -- An event sitting in g_inputBinding.events with a callback is one the
        -- game would run for a key press right now. Its own targetObject is by
        -- definition the right receiver.
        local matches = 0
        for _, ev in pairs(g_inputBinding.events) do
            if type(ev) == "table" and ev.actionName == actionName then
                matches = matches + 1
                if type(ev.callback) == "function" then
                    local target = ev.targetObject or targetObj
                    ev.callback(target, actionName, 1, nil, false)
                    if tapRelease then ev.callback(target, actionName, 0, nil, false) end
                    log("CMD raised '%s' via g_inputBinding.events", actionName)
                    raised = true
                    return
                end
            end
        end
        if matches > 0 then
            log("CMD '%s': %d event(s) in g_inputBinding.events but none callable", actionName, matches)
        end
    end)
    return raised
end

-- Raise a named InputAction on the vehicle OR one of its attached implements.
--- Rebind-proof: invokes the same callback the game would run for that action,
--- whatever key is bound to it. The action can be registered on the IMPLEMENT
--- (e.g. a trailer's TOGGLE_TIPSTATE) rather than the tractor, so search both.
---
--- FS25 stores spec.actionEvents[actionId] as an event ID (string), and the real
--- event table (with .callback / .targetObject) lives in g_inputBinding.events.
---
--- Digital actions differ in how they treat the release, VERIFIED in-game:
---   - Simple toggles (TOGGLE_WORK_LIGHT_*, LOWER_*, beacon, fold): the callback
---     flips state on EVERY call, so press+release = two flips = nothing. These
---     need press ONLY -> one call, one toggle.
---   - Tap/hold (TOGGLE_AI): must send press(1)+release(0) or the held input trips
---     the hold branch and opens the AI menu. Hence the tapRelease flag.
---   - One-shot (ATTACH/DETACH/HONK): act on press, ignore release; press-only fine.

--- Fire the action on ONE object if registered there. Returns raised, found.
-- Every callbackState registered under this action name, once per name.
-- Direction-carrying actions register the same name twice; this says so.
local dumpedStates = {}
local function dumpActionStates(obj, actionName)
    if dumpedStates[actionName] then return end
    dumpedStates[actionName] = true
    local found = {}
    pcall(function()
        for specName, spec in pairs(obj) do
            if type(specName) == "string" and specName:sub(1, 5) == "spec_" and type(spec) == "table" then
                for _, entry in pairs(spec.actionEvents or {}) do
                    local ok, n = pcall(entryActionName, entry)
                    if ok and n == actionName then
                        local ev = nil
                        if type(entry) == "table" and g_inputBinding ~= nil and g_inputBinding.events ~= nil then
                            ev = g_inputBinding.events[entry.actionEventId or entry[1]]
                        end
                        if type(ev) == "table" then
                            found[#found + 1] = string.format("%s(state=%s)", specName, tostring(ev.callbackState))
                        end
                    end
                end
            end
        end
    end)
    log("CMD '%s' registered %d time(s): %s", actionName, #found, table.concat(found, ", "))
end

local function raiseActionOn(obj, actionName, actionId, tapRelease, stateOverride)
    local raised, found = false, false
    pcall(function()
        for specName, spec in pairs(obj) do
            if type(specName) == "string" and specName:sub(1, 5) == "spec_" and type(spec) == "table" then
                local ae = spec.actionEvents
                -- The table is keyed by the action id MOST of the time, but not
                -- always: a Volvo EC250DL registers TOGGLE_CUT_LENGTH_BACK under
                -- a key that is not InputAction.TOGGLE_CUT_LENGTH_BACK, so the
                -- direct lookup missed while the diagnostic dump - which scans
                -- and resolves NAMES - listed it plainly (in-game, 3 Aug: "cut
                -- length doesn't appear to do anything").
                --
                -- So: try the id, then fall back to finding the entry whose
                -- resolved name matches. Name is the thing we actually mean.
                local entry = nil
                if type(ae) == "table" then
                    entry = ae[actionId]
                    if entry == nil then
                        for _, candidate in pairs(ae) do
                            -- per-candidate pcall: the scan used to sit inside ONE
                            -- pcall, so a single odd entry aborted the search for
                            -- every remaining spec, silently.
                            local okName, name = pcall(entryActionName, candidate)
                            if okName and name == actionName then
                                entry = candidate
                                break
                            end
                        end
                    end
                end
                if entry ~= nil then
                    found = true
                    log("CMD '%s': entry located in %s", actionName, specName)
                    local event = nil
                    if type(entry) == "table" then
                        if type(entry.callback) == "function" then
                            event = entry
                        elseif entry.actionEventId ~= nil and g_inputBinding.events ~= nil then
                            event = g_inputBinding.events[entry.actionEventId]
                        elseif entry[1] ~= nil and g_inputBinding.events ~= nil then
                            event = g_inputBinding.events[entry[1]]
                        end
                    elseif (type(entry) == "string" or type(entry) == "number") and g_inputBinding.events ~= nil then
                        event = g_inputBinding.events[entry]
                    end
                    dumpActionEventStructure(entry, entry, event, actionName)
                    if type(event) == "table" and type(event.callback) == "function" then
                        local target = event.targetObject or obj
                        -- callback(self, actionName, inputValue, callbackState, isAnalog)
                        --
                        -- callbackState is NOT optional. The event carries one
                        -- (TOGGLE_CUT_LENGTH_BACK's is how the game tells the
                        -- single handler which DIRECTION to step), and passing
                        -- nil made the handler throw. The throw then vanished
                        -- into the pcall wrapping this whole loop, so a callback
                        -- that errored looked exactly like an action that was
                        -- never found - four rounds of chasing the wrong thing
                        -- (in-game, 3 Aug).
                        -- One action, two directions. FS25 has no forward
                        -- counterpart to TOGGLE_CUT_LENGTH_BACK - the game's own
                        -- key steps UP while ours stepped DOWN - so direction has
                        -- to live in callbackState, and the machine may register
                        -- the same action name more than once. List what exists
                        -- before choosing (in-game, 3 Aug).
                        dumpActionStates(obj, actionName)
                        local state = stateOverride
                        if state == nil then state = event.callbackState end
                        local okCall, err = pcall(function()
                            event.callback(target, actionName, 1, state, false)
                            if tapRelease then event.callback(target, actionName, 0, state, false) end
                        end)
                        if okCall then
                            raised = true
                            return
                        end
                        -- Never silent: a handler that rejects our arguments is a
                        -- different problem from an action we cannot find.
                        log("CMD '%s' callback ERRORED: %s", actionName, tostring(err))
                    end
                end
            end
        end
    end)
    return raised, found
end

local function raiseAction(vehicle, actionName, tapRelease, stateOverride)
    if vehicle == nil or g_inputBinding == nil or InputAction == nil then return false end

    -- vehicle first, then each attached implement (the action can live on the
    -- implement -- e.g. a trailer's tip action -- not the tractor root).
    local objs = { vehicle }
    pcall(function()
        if vehicle.getAttachedImplements then
            for _, imp in ipairs(vehicle:getAttachedImplements()) do
                if type(imp.object) == "table" then objs[#objs + 1] = imp.object end
            end
        end
    end)

    -- actionId may be nil (a name InputAction does not know); raiseActionOn now
    -- falls back to matching by NAME, so run it regardless.
    local actionId = InputAction[actionName]
    for _, obj in ipairs(objs) do
        if raiseActionOn(obj, actionName, actionId, tapRelease, stateOverride) then return true end
    end
    -- Nothing callable in the specs: try the game's own dispatch table before
    -- giving up.
    if raiseFromInputBinding(actionName, vehicle, tapRelease) then return true end

    -- Not fired (unknown name OR not registered on any object): dump each
    -- candidate's real registered action names so we can see the true name and
    -- which object owns it. Once per (name, object-index).
    for i, obj in ipairs(objs) do
        dumpRegisteredActions(obj, actionName .. "@" .. i)
    end
    return false
end

-- ------------------------------------------------------------------ axes
--
-- Loader and crane joints are ANALOG inputs, not toggles. VERIFIED 22 Jul from
-- an in-game dump: every driven joint in spec_cylindered.movingTools carries its
-- own axis action name (AXIS_FRONTLOADER_ARM, AXIS_CRANE_ARM2, ...), and those
-- are registered action events like any other.
--
-- So we drive the game's OWN axis callback rather than writing joint angles
-- directly. Writing curRot would be instant and precise, but a loader has slave
-- joints that follow the driven one (the Schäffer's tools 2 and 4 have no axis
-- of their own), plus sound and network sync hang off the normal path. Feeding
-- the real input keeps all of that working for free.
--
-- Movement is time-based: the engine integrates the axis value each frame. A
-- dial tick therefore becomes a short HOLD, and spinning the dial holds longer,
-- which is what makes a dial feel proportional instead of steppy.

local activePulses = {}
local loggedSlots = {}   -- slot -> already reported, so a dial does not spam the log

--- Joint slots, resolved to whichever axis action the machine actually
--- registers.
---
--- VERIFIED 22 Jul, from a registered-action dump on a Schäffer 23E wheel
--- loader: its moving tools DECLARE AXIS_FRONTLOADER_ARM / _TOOL, but the
--- actions it registers are AXIS_CRANE_ARM, ARM2, ARM3, TOOL, TOOL2. The
--- declared name in the vehicle XML is not the bound input action, so driving
--- the declared name hits nothing.
---
--- Hence slots rather than names: a profile says "arm" and works on a wheel
--- loader, a tractor with a front loader, and an excavator alike. Shipping raw
--- axis names would mean a profile that only fits the machine it was built on.
--- Each slot lists the LOADER name before the CRANE one so a machine that
--- registers both resolves to its own family first. Widened 30 Jul from the
--- game's own binding text (l10n input_AXIS_* keys): the old table reached only
--- AXIS_CRANE_ARM2/3 and CRANE_TOOL2/3, so a telehandler's extend
--- (FRONTLOADER_ARM2), a loader's grab (FRONTLOADER_TOOL2) and a knuckle
--- crane's telescope (CRANE_ARM4) could not be driven at all.
local AXIS_SLOTS = {
    arm   = { names = { "AXIS_FRONTLOADER_ARM", "AXIS_CRANE_ARM" },     kind = "ARM",  ord = 1 },
    arm2  = { names = { "AXIS_FRONTLOADER_ARM2", "AXIS_CRANE_ARM2" },   kind = "ARM",  ord = 2 },
    arm3  = { names = { "AXIS_CRANE_ARM3" },                            kind = "ARM",  ord = 3 },
    arm4  = { names = { "AXIS_CRANE_ARM4" },                            kind = "ARM",  ord = 4 },
    tool  = { names = { "AXIS_FRONTLOADER_TOOL", "AXIS_CRANE_TOOL" },   kind = "TOOL", ord = 1 },
    tool2 = { names = { "AXIS_FRONTLOADER_TOOL2", "AXIS_CRANE_TOOL2" }, kind = "TOOL", ord = 2 },
    tool3 = { names = { "AXIS_FRONTLOADER_TOOL3", "AXIS_CRANE_TOOL3" }, kind = "TOOL", ord = 3 },
}

--- Slot order for reporting, so the plugin sees arms then tools in machine order.
local AXIS_SLOT_ORDER = { "arm", "arm2", "arm3", "arm4", "tool", "tool2", "tool3" }

--- Turn one actionEvents entry into the live event table (with .callback).
local function resolveEvent(entry)
    local ev = nil
    pcall(function()
        if type(entry) == "table" then
            if type(entry.callback) == "function" then
                ev = entry
            elseif g_inputBinding ~= nil and g_inputBinding.events ~= nil then
                ev = g_inputBinding.events[entry.actionEventId or entry[1]]
            end
        elseif g_inputBinding ~= nil and g_inputBinding.events ~= nil then
            ev = g_inputBinding.events[entry]
        end
    end)
    return ev
end

--- Resolve a named action's live event table on one object.
---
--- Looks up by action id FIRST, then falls back to matching each registered
--- event's own actionName. The fallback exists because keying is not guaranteed:
--- an axis registered by Cylindered need not sit at actionEvents[actionId], and
--- a lookup that only tries one shape fails silently on the other.
local function findEvent(obj, actionId, actionName)
    local found = nil
    pcall(function()
        for specName, spec in pairs(obj) do
            if type(specName) == "string" and specName:sub(1, 5) == "spec_" and type(spec) == "table" then
                local ae = spec.actionEvents
                if type(ae) == "table" and actionId ~= nil and ae[actionId] ~= nil then
                    found = resolveEvent(ae[actionId])
                    if found ~= nil then return end
                end
            end
        end
    end)
    if found ~= nil then return found end

    -- Fallback: scan every registered event and match on its NAME.
    pcall(function()
        for specName, spec in pairs(obj) do
            if type(specName) == "string" and specName:sub(1, 5) == "spec_" and type(spec) == "table" then
                local ae = spec.actionEvents
                if type(ae) == "table" then
                    for _, entry in pairs(ae) do
                        local ev = resolveEvent(entry)
                        local n = nil
                        if type(entry) == "table" then n = entry.actionName end
                        if n == nil and type(ev) == "table" then n = ev.actionName end
                        if n == actionName and ev ~= nil then
                            found = ev
                            return
                        end
                    end
                end
            end
        end
    end)
    return found
end

--- Which joint slots the machine in the cab ACTUALLY has, and the axis action
--- each one resolved to.
---
--- The plugin needs this for two reasons. A profile is one layout across every
--- machine, so an ARM 3 dial lands on plenty of machines that have no third
--- joint - without this it moved nothing and said nothing, which reads as a
--- broken dial. And because a slot's meaning is the MACHINE's business (slot
--- `arm` is a crane's slew but a loader's lift), the resolved action name is the
--- only honest way to label the dial.
---
--- Cached per vehicle: findEvent walks every spec_ table, which is fine on a
--- vehicle change and wasteful at 4 Hz.
local jointCacheVehicle = nil
local jointCacheJson = "[]"


function FarmHandCommands.jointsJson(v)
    if v == nil then return "[]" end
    if v == jointCacheVehicle then return jointCacheJson end
    local out = {}
    pcall(function()
        for _, slotName in ipairs(AXIS_SLOT_ORDER) do
            local slot = AXIS_SLOTS[slotName]
            for _, actionName in ipairs(slot.names) do
                local id = nil
                pcall(function() id = InputAction[actionName] end)
                if findEvent(v, id, actionName) ~= nil then
                    out[#out + 1] = string.format('{"slot":"%s","axis":"%s"}', slotName, actionName)
                    break -- first family that answers owns the slot
                end
            end
        end
    end)
    jointCacheVehicle = v
    jointCacheJson = "[" .. table.concat(out, ",") .. "]"
    return jointCacheJson
end

local dumpedAxisEvent = false

--- Feed one analog sample to an axis.
---
--- isAnalog = true matters: the digital path treats any non-zero as a button.
---
--- callbackState matters MORE. FS stores it on the event at registration and
--- hands it back to the callback, and Cylindered uses it to know WHICH moving
--- tool an axis drives. Passing nil (as the digital actions do harmlessly) left
--- the handler with no tool to move: the callback ran, reported success, and
--- nothing happened. Take it from the event rather than inventing one.
local function fireAxis(obj, event, actionName, value)
    local ok = false
    pcall(function()
        if type(event) ~= "table" or type(event.callback) ~= "function" then return end
        local target = event.targetObject or obj

        if not dumpedAxisEvent then
            dumpedAxisEvent = true
            local keys = {}
            for k, val in pairs(event) do keys[#keys + 1] = string.format("%s:%s", tostring(k), type(val)) end
            table.sort(keys)
            log("AXIS EVENT '%s' fields: %s", actionName, table.concat(keys, ", "))
            log("AXIS EVENT callbackState=%s targetObject=%s",
                tostring(event.callbackState), tostring(event.targetObject ~= nil))
        end

        -- callback(self, actionName, inputValue, callbackState, isAnalog, isMouse)
        event.callback(target, actionName, value, event.callbackState, true, false)
        ok = true
    end)
    return ok
end

--- Find the moving tool a slot refers to, by the axis name the TOOL declares.
---
--- This is the second route to the same joint, and the more dependable one: the
--- declared name lives on the tool itself, so it does not depend on how the
--- machine happened to register its inputs (a wheel loader declares
--- FRONTLOADER and registers CRANE).
--- @param names exact axis names to try first
--- @param kind  "ARM" or "TOOL" — the joint family
--- @param ord   which joint of that family (1 = first)
local function findMovingTool(obj, names, kind, ord)
    local hit = nil
    pcall(function()
        local sc = obj.spec_cylindered
        if sc == nil or type(sc.movingTools) ~= "table" then return end

        -- 1. exact match on the axis the tool declares
        for _, t in ipairs(sc.movingTools) do
            local declared = tostring(t.axisActionIndex or t.axis or "")
            for _, n in ipairs(names) do
                if declared == n then hit = t return end
            end
        end

        -- 2. STRUCTURAL fallback: match on the family in the name and the order
        --    the joints are declared. FS names axes <PREFIX>_ARM / _TOOL, and
        --    only the prefix varies by machine (FRONTLOADER, CRANE, or whatever
        --    a mod invents). Matching the suffix and position means an unknown
        --    machine still works instead of failing silently, which is how the
        --    exact-name approach failed on the very first loader we tried.
        if kind == nil then return end
        local lowest, lowestN = nil, nil
        for _, t in ipairs(sc.movingTools) do
            local declared = tostring(t.axisActionIndex or t.axis or ""):upper()
            -- The ordinal is IN the name (ARM, ARM2, ARM3), so read it rather
            -- than counting declaration order: a machine that declares ARM2 but
            -- no ARM would otherwise hand its second arm to the first slot.
            local tail = declared:match(kind .. "(%d*)$")
            if tail ~= nil then
                local n = tonumber(tail) or 1
                if n == ord then hit = t return end
                if lowestN == nil or n < lowestN then lowest, lowestN = t, n end
            end
        end

        -- VERIFIED 22 Jul on a Volvo EC250DL: its bucket is TOOL2 and it has no
        -- TOOL1 at all. A shipped profile cannot know that per machine, so the
        -- FIRST slot of a family falls back to the lowest joint that exists.
        -- Only slot 1 does this: letting slot 2 fall back as well would point
        -- two dials at the same joint, which is worse than one dead dial.
        if ord == 1 then hit = lowest end
    end)
    return hit
end

local dumpedMove = false

--- Apply an input value to a moving tool the way the engine's own update does:
--- `move` is what updateMovingTools integrates each frame.
local function driveTool(obj, tool, value)
    local ok = false
    pcall(function()
        -- Respect the tool's invertAxis flag. The game's INPUT system applies it
        -- so that "rotate right" always goes right; we set `move` directly, which
        -- is downstream of that, so without this the dial is backwards on every
        -- joint the game marks inverted (typically the horizontal slew of an
        -- excavator or crane). VERIFIED 23 Jul: EC250DL arm rotation was reversed.
        if tool.invertAxis == true then value = -value end
        tool.move = value
        if not dumpedMove then
            dumpedMove = true
            log("MOVE tool set move=%.2f invertAxis=%s (rotMin=%s rotMax=%s)",
                value, tostring(tool.invertAxis), tostring(tool.rotMin), tostring(tool.rotMax))
        end
        -- Keep the visual/network side in step; both are guarded because a
        -- machine without the trans/rot pair may not define every helper.
        if Cylindered ~= nil and type(Cylindered.setDirty) == "function" then
            Cylindered.setDirty(obj, tool)
        end
        if type(obj.raiseDirtyFlags) == "function" and obj.spec_cylindered ~= nil then
            obj:raiseDirtyFlags(obj.spec_cylindered.cylinderedDirtyFlag)
        end
        ok = true
    end)
    return ok
end

--- Called every frame from the telemetry update so a pulse can span frames.
-- A list row to bring into view over the next few frames (see selectPriceRow).
local pendingScroll = nil

--- Where a list cell sits against the list's view, from SmoothListElement's
--- own fields (FS25 source: sections[s].itemOffsets, viewOffset,
--- targetViewOffset, contentSize, absSize[lengthAxis], isMovingToTarget).
--- Returns whether it is in view, the offset that would centre it, and a line
--- for the log.
local function listCellPlacement(list, s, i)
    local sec = list.sections[s]
    local start = sec.itemOffsets[i]
    local nextStart = sec.itemOffsets[i + 1]
    local stop = nextStart or sec.endOffset or start
    local viewSize = list.absSize[list.lengthAxis]
    local view = list.viewOffset
    local inView = start >= view and stop <= view + viewSize
    local maxOffset = math.max(0, (list.contentSize or 0) - viewSize)
    local centre = math.max(0, math.min(maxOffset, start - (viewSize - (stop - start)) / 2))
    local info = string.format("cell %.4f-%.4f view %.4f+%.4f target %s content %s moving %s",
        start, stop, view, viewSize, tostring(list.targetViewOffset), tostring(list.contentSize), tostring(list.isMovingToTarget))
    return inView, centre, info
end

function FarmHandCommands.updatePulses(dtMs)
    if pendingScroll ~= nil then
        local p = pendingScroll
        p.frames = p.frames - 1
        -- fast = true: SmoothListElement:makeCellVisible(section, index, fast)
        -- jumps with scrollTo instead of handing the move to the list's own
        -- per-frame smoothing (FS22 and FS25 source). The smooth path is what
        -- setSelectedItem takes, and it never moved the view in game (22 Oct).
        pcall(function() p.list:makeCellVisible(p.s, p.i, true) end)
        -- Still out of view: place it from the list's own offsets, centred.
        -- UNPROVEN in game; the log line below says what the list held.
        local ok, inView, centre, info = pcall(listCellPlacement, p.list, p.s, p.i)
        if ok and not inView then
            pcall(function() p.list:scrollTo(centre, true) end)
        end
        if p.first or p.frames <= 0 then
            p.first = false
            log("openPrices: scroll %s: %s", p.frames <= 0 and "after" or "before",
                ok and tostring(info) or ("unreadable: " .. tostring(inView)))
        end
        if p.frames <= 0 then pendingScroll = nil end
    end
    for i = #activePulses, 1, -1 do
        local p = activePulses[i]
        p.remain = p.remain - (dtMs or 0)
        local value = p.remain > 0 and p.value or 0

        -- Drive the tool directly when we found one; otherwise fall back to the
        -- registered input callback.
        if p.tool ~= nil then
            driveTool(p.obj, p.tool, value)
        else
            fireAxis(p.obj, p.event, p.action, value)
        end

        -- Zero on the way out, or the joint keeps travelling forever.
        if p.remain <= 0 then table.remove(activePulses, i) end
    end
end

--- Select the first camera that is inside (or outside) the cab.
--- Falls back to cycling when a vehicle has no camera of that kind, so the key
--- still does something rather than dying silently.
local function setCameraWhere(vehicle, wantInside)
    local ok = false
    pcall(function()
        local se = vehicle.spec_enterable
        local cams = se ~= nil and se.cameras or nil
        if cams == nil or #cams == 0 then return end
        for i, cam in ipairs(cams) do
            if (cam.isInside == true) == wantInside then
                if type(vehicle.setActiveCameraIndex) == "function" then
                    vehicle:setActiveCameraIndex(i)
                    ok = true
                end
                return
            end
        end
    end)
    return ok
end

--- Raise an action that is NOT owned by a vehicle.
---
--- On-foot and session actions (build mode, hand tools, time scale, pause) are
--- registered globally rather than on a vehicle spec, so the vehicle-first
--- search cannot see them. Match by name against the live event table.
---
--- VERIFIED 22 Jul from a full action dump: the player's own actions exist only
--- while out of the cab, which is why this looks at what is registered NOW
--- rather than at a fixed list.
-- Say what the global table ACTUALLY holds when a lookup misses.
--
-- raiseGlobal returning false is indistinguishable from the action not existing,
-- the callback being absent, and ev.actionName simply not being the field that
-- carries the name - three very different problems, one silent false (in-game,
-- 3 Aug: "on drive page, the 'prev' button does nothing", while the mod logged
-- only "no direct fn or action"). The vehicle-side dump has earned its keep
-- twice today; this is the same idea for the global table.
--- The action name behind a global input event, however it is stored.
--
-- ONE resolver, shared by the lookup and the dump, because when they disagreed
-- the dump was right and the lookup silently found nothing: SWITCH_VEHICLE and
-- SWITCH_VEHICLE_BACK were both in g_inputBinding.events, both with callbacks,
-- while raiseGlobal - which trusted ev.actionName alone - reported them missing
-- and Prev/Next did nothing (in-game, 3 Aug). ev.actionName is not the field.
--
-- This is the second time today a lookup and its own diagnostic used different
-- name resolution and the diagnostic was the honest one; entryActionName exists
-- for exactly this reason on the vehicle side.
local function globalEventName(ev)
    if type(ev) ~= "table" then return nil end
    if type(ev.actionName) == "string" then return ev.actionName end
    local idx = ev.actionIndex or ev.actionEventId
    if idx == nil or InputAction == nil then return nil end
    for k, v in pairs(InputAction) do
        if v == idx and type(k) == "string" then return k end
    end
    return nil
end

local dumpedGlobals = {}
local function dumpGlobalActions(missingName)
    if dumpedGlobals[missingName] then return end
    dumpedGlobals[missingName] = true
    local names, n, noCallback = {}, 0, 0
    pcall(function()
        if g_inputBinding == nil or g_inputBinding.events == nil then return end
        for _, ev in pairs(g_inputBinding.events) do
            if type(ev) == "table" then
                n = n + 1
                local nm = globalEventName(ev)
                if type(nm) == "string" then
                    if type(ev.callback) ~= "function" then
                        noCallback = noCallback + 1
                        nm = nm .. "(no cb)"
                    end
                    names[#names + 1] = nm
                end
            end
        end
    end)
    table.sort(names)
    log("GLOBAL missing '%s' -- %d event(s), %d named, %d without a callback: %s",
        missingName, n, #names, noCallback, table.concat(names, ", "))
end

local function raiseGlobal(actionName, tapRelease, inputValue)
    local found, raised = false, false
    pcall(function()
        if g_inputBinding == nil or g_inputBinding.events == nil then return end
        for _, ev in pairs(g_inputBinding.events) do
            if type(ev) == "table" and globalEventName(ev) == actionName and type(ev.callback) == "function" then
                found = true
                -- callbackState, NOT nil. The vehicle side learned this the hard
                -- way on cut length: FS handlers read the state as their argument
                -- (direction, index, which of a pair fired), and a nil there makes
                -- a handler either no-op or error. Passing what the event was
                -- REGISTERED with is the only defensible default.
                local st = ev.callbackState
                local target = ev.targetObject
                -- INNER pcall so a throwing callback is not mistaken for a missing
                -- action. Without it `raised` stayed false and the outer pcall ate
                -- the error, so "found it and it errored" printed the same
                -- "missing" dump as "never found it" - and the dump listed the
                -- action plainly, which is how prev/next stayed broken through two
                -- rounds of fixes (in-game, 3 Aug).
                -- inputValue is the PRESS/RELEASE half of the input, not a
                -- direction: FS hold-actions run while it is 1 and stop when it
                -- goes 0. Defaults to 1 so every existing caller is unchanged.
                local v = inputValue or 1
                local ok, err = pcall(function()
                    if target ~= nil then
                        ev.callback(target, actionName, v, st, false)
                        if tapRelease then ev.callback(target, actionName, 0, st, false) end
                    else
                        ev.callback(actionName, v, st, false)
                    end
                end)
                if ok then raised = true return end
                log("GLOBAL '%s' callback ERRORED (state=%s, target=%s): %s",
                    actionName, tostring(st), tostring(target ~= nil), tostring(err))
            end
        end
    end)
    if not raised then
        if found then
            log("GLOBAL '%s' was FOUND but every callback failed - see the errors above", actionName)
        else
            dumpGlobalActions(actionName)
        end
    end
    return raised
end

--- Try the vehicle first, then the global table. Covers actions that live in
--- either place depending on whether the player is in a cab.
local function raiseAny(vehicle, actionName, tapRelease, inputValue)
    -- A non-default inputValue only makes sense for the global path: the vehicle
    -- raiser has no hold-actions among our commands.
    if inputValue == nil and vehicle ~= nil and raiseAction(vehicle, actionName, tapRelease) then return true end
    return raiseGlobal(actionName, tapRelease, inputValue)
end

--- FS25's time-scale steps, matching the ones the game itself cycles through.
local TIME_STEPS = { 1, 2, 5, 15, 30, 60, 120 }

--- Step the time scale.
---
--- VERIFIED 22 Jul: INCREASE_TIMESCALE is registered as an input action but its
--- event carries NO callback (the game handles it internally), so raising it by
--- name does nothing at all. Set the value directly instead.
---
--- Reports which path worked the first time, because the setter's shape differs
--- between FS versions and a silent no-op here looks identical to a dead key.
local timeScaleReported = false

--- Read the current time scale, or nil.
local function readTimeScale()
    local cur = nil
    pcall(function() cur = tonumber(g_currentMission.missionInfo.timeScale) end)
    if cur == nil then pcall(function() cur = tonumber(g_currentMission.timeScale) end) end
    return cur
end

--- Nearest TIME_STEPS index to a value, so a scale another mod set cannot strand us.
local function nearestTimeStep(cur)
    local idx = 1
    for i, v in ipairs(TIME_STEPS) do
        if math.abs(v - cur) < math.abs(TIME_STEPS[idx] - cur) then idx = i end
    end
    return idx
end

--- Apply a time scale. ONE setter, shared by the step keys and the cycle key:
--- two copies of this would be two things to keep in step, and today has been a
--- long lesson in what happens when a duplicate drifts from its original.
local function setTimeScaleTo(target)
    local cur = readTimeScale()
    if cur ~= nil and target == cur then return true end
    local how = nil
    pcall(function()
        if type(g_currentMission.setTimeScale) == "function" then
            g_currentMission:setTimeScale(target)
            how = "setTimeScale"
        end
    end)
    if how == nil then
        pcall(function()
            g_currentMission.missionInfo.timeScale = target
            how = "missionInfo"
        end)
    end
    -- Confirm it actually took: writing a field the game ignores is the failure
    -- mode this whole command exists to avoid.
    local now = nil
    pcall(function() now = tonumber(g_currentMission.missionInfo.timeScale) end)
    if not timeScaleReported then
        timeScaleReported = true
        log("time scale: %s -> %s via %s (now reads %s)",
            tostring(cur), tostring(target), tostring(how), tostring(now))
    end
    return how ~= nil
end

--- Cycle the time scale, wrapping at the top.
--
-- This is what the Pause key became. Pause could not work from inside the mod at
-- all: pausing halts the mission update, so the mod stops ticking and the pipe
-- closes - the second press is never HEARD, and telemetry dies for the whole deck
-- until you unpause in-game (verified 3 Aug, the log goes silent and then
-- "stopping after 338 frames"). In-game note: "if it cant be resolved, im okay with
-- removing it and replacing it with a time-speed cycle that work just like the
-- dial for devices with no dials."
--
-- One key, one direction, wrapping - the press-only equivalent of the time dial,
-- for the decks that have no dials.
local function cycleTimeScale()
    local cur = readTimeScale()
    if cur == nil then
        log("time scale: could not read the current value")
        return false
    end
    -- wrap, rather than clamp: a single key must be able to get back to 1x
    local nextIdx = nearestTimeStep(cur) + 1
    if nextIdx > #TIME_STEPS then nextIdx = 1 end
    return setTimeScaleTo(TIME_STEPS[nextIdx])
end

local function stepTimeScale(dir)
    local cur = readTimeScale()
    if cur == nil then
        log("time scale: could not read the current value")
        return false
    end
    -- the step keys CLAMP; only the single cycle key wraps
    local idx = nearestTimeStep(cur)
    local nextIdx = math.max(1, math.min(#TIME_STEPS, idx + dir))
    return setTimeScaleTo(TIME_STEPS[nextIdx])
end

local function getControlled()
    local v = nil
    pcall(function() v = g_localPlayer ~= nil and g_localPlayer:getCurrentVehicle() or nil end)
    if v == nil then pcall(function() v = g_currentMission.controlledVehicle end) end
    return v
end

--- The controlled vehicle plus its directly-attached implements. Implement-
--- mediated actions (turn-on, pipe, discharge, fold) live on one of these, not
--- always the vehicle itself -- the lesson from lower/raise.
local function candidates(vehicle)
    local list = { vehicle }
    pcall(function()
        if vehicle.getAttachedImplements then
            for _, imp in ipairs(vehicle:getAttachedImplements()) do
                if type(imp.object) == "table" then list[#list + 1] = imp.object end
            end
        end
    end)
    return list
end


--- Open the in-game menu on a SPECIFIC page, so a telemetry key can drill into
--- the screen behind it (season -> crop calendar, herd -> animals).
--- VERIFIED 21 Jul: FS25 has no g_currentMission.inGameMenu. The menu is
--- g_gui.guis["InGameMenu"]; its `target` holds pageCalendar / pageAnimals /
--- pageContracts / pageProduction / pageMapOverview / pageStatistics, and
--- `goToPage` switches. Show the GUI first, then navigate, or the page resets.
--- (There is no pagePrices — prices are not their own screen.)
--- Toggling: pressing the SAME menu key again closes it, while a DIFFERENT menu
--- key switches page instead of closing. If we can't tell whether the menu is
--- open, this degrades to plain "open", which is the safe direction.
local lastMenuPage = nil
-- The Edge widget's menu taps OPEN a page, never close it: a tap on a widget is
-- "show me this", and closing the menu because it happened to be open already
-- reads as the tap failing. Set by execute for widget commands only; the
-- Stream Deck keys keep their toggle.
local openOnly = false

local function openMenuPage(pageField)
    local ok = false
    pcall(function()
        local gui = g_gui and g_gui.guis and g_gui.guis["InGameMenu"] or nil
        if gui == nil then return end
        local menu = gui.target
        if type(menu) ~= "table" then return end
        local page = menu[pageField]
        if page == nil then return end

        local isOpen = false
        pcall(function()
            if g_gui.currentGuiName ~= nil then
                isOpen = (g_gui.currentGuiName == "InGameMenu")
            elseif type(g_gui.getIsGuiVisible) == "function" then
                isOpen = g_gui:getIsGuiVisible()
            end
        end)

        if isOpen and lastMenuPage == pageField and not openOnly then
            g_gui:showGui("")   -- same key again: close
            lastMenuPage = nil
            ok = true
            return
        end

        if not isOpen then g_gui:showGui("InGameMenu") end
        if type(menu.goToPage) == "function" then menu:goToPage(page) end
        lastMenuPage = pageField
        ok = true
    end)
    return ok
end

--- Open the in-game PRICES view, optionally with a fill type preselected.
---
--- FS25 has NO pagePrices (confirmed by our 21 Jul dump AND by the FS25 script
--- source): FS22's separate Prices / Finances / Weather / Statistics pages were
--- collapsed into ONE page - pageStatistics (InGameMenuStatisticsFrame) - with
--- sub-tabs driven by a MultiTextOptionElement, `subCategoryPaging`.
--- So "open prices" = go to pageStatistics, then set that sub-tab.
---
--- The sub-tab's index lives in InGameMenuStatisticsFrame.SUB_CATEGORY, whose key
--- names are undocumented (stripped from the shipped source), so resolve it
--- defensively: the PRICES key, else any key mentioning price, else a header
--- title mentioning price. Returns nil rather than guessing an index, because a
--- wrong index silently lands the player on the wrong tab.
local function pricesSubCategory()
    local F = _G["InGameMenuStatisticsFrame"]
    if type(F) ~= "table" then return nil end
    local sub = F.SUB_CATEGORY
    if type(sub) == "table" then
        if type(sub.PRICES) == "number" then return sub.PRICES end
        for k, v in pairs(sub) do
            if type(k) == "string" and type(v) == "number" and string.find(string.upper(k), "PRICE", 1, true) then
                return v
            end
        end
    end
    if type(F.HEADER_TITLES) == "table" then
        for i, t in ipairs(F.HEADER_TITLES) do
            if type(t) == "string" and string.find(string.lower(t), "price", 1, true) then return i end
        end
    end
    return nil
end

--- Select the row for a fill type in the prices table.
--- The list is SECTIONED in FS25 (fillTypes[section][index], each entry carrying
--- name/pricePerLiter), unlike FS22's flat list.
local function selectPriceRow(page, wanted)
    if wanted == nil or wanted == "" then return false end
    local want = string.upper(wanted)
    local list = page.productList
    if type(page.fillTypes) ~= "table" or list == nil then return false end
    for s, section in ipairs(page.fillTypes) do
        if type(section) == "table" then
            for i, ft in ipairs(section) do
                local n = type(ft) == "table" and ft.name or nil
                if type(n) == "string" and string.upper(n) == want then
                    pcall(function() list:setSelectedItem(s, i) end)
                    -- setSelectedItem does not scroll: a crop low in the list was
                    -- selected (the station panel showed it) but off screen
                    -- (in-game, 22 Oct). It does ask for a scroll, but a SMOOTH one
                    -- that never moved the view in game, so the scroll is made
                    -- directly over the next few frames, after the page has laid
                    -- itself out (see updatePulses).
                    if type(list.makeCellVisible) == "function" then
                        pendingScroll = { list = list, s = s, i = i, frames = 10, first = true }
                    end
                    -- the station panel only repopulates from the selection
                    -- callback, which setSelectedItem may not raise
                    pcall(function() page:onListSelectionChanged(list, s, i) end)
                    log("openPrices: selected %s at section %d row %d", n, s, i)
                    return true
                end
            end
        end
    end
    log("openPrices: fill type '%s' not in the prices table", tostring(wanted))
    return false
end

--- The crop the prices view was last opened on, so a press can tell "close me"
--- from "show me this other one".
local lastPriceFill = nil

local function openPricesPage(fillTypeName)
    local ok = false
    pcall(function()
        local gui = g_gui and g_gui.guis and g_gui.guis["InGameMenu"] or nil
        local menu = gui ~= nil and gui.target or nil
        if type(menu) ~= "table" then return end
        local page = menu.pageStatistics
        if page == nil then log("openPrices: no pageStatistics") return end

        local isOpen = false
        pcall(function()
            if g_gui.currentGuiName ~= nil then isOpen = (g_gui.currentGuiName == "InGameMenu") end
        end)
        if isOpen and lastMenuPage == "pagePrices" and not openOnly then
            -- Already looking at prices. Pressing on a DIFFERENT crop means "show
            -- me that one", not "close" - the user scrubbed the dial to get here.
            -- Only a press on the SAME crop is the close half of the toggle.
            local same = (fillTypeName == nil and lastPriceFill == nil)
                or (fillTypeName ~= nil and lastPriceFill ~= nil
                    and string.upper(fillTypeName) == string.upper(lastPriceFill))
            if not same then
                pcall(function() if type(page.rebuildTable) == "function" then page:rebuildTable() end end)
                selectPriceRow(page, fillTypeName)
                lastPriceFill = fillTypeName
                ok = true
                return
            end
            g_gui:showGui("")
            lastMenuPage = nil
            lastPriceFill = nil
            ok = true
            return
        end
        if not isOpen then g_gui:showGui("InGameMenu") end

        -- Set the sub-tab BEFORE the page switch: goToPage calls onFrameOpen
        -- synchronously, and the frame builds its view from the current sub-tab.
        local sub = pricesSubCategory()
        if sub ~= nil and page.subCategoryPaging ~= nil then
            pcall(function() page.subCategoryPaging:setState(sub, true) end)
        else
            log("openPrices: could not resolve the PRICES sub-tab; opening statistics as-is")
        end
        if type(menu.goToPage) == "function" then menu:goToPage(page) end
        -- and again after, in case onFrameOpen restored its own last state
        if sub ~= nil and page.subCategoryPaging ~= nil then
            pcall(function() page.subCategoryPaging:setState(sub, true) end)
        end

        pcall(function() if type(page.rebuildTable) == "function" then page:rebuildTable() end end)
        pcall(function() selectPriceRow(page, fillTypeName) end)

        lastMenuPage = "pagePrices"
        lastPriceFill = fillTypeName
        ok = true
    end)
    return ok
end

--- Open the production screen ON a specific production point.
---
--- This is GIANTS' own pattern, not a hack: ProductionPoint:openMenu() does
--- exactly `showGui("InGameMenu")` + publish(GUI_INGAME_OPEN_PRODUCTION_SCREEN,
--- self), and the menu's handler does the page switch AND the selection. So we
--- only have to resolve the name the dial is showing back to its point, using
--- the SAME enumeration the telemetry collector uses (productionChainManager ->
--- getProductionPointsForFarmId -> owningPlaceable:getName), which is why the
--- names always match.
local lastProductionName = nil

local function findProductionPoint(name)
    if name == nil or name == "" then return nil end
    local want = string.upper(name)
    local pcm = g_currentMission ~= nil and g_currentMission.productionChainManager or nil
    if pcm == nil then return nil end
    local farmId = Farmhand ~= nil and Farmhand.farmId or nil
    local points = nil
    pcall(function() points = pcm:getProductionPointsForFarmId(farmId) end)
    if points == nil then return nil end
    for _, pp in pairs(points) do
        local n = nil
        pcall(function() if pp.owningPlaceable ~= nil then n = pp.owningPlaceable:getName() end end)
        if type(n) == "string" and string.upper(n) == want then return pp end
    end
    return nil
end

local function openProductionPage(name)
    -- No name (or an unresolvable one): fall back to the plain page open, which is
    -- still the right screen, just not focused.
    local pp = findProductionPoint(name)
    if pp == nil then
        if name ~= nil and name ~= "" then log("openProduction: '%s' is not one of our production points", tostring(name)) end
        lastProductionName = nil
        return openMenuPage("pageProduction")
    end

    local isOpen = false
    pcall(function()
        if g_gui.currentGuiName ~= nil then isOpen = (g_gui.currentGuiName == "InGameMenu") end
    end)
    -- Same rule as prices: while the screen is open, pressing a DIFFERENT item
    -- switches to it; only the same item again closes.
    if isOpen and lastMenuPage == "pageProduction" and not openOnly then
        if lastProductionName ~= nil and string.upper(lastProductionName) == string.upper(name) then
            g_gui:showGui("")
            lastMenuPage = nil
            lastProductionName = nil
            return true
        end
    elseif not isOpen then
        g_gui:showGui("InGameMenu")
    end

    local ok = false
    pcall(function()
        g_messageCenter:publish(MessageType.GUI_INGAME_OPEN_PRODUCTION_SCREEN, pp)
        ok = true
    end)
    if ok then
        lastMenuPage = "pageProduction"
        lastProductionName = name
        log("openProduction: focused '%s'", tostring(name))
    end
    return ok
end

--- Focus a row on a page whose frame keeps its own item array.
---
--- Unlike production (which has a published GUI_INGAME_OPEN_*_SCREEN message
--- that does the selecting for us), the animals and contracts frames only expose
--- a list element - so we have to find the array behind it and match by name.
--- The frames' internals are stripped from the shipped source, so this tries the
--- likely field names first and then falls back to scanning for ANY array whose
--- entries yield a name, logging whichever worked so the guessing can be
--- replaced with the real field once it is known.
local NAME_KEYS = { "name", "title", "progressTitle" }

local function itemName(it)
    if type(it) ~= "table" then return nil end
    for _, k in ipairs(NAME_KEYS) do
        local v = rawget(it, k)
        if type(v) == "string" and v ~= "" then return v end
    end
    local n = nil
    pcall(function() if type(it.getName) == "function" then n = it:getName() end end)
    if type(n) == "string" and n ~= "" then return n end
    -- husbandry rows wrap the placeable; contract rows wrap the mission
    for _, k in ipairs({ "placeable", "husbandry", "mission", "contract" }) do
        local sub = rawget(it, k)
        if type(sub) == "table" then
            local sn = itemName(sub)
            if sn ~= nil then return sn end
        end
    end
    return nil
end

--- Every candidate {array, fieldName} on a page, best guesses first.
local function itemArrays(page, preferred)
    local out = {}
    for _, k in ipairs(preferred) do
        local v = rawget(page, k)
        if type(v) == "table" and #v > 0 and itemName(v[1]) ~= nil then out[#out + 1] = { v, k } end
    end
    if #out == 0 then
        for k, v in pairs(page) do
            if type(k) == "string" and type(v) == "table" and #v > 0 and itemName(v[1]) ~= nil then
                out[#out + 1] = { v, k }
            end
        end
    end
    return out
end

local function focusListRow(page, listNames, preferredArrays, wanted, label)
    if wanted == nil or wanted == "" then return false end
    local want = string.upper(wanted)
    local list = nil
    for _, ln in ipairs(listNames) do
        local l = rawget(page, ln)
        if type(l) == "table" then list = l break end
    end
    if list == nil then log("%s: no list element on the page", label) return false end

    for _, pair in ipairs(itemArrays(page, preferredArrays)) do
        local arr, field = pair[1], pair[2]
        for i, it in ipairs(arr) do
            local n = itemName(it)
            if n ~= nil and string.upper(n) == want then
                pcall(function() list:setSelectedItem(1, i) end)
                pcall(function() if type(page.onListSelectionChanged) == "function" then page:onListSelectionChanged(list, 1, i) end end)
                log("%s: selected '%s' at row %d (from %s)", label, n, i, field)
                return true
            end
        end
    end
    log("%s: '%s' not found in any item array", label, tostring(wanted))
    return false
end

local lastListPageItem = nil

--- Shared opener for the pages that select by name: animals and contracts.
--- Open or close the in-game menu, whichever it is not.
--
-- The MENU input action opens it, but once it is up the menu owns the input
-- context and that action is no longer live, so a second press goes nowhere.
-- g_gui is the same thing the menu itself drives, and it answers in both
-- directions.
local function toggleInGameMenu()
    local ok = false
    pcall(function()
        if g_gui == nil or g_gui.guis == nil or g_gui.guis["InGameMenu"] == nil then return end
        local isOpen = false
        pcall(function() isOpen = (g_gui.currentGuiName == "InGameMenu") end)
        if isOpen then
            g_gui:showGui("")
            lastMenuPage = nil
        else
            g_gui:showGui("InGameMenu")
        end
        ok = true
    end)
    if not ok then log("menu: could not reach g_gui.guis.InGameMenu") end
    return ok
end

--- Toggle the game's pause state.
--
-- The setter's name has moved between FS versions and the community docs are not
-- reliable here, so try each candidate and SAY which one answered - the same
-- approach that settled the time-scale setter. Reporting the shape once means the
-- next FS update shows up as a log line rather than a dead key.
-- Pause needs the CURRENT state to toggle, and reading it is the hard half:
-- setManualPause(true) paused the game first press, then every later press asked
-- for `true` again because nothing we read reflected it (in-game, 3 Aug: "pause
-- only pauses, doesnt unpause"). So we probe every candidate, log what each one
-- actually held the first time, and fall back to remembering our own intent when
-- none of them answers - a toggle that alternates beats a toggle stuck on.
local pauseReported = false
local pauseIntent = false

local function readPaused(m)
    local seen = {}
    local found = nil
    local function note(name, v)
        seen[#seen + 1] = name .. "=" .. tostring(v)
        if found == nil and type(v) == "boolean" then found = v end
    end
    note("paused", m.paused)
    note("isPaused", m.isPaused)
    note("manualPause", m.manualPause)
    note("isManualPaused", m.isManualPaused)
    pcall(function() if type(m.getIsPaused) == "function" then note("getIsPaused()", m:getIsPaused()) end end)
    pcall(function() if type(m.getIsManualPaused) == "function" then note("getIsManualPaused()", m:getIsManualPaused()) end end)
    pcall(function() if g_time ~= nil and type(g_time.getIsPaused) == "function" then note("g_time:getIsPaused()", g_time:getIsPaused()) end end)
    return found, table.concat(seen, ", ")
end

local function togglePause()
    local ok = false
    pcall(function()
        local m = g_currentMission
        if m == nil then return end

        local paused, seen = readPaused(m)
        -- nothing readable: alternate on our own, so the key still toggles.
        -- Long-hand deliberately: `a and b or c` returns c whenever b is false,
        -- which here would ask to PAUSE every time we were already intending to,
        -- the same and/or trap that bit the fold state this morning.
        local want
        if paused == nil then want = not pauseIntent else want = not paused end

        if type(m.setManualPause) == "function" then
            m:setManualPause(want); ok = true
        elseif type(m.setPaused) == "function" then
            m:setPaused(want); ok = true
        elseif type(m.onToggleGamePaused) == "function" then
            m:onToggleGamePaused(); ok = true
        end

        if ok then pauseIntent = want end

        if not pauseReported then
            pauseReported = true
            log("PAUSE read [%s] -> paused=%s, asking for %s (ok=%s)",
                seen, tostring(paused), tostring(want), tostring(ok))
            if not ok then
                local names = {}
                for k, v in pairs(m) do
                    if type(k) == "string" and type(v) == "function" and string.find(string.lower(k), "pause") then
                        names[#names + 1] = k
                    end
                end
                table.sort(names)
                log("PAUSE no known setter. pause-ish functions: %s",
                    (#names > 0) and table.concat(names, ", ") or "(none)")
            end
        end
    end)
    -- last resort: the input action, which at least works while unpaused
    if not ok then return raiseGlobal("PAUSE", false) end
    return ok
end

local function openFocusedPage(pageField, listNames, preferredArrays, wanted, label)
    local ok = false
    pcall(function()
        local gui = g_gui and g_gui.guis and g_gui.guis["InGameMenu"] or nil
        local menu = gui ~= nil and gui.target or nil
        if type(menu) ~= "table" then return end
        local page = menu[pageField]
        if page == nil then log("%s: no %s", label, pageField) return end

        local isOpen = false
        pcall(function()
            if g_gui.currentGuiName ~= nil then isOpen = (g_gui.currentGuiName == "InGameMenu") end
        end)
        -- Same press rule as prices/production: a different item switches to it,
        -- the same item again closes.
        if isOpen and lastMenuPage == pageField and not openOnly then
            -- A key with NO item ("Jobs", "Animals") is a plain open/close, so a
            -- second press must close it - the same rule Shop and Map already
            -- follow. Requiring a matching item meant `same` was never true for
            -- those keys and the page just reopened forever (in-game, 3 Aug: "jobs
            -- should be the same style, but it doesnt. it gets stuck in jobs").
            local same = wanted == nil
                or (lastListPageItem ~= nil and string.upper(wanted) == string.upper(lastListPageItem))
            if same then
                g_gui:showGui("")
                lastMenuPage = nil
                lastListPageItem = nil
                ok = true
                return
            end
        elseif not isOpen then
            g_gui:showGui("InGameMenu")
        end

        if type(menu.goToPage) == "function" then menu:goToPage(page) end
        focusListRow(page, listNames, preferredArrays, wanted, label)
        lastMenuPage = pageField
        lastListPageItem = wanted
        ok = true
    end)
    return ok
end

--- Put the player straight into a specific owned vehicle, wherever it is.
---
--- VERIFIED 23 Jul: g_localPlayer:requestToEnterVehicle(vehicle) is the call.
--- It teleports the player in from anywhere, which is exactly the intent (skip
--- the walk). Found by trying the plausible APIs and logging which took.
local function enterVehicle(_, _, arg)
    local id = tonumber(arg)
    if id == nil then log("enterVehicle: no vehicle id") return false, "Not found" end

    local veh = nil
    pcall(function() veh = NetworkUtil.getObject(id) end)
    if type(veh) ~= "table" then log("enterVehicle: id %s did not resolve to a vehicle", tostring(id)) return false, "Not found" end

    -- Only ENTERABLE things have a cab. A plough or header resolves fine but is
    -- not something you sit in, so refuse rather than fire an enter request at
    -- an object the game never expects one for. (The plugin guards this too; the
    -- mod refuses regardless of who calls it.)
    if veh.spec_enterable == nil then
        log("enterVehicle: id %s is not enterable (no cab), ignoring", tostring(id))
        return false, "No cab"
    end
    if g_localPlayer == nil or type(g_localPlayer.requestToEnterVehicle) ~= "function" then
        log("enterVehicle: requestToEnterVehicle unavailable")
        return false, "Not available"
    end

    local name = "?"
    pcall(function() name = veh:getFullName() end)
    g_localPlayer:requestToEnterVehicle(veh)
    log("enterVehicle: entering '%s'", name)
    return true
end

local function adStateModule(v)
    local sm = nil
    pcall(function() sm = v.ad ~= nil and v.ad.stateModule or nil end)
    if type(sm) ~= "table" then return nil end
    return sm
end

local function adIsActive(v, sm)
    local active = false
    pcall(function()
        local m = sm or adStateModule(v)
        if m ~= nil and type(m.isActive) == "function" then
            active = m:isActive() == true
        end
    end)
    return active
end

local function adTry(sm, names, value)
    for _, name in ipairs(names) do
        local fn = sm[name]
        if type(fn) == "function" then
            local ok = false
            if value == nil then ok = pcall(fn, sm) else ok = pcall(fn, sm, value) end
            if ok then return true, name end
        end
    end
    return false, nil
end

local function autodriveSetTarget(v, value, arg)
    local sm = adStateModule(v)
    if sm == nil then return false, "Not available" end
    local target = arg or value
    if target == nil or target == "" then return false, "Not found" end

    local id = tonumber(target)
    local ok, method = false, nil
    if id ~= nil then
        ok, method = adTry(sm, { "setFirstMarkerByWayPointId", "setFirstMarker", "setTargetById" }, id)
    else
        ok, method = adTry(sm, { "setFirstMarkerByName", "setTargetByName", "setDestinationByName" }, tostring(target))
    end
    if not ok then return false, "Not available" end
    return true
end

local function autodriveSetUnloadTarget(v, value, arg)
    local sm = adStateModule(v)
    if sm == nil then return false, "Not available" end
    local target = arg or value
    if target == nil or target == "" then return false, "Not found" end

    local id = tonumber(target)
    local ok, method = false, nil
    if id ~= nil then
        ok, method = adTry(sm, { "setSecondMarkerByWayPointId", "setSecondMarker", "setDestinationById" }, id)
    else
        ok, method = adTry(sm, { "setSecondMarkerByName", "setDestinationByName" }, tostring(target))
    end
    if not ok then return false, "Not available" end
    return true
end

local function autodriveSetFillType(v, value, arg)
    local sm = adStateModule(v)
    if sm == nil then return false, "Not available" end
    local raw = arg or value
    if raw == nil or raw == "" then return false, "Fill type not found" end

    local fillIndex = tonumber(raw)
    if fillIndex == nil then
        pcall(function() fillIndex = g_fillTypeManager:getFillTypeIndexByName(tostring(raw):upper()) end)
    end
    if fillIndex == nil then return false, "Fill type not found" end

    local ok = adTry(sm, { "setFillType" }, fillIndex)
    if not ok then return false, "Not available" end
    return true
end

local function autodriveSetMode(v, value, arg)
    local sm = adStateModule(v)
    if sm == nil then return false, "Not available" end
    local raw = arg or value
    if raw == nil or raw == "" then return false, "Mode required" end

    local key = tostring(raw):lower():gsub("[-_ ]", "")
    local constants = type(_G.AutoDrive) == "table" and _G.AutoDrive or nil
    local modeValue = nil
    if constants ~= nil then
        if key == "drivetarget" or key == "driveto" or key == "goto" or key == "jedocile" then modeValue = constants.MODE_DRIVETO
        elseif key == "unload" or key == "deliver" or key == "vykladej" then modeValue = constants.MODE_UNLOAD
        elseif key == "load" or key == "loadandgo" or key == "nakladka" then modeValue = constants.MODE_LOAD
        elseif key == "deliverto" then modeValue = constants.MODE_DELIVERTO
        elseif key == "combine" or key == "combineunloader" or key == "kombajn" then modeValue = constants.MODE_COMBINE
        end
    end

    local ok, method = false, nil
    if modeValue ~= nil then ok, method = adTry(sm, { "setMode" }, modeValue) end
    if not ok then ok, method = adTry(sm, { "setModeByName", "setDriverModeByName", "setADModeByName", "setModeName" }, tostring(raw)) end
    if not ok then return false, "Not available" end
    return true
end

local function autodriveStart(v)
    local sm = adStateModule(v)
    if sm == nil then return false, "Not available" end
    if adIsActive(v, sm) then return true end

    local ok, method = adTry(sm, { "startAutoDrive", "start", "startDriving", "enableAutoDrive" }, nil)
    if not ok then ok, method = adTry(sm, { "setActive" }, true) end
    if not ok then
        pcall(function()
            if type(v.toggleAIVehicle) == "function" then ok = pcall(v.toggleAIVehicle, v) method = "toggleAIVehicle" end
        end)
    end
    if not ok then return false, "Not available" end
    return true
end

-- Handlers: each returns true on success. Direct-first, action fallback.
local HANDLERS = {
    -- ENGINE (mouse-only in vanilla; direct call makes it possible)
    engineOn = function(v) if v.startMotor then v:startMotor(); return true end return raiseAction(v, "MOTOR_STATE_ON") end,
    engineOff = function(v) if v.stopMotor then v:stopMotor(); return true end return raiseAction(v, "MOTOR_STATE_OFF") end,
    engineToggle = function(v)
        if v.getIsMotorStarted and v.startMotor and v.stopMotor then
            if v:getIsMotorStarted() then v:stopMotor() else v:startMotor() end
            return true
        end
        return raiseAction(v, "TOGGLE_MOTOR_STATE")
    end,

    -- CRUISE (exact-speed set = true analog dial). Pure SET: always set the exact
    -- speed and engage. Used by the dial rotate, where every tick must set (never
    -- cancel), so this must NOT toggle.
    -- Adjust the target speed WITHOUT engaging: the cruise dial's rotation.
    -- The game keeps max speed across engage/disengage, so a later cruiseToggle
    -- (dial press) engages at exactly the speed dialed in.
    cruiseSpeed = function(v, val)
        if v.setCruiseControlMaxSpeed and val and val > 0 then
            v:setCruiseControlMaxSpeed(val)
            return true
        end
        return false
    end,

    -- Cycle steering mode on crab-capable machines (Xerion, SP sprayers).
    -- Verified on CLAAS XERION 12.590 (27 Jul): spec_crabSteering, states are
    -- 1-BASED (1..stateMax = #steeringModes; steeringModes[0] is nil and
    -- setCrabSteering does NO validation, so passing 0 crashes in its
    -- animation code AND poisons spec.state for every later call).
    -- setNextCrabSteeringMode(1) is the exact path the in-game keybind uses
    -- (wraps stateMax->1 and skips unavailable modes); fall back to a manual
    -- 1-based wrap only if that function is missing.
    crabSteer = function(v)
        local cs = v.spec_crabSteering
        if cs == nil or (cs.stateMax or 0) < 1 then return false end
        if type(v.getCanToggleCrabSteering) == "function" then
            local ok, allowed = pcall(v.getCanToggleCrabSteering, v)
            if ok and allowed == false then
                log("crabSteer: blocked by getCanToggleCrabSteering")
                return false
            end
        end
        if type(v.setNextCrabSteeringMode) == "function" then
            v:setNextCrabSteeringMode(1)
            log("crabSteer -> state %d (setNextCrabSteeringMode)", cs.state or -1)
            return true
        end
        local nextState = (cs.state or 1) + 1
        if nextState > cs.stateMax then nextState = 1 end
        v:setCrabSteering(nextState)
        log("crabSteer -> state %d (setCrabSteering)", nextState)
        return true
    end,

    cruiseSet = function(v, val)
        if v.setCruiseControlMaxSpeed and val and val > 0 then
            v:setCruiseControlMaxSpeed(val)
            if v.setCruiseControlState then v:setCruiseControlState(1) end -- engage
            return true
        end
        return false
    end,
    -- TOGGLE variant for a single cruise-set KEY: off -> set exact speed + engage,
    -- on -> disengage. So one key both starts cruise at its speed and cancels it.
    cruiseSetToggle = function(v, val)
        if not (v.setCruiseControlMaxSpeed and val and val > 0) then return false end
        local on = false
        if v.getCruiseControlState then pcall(function() on = (v:getCruiseControlState() or 0) > 0 end) end
        if on then
            if v.setCruiseControlState then v:setCruiseControlState(0) end
        else
            v:setCruiseControlMaxSpeed(val)
            if v.setCruiseControlState then v:setCruiseControlState(1) end
        end
        return true
    end,
    -- ⚠️ THE READ-BACK BELOW IS LOAD-BEARING, here and in the three handlers that
    -- follow the same shape (lightsToggle, beaconToggle, steeringToggle) plus
    -- toolToggle and lowerImplement.
    --
    -- Calling a setter is not evidence it did anything. A machine can carry the
    -- spec, answer the getter, accept the setter and still not move, and an
    -- unverified `return true` then makes the raiseAction fallback below
    -- UNREACHABLE - so the deck key does nothing while the player's own keyboard
    -- binding works, because that binding IS the action we skipped.
    --
    -- Not hypothetical: it shipped that way in lowerImplement and broke Lower /
    -- Raise for a customer on every implement whose XML declares
    -- needsLowering="false" (3 Sep 2026, reproduced on a Fendt 700 Vario with an
    -- Amazone ZA-TS 3200). Verify the effect, never the call.
    cruiseToggle = function(v)
        if v.getCruiseControlState and v.setCruiseControlState then
            local before = v:getCruiseControlState()
            v:setCruiseControlState(before > 0 and 0 or 1)
            if v:getCruiseControlState() ~= before then return true end
        end
        return raiseAction(v, "TOGGLE_CRUISE_CONTROL")
    end,

    -- LIGHTS
    -- setNextLightsState CYCLES, so there is no matching getter. The mask that
    -- stateJson reads is the observable effect, so that is what gets checked.
    -- A machine with no mask to read falls back to trusting the call: without a
    -- way to prove nothing happened, firing the action on top would risk undoing
    -- a lights change that DID work, which is the failure being fixed, inverted.
    lightsToggle = function(v)
        if v.setNextLightsState then
            local sp = v.spec_lights
            local before = (type(sp) == "table" and type(sp.lightsTypesMask) == "number") and sp.lightsTypesMask or nil
            v:setNextLightsState(1)
            if before == nil or sp.lightsTypesMask ~= before then return true end
        end
        return raiseAction(v, "TOGGLE_LIGHTS")
    end,
    -- The likeliest of the four to bite: plenty of machines carry spec_lights and
    -- answer getBeaconLightsVisibility without a beacon actually fitted.
    beaconToggle = function(v)
        if v.getBeaconLightsVisibility and v.setBeaconLightsVisibility then
            local before = v:getBeaconLightsVisibility()
            v:setBeaconLightsVisibility(not before)
            if v:getBeaconLightsVisibility() ~= before then return true end
        end
        return raiseAction(v, "TOGGLE_BEACON_LIGHTS")
    end,
    highBeamToggle = function(v) return raiseAction(v, "TOGGLE_HIGH_BEAM_LIGHT") end,
    -- WORK lights = the bright field floods (distinct from the road lights above).
    workFrontToggle = function(v) return raiseAction(v, "TOGGLE_WORK_LIGHT_FRONT") end,
    workBackToggle = function(v) return raiseAction(v, "TOGGLE_WORK_LIGHT_BACK") end,

    -- IMPLEMENT / TOOL
    -- TOOL on/off (sprayer, mower, spreader, baler). setIsTurnedOn lives on the
    -- IMPLEMENT (or a self-propelled tool = the vehicle), so try every candidate
    -- and confirm the state actually flipped before claiming success (the logical
    -- on/off flag is synchronous, so this check is reliable, unlike lower's anim).
    toolToggle = function(v)
        for _, obj in ipairs(candidates(v)) do
            if type(obj.setIsTurnedOn) == "function" and type(obj.getIsTurnedOn) == "function" then
                local before = obj:getIsTurnedOn()
                obj:setIsTurnedOn(not before)
                if obj:getIsTurnedOn() ~= before then return true end
            end
        end
        return raiseAction(v, "IMPLEMENT_EXTRA")
    end,
    -- LOWER: set the IMPLEMENT's working state directly (setLoweredAll on the
    -- attached implement object). This is what AI/Courseplay call -- instant, real
    -- lower, no input-path hold-timeout. (setJointMoveDown on the TRACTOR was the
    -- earlier mistake: it moves only the hitch arms.) Action fallback below.
    lowerImplement = function(v)
        if v.getAttachedImplements then
            local ok, any = pcall(function()
                local did = false
                for _, imp in ipairs(v:getAttachedImplements()) do
                    local obj = imp.object
                    -- setLoweredAll drives normal implements instantly, VERIFIED. But
                    -- a combine header (spec_cutter) ignores it -- getIsLowered never
                    -- flips -- because its working state is combine-driven. Leave
                    -- headers to the action path below (which does move them).
                    if type(obj) == "table" and obj.spec_cutter == nil
                        and type(obj.setLoweredAll) == "function"
                        and type(obj.getIsLowered) == "function" then
                        local lowered = obj:getIsLowered()
                        obj:setLoweredAll(not lowered)
                        -- CONFIRM THE FLIP. Calling the setter is not evidence it
                        -- did anything, and claiming success here is what broke
                        -- Lower/Raise for a customer on 3 Sep 2026.
                        --
                        -- An implement whose XML declares needsLowering="false" has
                        -- setLoweredAll AND getIsLowered, so every guard above
                        -- passes, and the call is still a no-op: the game treats it
                        -- as a machine with nothing to lower. 40 base-game
                        -- implements declare it, including the Amazone ZA-TS 3200,
                        -- the Bredal SG, every front weight, the balers and the
                        -- tank trailers.
                        --
                        -- Unverified, this returned true and the LOWER_IMPLEMENT
                        -- action below was never reached, so the deck key did
                        -- nothing while the player's own V key worked -- because V
                        -- IS that action. Reproduced in-game on a Fendt 700 Vario
                        -- with a ZA-TS 3200 attached.
                        --
                        -- Same shape as toolToggle above. The flag is set
                        -- synchronously and the animation follows it, so this
                        -- read-back is reliable; it is the visible movement that
                        -- lags, not the flag.
                        if obj:getIsLowered() ~= lowered then did = true end
                    end
                end
                return did
            end)
            if ok and any then return true end
        end
        -- action path: combine headers + anything setLoweredAll didn't handle.
        if raiseAction(v, "LOWER_IMPLEMENT") then return true end
        return raiseAction(v, "LOWER_ALL_IMPLEMENTS")
    end,
    lowerAll = function(v) return raiseAction(v, "LOWER_ALL_IMPLEMENTS") end,
    foldToggle = function(v) return raiseAction(v, "FOLD_ALL_IMPLEMENTS") end,

    -- ATTACH / DETACH
    attach = function(v) return raiseAction(v, "ATTACH") end,
    detach = function(v) return raiseAction(v, "DETACH") end,

    -- COMBINE / DISCHARGE (raiseAction now searches attached implements too, so a
    -- trailer's TOGGLE_TIPSTATE fires even though it is not on the tractor root)
    pipeToggle = function(v) return raiseAction(v, "TOGGLE_PIPE") end,
    -- UNLOAD/tip: the trailer's TOGGLE_TIPSTATE callback fires but does not move
    -- the tipper (state-machine, like the cutter). Drive the tip DIRECTLY instead:
    -- startTipping(preferredSide) when closed, stopTipping otherwise.
    unloadToggle = function(v)
        for _, obj in ipairs(candidates(v)) do
            if type(obj.getTipState) == "function" and type(obj.startTipping) == "function" then
                -- Trailer.TIPSTATE_CLOSED is 0 (verified); the `or 0` only guards
                -- the Trailer-global-missing case.
                local closed = (Trailer ~= nil and Trailer.TIPSTATE_CLOSED) or 0
                if obj:getTipState() == closed then
                    local side = 1
                    local spec = obj.spec_trailer
                    if type(spec) == "table" and spec.preferredTipSideIndex then side = spec.preferredTipSideIndex end
                    obj:startTipping(side)
                elseif type(obj.stopTipping) == "function" then
                    obj:stopTipping()
                end
                return true
            end
        end
        -- No trailer to tip. A HARVESTER empties itself instead: a combine or
        -- beet harvester discharges through the pipe, and its "empty here" is
        -- TOGGLE_TIPSTATE_GROUND - a Dewulf ZKIVSE registers that and no
        -- TOGGLE_TIPSTATE at all, which is why unload did nothing on one
        -- (in-game, 3 Aug). Try the trailer name first, then the harvester's.
        if raiseAction(v, "TOGGLE_TIPSTATE") then return true end
        return raiseAction(v, "TOGGLE_TIPSTATE_GROUND")
    end,

    -- AI / GPS  (TOGGLE_AI is tap/hold -> needs the release, or it opens the menu)
    aiToggle = function(v) return raiseAction(v, "TOGGLE_AI", true) end,
    courseplayStartAtEnd = function(v, value, arg)
        local raw = arg or value
        local enabled = false
        if type(raw) == "boolean" then enabled = raw
        elseif tonumber(raw) ~= nil then enabled = tonumber(raw) ~= 0
        elseif type(raw) == "string" then enabled = raw:lower():match("true|yes|1|on") ~= nil end
        v.courseplayStartAtEnd = enabled
        return true
    end,
    cpSetRoute = function(v, value, arg)
        local name = arg
        if name == nil or name == "" then name = value end
        if type(name) ~= "string" or name == "" then return false, "Route name required" end

        local loaded = false
        pcall(function()
            local cp = _G.g_Courseplay
            if type(cp) ~= "table" then cp = _G.Courseplay end
            local storage = type(cp) == "table" and cp.courseStorage or nil
            if type(storage) ~= "table" then return end

            local root = nil
            pcall(function()
                if type(storage.getRootDirectory) == "function" then root = storage:getRootDirectory()
                elseif type(storage.rootDirectory) == "table" then root = storage.rootDirectory end
            end)

            local singleplayer = nil
            pcall(function()
                if type(root) == "table" and type(root.getDirectories) == "function" then
                    for _, dir in ipairs(root:getDirectories() or {}) do
                        local dirName = nil
                        pcall(function() dirName = dir:getName() end)
                        if dirName == "Singleplayer" then singleplayer = dir; break end
                    end
                end
            end)

            if type(singleplayer) == "table" and type(singleplayer.getFiles) == "function" then
                for _, file in ipairs(singleplayer:getFiles() or {}) do
                    local fileName = nil
                    pcall(function() fileName = file:getName() end)
                    if fileName == name then
                        if type(v.appendLoadedCpCourse) == "function" then
                            local ok, success = pcall(v.appendLoadedCpCourse, v, file)
                            if ok and success == true then loaded = true end
                        end
                        break
                    end
                end
            end

            -- Fallback for the active DirectoryView: resolve a FileView and use getEntity().
            if not loaded then
                local view = nil
                pcall(function()
                    if type(storage.getCurrentDirectoryView) == "function" then view = storage:getCurrentDirectoryView()
                    elseif type(storage.currentDirectoryView) == "table" then view = storage.currentDirectoryView end
                end)
                local entries = nil
                pcall(function()
                    if type(view) == "table" and type(view.getEntries) == "function" then entries = view:getEntries() end
                end)
                for _, entry in pairs(entries or {}) do
                    local entryName = nil
                    pcall(function()
                        if type(entry.getName) == "function" then entryName = entry:getName()
                        elseif type(entry.name) == "string" then entryName = entry.name end
                    end)
                    if entryName == name then
                        local file = entry
                        pcall(function()
                            if type(entry.getEntity) == "function" then file = entry:getEntity() or entry end
                        end)
                        if type(v.appendLoadedCpCourse) == "function" then
                            local ok, success = pcall(v.appendLoadedCpCourse, v, file)
                            if ok and success == true then loaded = true end
                        end
                        break
                    end
                end
            end
        end)

        if not loaded and type(v.setCpCourseName) == "function" then
            local ok = pcall(v.setCpCourseName, v, name)
            if ok then loaded = true end
        end

        if not loaded then return false, "Route not found or load API unavailable" end
        return true
    end,
    cpStart = function(v)
        if type(v.startStopAIVehicle) == "function" then
            local ok = pcall(v.startStopAIVehicle, v)
            if ok then return true end
        end
        if type(v.toggleAIVehicle) == "function" then
            local ok = pcall(v.toggleAIVehicle, v)
            if ok then return true end
        end
        if raiseAction(v, "TOGGLE_AI", true) then return true end
        return false, "Not available"
    end,
    cpStop = function(v)
        if type(v.stopCurrentAIJob) == "function" then
            local ok = pcall(v.stopCurrentAIJob, v)
            if ok then return true end
        end
        if raiseAction(v, "TOGGLE_AI", true) then return true end
        return false, "Not available"
    end,
    adSetStartTarget = function(v, value, arg) return autodriveSetTarget(v, value, arg) end,
    adSetUnloadTarget = function(v, value, arg) return autodriveSetUnloadTarget(v, value, arg) end,
    adSetFillType = function(v, value, arg) return autodriveSetFillType(v, value, arg) end,
    adSetTarget = function(v, value, arg) return autodriveSetTarget(v, value, arg) end,
    adSetMode = function(v, value, arg) return autodriveSetMode(v, value, arg) end,
    adStart = function(v) return autodriveStart(v) end,
}

-- External edge/widget command registration.
function FarmHandCommands.register(name, handler)
    if type(name) == "string" and type(handler) == "function" then
        HANDLERS[name] = handler
    end
end

function FarmHandCommands.execute(cmd)
    if type(cmd) ~= "table" then return false, "Invalid command" end

    local name = cmd.name
    if type(name) ~= "string" or name == "" then return false, "Missing command name" end

    local handler = HANDLERS[name]
    if type(handler) ~= "function" then
        return false, "Unknown command"
    end

    -- enterVehicle is global and resolves its target directly from NetworkUtil.
    -- It must not require a currently controlled vehicle.
    if name == "enterVehicle" then
        local arg = cmd.arg
        if arg == nil then arg = cmd.value end
        return enterVehicle(nil, cmd.value, arg)
    end

    if name == "refreshlivestock" then
        local ok, first, second = pcall(handler, nil, cmd.value, cmd.arg)
        if not ok then return false, "Command error" end
        if first == true then return true end
        if first == false and type(second) == "string" then return false, second end
        if first == nil then return true end
        return false, "Not available"
    end

    local v = getControlled()
    if type(v) ~= "table" then
        -- Some utility/menu commands may be vehicle-independent in future.
        -- enterVehicle above is already handled globally.
        return false, "No controlled vehicle"
    end

    local ok, first, second = pcall(handler, v, cmd.value, cmd.arg)
    if not ok then return false, "Command error" end
    if first == nil then return true end
    if first == true then return true end
    if first == false then
        if type(second) == "string" then return false, second end
        return false, "Not available"
    end

    if type(second) == "string" then return false, second end
    return true
end

-- Vehicle-independent enterVehicle command; handler accepts arg/value network id.
FarmHandCommands.register("enterVehicle", enterVehicle)

-- Immediately mark the livestock edge frame due for the next update.
FarmHandCommands.register("refreshlivestock", function(_, _, _)
    if FarmHandEdge ~= nil and type(FarmHandEdge.soon) == "function" then
        FarmHandEdge.soon("livestock", 0)
        return true
    end
    return false, "Edge collector unavailable"
end)
