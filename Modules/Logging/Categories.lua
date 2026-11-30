local _, NS = ...
-- Core recording categories: combat (proc probe), nameplates, network, taint.
-- Combat is ported from ZenialDevLogger/ProcProbe.lua. Event frames exist only while their category runs.
local C = {}
NS.LogCategories = C
local A = NS.Adapter
local R = NS.LogRecorder
local Log = R.Log

local function readable(value) return NS.LogStore.Readable(value) end
local function clock() return NS.LogStore.Clock() end
local function pack(...) return {n = select("#", ...), ...} end
local function try(fn, ...)
    if type(fn) ~= "function" then return false, "API fehlt" end
    local result = pack(pcall(fn, ...))
    if not result[1] then return false, NS.LogStore.Encode(result[2]) end
    return true, unpack(result, 2, result.n)
end

-- Registers an event and verifies it; an unknown or rejected event is removed again.
local function registerChecked(frame, event, unit)
    local valid = type(C_EventUtils) == "table" and C_EventUtils.IsEventValid
    if type(valid) == "function" then
        local ok, known = pcall(valid, event)
        if ok and readable(known) and known == false then return false end
    end
    local ok, result
    if unit then ok, result = pcall(frame.RegisterUnitEvent, frame, event, unit)
    else ok, result = pcall(frame.RegisterEvent, frame, event) end
    if ok and result == false then ok = false end
    if ok and type(frame.IsEventRegistered) == "function" then
        local good, registered = pcall(frame.IsEventRegistered, frame, event)
        if good and registered == false then ok = false end
    end
    if not ok then pcall(frame.UnregisterEvent, frame, event) end
    return ok
end

----------------------------------------------------------------------
-- combat
----------------------------------------------------------------------
local FRAME_WINDOW = 0.15
local FRAME_LEAD = 0.05
local MAX_RECORDS = 6000
local MAX_SPELLS = 30

local unitEvents = {"UNIT_SPELLCAST_SENT", "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_STOP",
    "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_FAILED", "UNIT_AURA"}
local globalEvents = {"UNIT_COMBAT", "PLAYER_SWING", "SPELL_UPDATE_COOLDOWN", "COMBAT_TEXT_UPDATE",
    "SPELL_ACTIVATION_OVERLAY_SHOW", "SPELL_ACTIVATION_OVERLAY_HIDE",
    "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW", "SPELL_ACTIVATION_OVERLAY_GLOW_HIDE",
    "WEAPON_ENCHANT_CHANGED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
    "ADDON_RESTRICTION_STATE_CHANGED", "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN",
    "PARTY_KILL", "UNIT_DIED", "PLAYER_PVP_KILLS_CHANGED",
    "CHAT_MSG_COMBAT_HOSTILE_DEATH", "CHAT_MSG_COMBAT_HONOR_GAIN"}
local overlayKinds = {SPELL_ACTIVATION_OVERLAY_SHOW = "SHOW", SPELL_ACTIVATION_OVERLAY_HIDE = "HIDE",
    SPELL_ACTIVATION_OVERLAY_GLOW_SHOW = "GLOW_SHOW", SPELL_ACTIVATION_OVERLAY_GLOW_HIDE = "GLOW_HIDE"}

local combatFrame
local combatOn, records, overflow, missing, startedAt = false, {}, false, {}, 0
local lastSummary

local function frameTime()
    local ok, value = try(GetTime)
    if ok and readable(value) and type(value) == "number" then return value end
    return 0
end

local function spellName(id)
    local api = type(C_Spell) == "table" and C_Spell.GetSpellName or nil
    local ok, name
    if type(api) == "function" then ok, name = try(api, id) else ok, name = try(GetSpellInfo, id) end
    if ok and readable(name) and type(name) == "string" then return name end
    return nil
end

local function listState(value)
    if type(value) == "nil" then return "nil" end
    if not readable(value) then return "secret" end
    if type(value) ~= "table" then return "kein table" end
    if type(canaccesstable) == "function" then
        local ok, allowed = pcall(canaccesstable, value)
        if not ok or allowed ~= true then return "gesperrt" end
    end
    local ok, length = pcall(function() return #value end)
    if ok and type(length) == "number" then return length end
    return "Lesefehler"
end

-- Shape of a UNIT_AURA payload without touching any aura getter.
local function auraShape(info)
    local shape = {updateInfo = readable(info) and type(info) == "table" and "lesbar" or (type(info) == "nil" and "nil" or "secret")}
    if shape.updateInfo ~= "lesbar" then return shape end
    if type(canaccesstable) == "function" then
        local ok, allowed = pcall(canaccesstable, info)
        if not ok or allowed ~= true then shape.updateInfo = "gesperrt"; return shape end
    end
    local function field(name)
        local ok, value = pcall(function() return info[name] end)
        if not ok then return nil, "Lesefehler" end
        return value
    end
    local full = field("isFullUpdate")
    if type(full) == "nil" then shape.isFullUpdate = "nil"
    elseif not readable(full) then shape.isFullUpdate = "secret"
    else shape.isFullUpdate = full == true end
    shape.added = listState(field("addedAuras"))
    shape.updated = listState(field("updatedAuraInstanceIDs"))
    shape.removed = listState(field("removedAuraInstanceIDs"))
    return shape
end

local function weaponState()
    local fn = type(GetWeaponEnchantInfo) == "function" and GetWeaponEnchantInfo
        or (type(C_Item) == "table" and C_Item.GetWeaponEnchantInfo) or nil
    local result = pack(try(fn))
    if not result[1] then return {error = result[2]} end
    return {mainHand = result[2], mainEnchantID = result[5], offHand = result[6], offEnchantID = result[9]}
end

local function playerAuras()
    local list = {}
    local byData = type(C_UnitAuras) == "table" and type(C_UnitAuras.GetAuraDataByIndex) == "function"
    for index = 1, 40 do
        local result
        if byData then result = pack(try(C_UnitAuras.GetAuraDataByIndex, "player", index, "HELPFUL"))
        else result = pack(try(UnitAura, "player", index, "HELPFUL")) end
        if not result[1] then list.error = result[2]; break end
        local first = result[2]
        if type(first) == "nil" then break end
        if byData then
            if not readable(first) or type(first) ~= "table" then list.error = "Aura nicht lesbar"; break end
            local ok, entry = pcall(function()
                return {spellId = first.spellId, name = first.name, duration = first.duration}
            end)
            if not ok then list.error = NS.LogStore.Encode(entry); break end
            list[#list + 1] = entry
        else
            list[#list + 1] = {spellId = result[11], name = first, duration = result[6]}
        end
    end
    return list
end

-- Player state. Aura getters throw in combat, so they run only outside it.
function C.State(reason)
    local state = {reason = reason}
    local ok, inCombat = try(InCombatLockdown)
    if not ok then state.inCombat = "ERROR " .. tostring(inCombat)
    elseif not readable(inCombat) then state.inCombat = "secret"
    else state.inCombat = inCombat and true or false end
    state.weapon = weaponState()
    local _, main = try(GetInventoryItemID, "player", 16)
    local _, off = try(GetInventoryItemID, "player", 17)
    state.slot16, state.slot17 = main, off
    local classOK, className, classToken = try(UnitClass, "player")
    state.class = classOK and classToken or className
    local _, level = try(UnitLevel, "player")
    state.level = level
    if ok and readable(inCombat) and not inCombat then state.auras = playerAuras() end
    NS.LogStore.Note("PROC_STATE", reason, state)
end

local function addRecord(record)
    if #records >= MAX_RECORDS then overflow = true; return end
    records[#records + 1] = record
end

local function onCombatEvent(_, event, ...)
    if not combatOn or not Log.Active("combat") then return end
    if not readable(event) or type(event) ~= "string" then return end
    local unit = ...
    if event == "UNIT_COMBAT" then
        if not readable(unit) or (unit ~= "target" and unit ~= "player") then return end
    end
    local record = {event = event, t = clock()}
    local ft, extra = frameTime(), nil
    if event == "UNIT_COMBAT" then
        local _, action = ...
        record.unit = unit
        if readable(action) and type(action) == "string" then record.action = action end
    elseif event == "PLAYER_SWING" then
        local _, kind = ...
        if readable(kind) and type(kind) == "number" then record.swing = kind end
    elseif event:find("^UNIT_SPELLCAST_") then
        local id
        if event == "UNIT_SPELLCAST_SENT" then id = select(4, ...) else id = select(3, ...) end
        if readable(id) and type(id) == "number" then
            record.spellId, record.spellName = id, spellName(id)
            extra = record.spellName
        end
    elseif event == "SPELL_UPDATE_COOLDOWN" then
        -- The Windfury proc shows up as this event with a readable spell ID as its first argument.
        if readable(unit) and type(unit) == "number" then
            record.spellId, record.spellName = unit, spellName(unit)
            extra = record.spellName
        end
    elseif event == "COMBAT_TEXT_UPDATE" then
        local kind = ...
        if readable(kind) and type(kind) == "string" then record.textType = kind else record.textSecret = true end
    elseif event == "PARTY_KILL" then
        local guid = ...
        record.guidReadable = readable(guid)
    end
    addRecord(record)
    if event == "UNIT_AURA" then
        local _, info = ...
        local shape = auraShape(info)
        record.aura = shape
        Log.Write("combat", "PROC_EVENT", event, ft, nil, (...), shape)
    elseif event:find("^CHAT_MSG_COMBAT_") then
        -- The text carries player names: event name and argument count only.
        R.WriteBare("combat", "PROC_EVENT", select("#", ...), event)
    elseif event == "UNIT_SPELLCAST_SENT" then
        -- Argument 2 is the target name; it is not recorded.
        Log.Write("combat", "PROC_EVENT", event, ft, extra, unit, nil, select(3, ...))
    else
        Log.Write("combat", "PROC_EVENT", event, ft, extra, ...)
    end
    if event == "PLAYER_REGEN_ENABLED" then C.State("PLAYER_REGEN_ENABLED") end
end

-- Pure evaluation over recorded entries. meta: {missing, dropped, evicted, overflow, duration}.
function C.Summarize(list, meta)
    meta = meta or {}
    local summary = {mode = "proc", entries = #list, duration = meta.duration or 0,
        counts = {}, missing = meta.missing or {}, swings = 0, candidates = 0, sections = {},
        spells = {}, cooldownSpells = {}, aura = {total = 0, readable = 0, secret = 0},
        overlay = {SHOW = 0, HIDE = 0, GLOW_SHOW = 0, GLOW_HIDE = 0},
        combatText = {total = 0, secret = 0, types = {}},
        partyKill = {total = 0, readable = 0, secret = 0},
        dropped = meta.dropped or 0, evicted = meta.evicted or 0,
        bufferFull = (meta.overflow or (meta.evicted or 0) > 0) and true or false}
    local sections, current = summary.sections, nil
    local function open(name)
        current = {name = name, swings = 0, candidates = 0}
        sections[#sections + 1] = current
    end
    open("start")
    local spellCounts, cooldownCounts = {}, {}
    for index, record in ipairs(list) do
        local event = record.event
        if event == "MARK" then
            open(record.text)
        else
            summary.counts[event] = (summary.counts[event] or 0) + 1
            if event == "PLAYER_SWING" and record.swing == 0 then
                summary.swings = summary.swings + 1
                current.swings = current.swings + 1
                local hits = 0
                -- The hit may be delivered just before its swing event in the same frame.
                for previous = index - 1, 1, -1 do
                    local other = list[previous]
                    if other.t < record.t - FRAME_LEAD - 1e-9 then break end
                    if other.event == "UNIT_COMBAT" and other.unit == "target" and other.action == "WOUND" then
                        hits = hits + 1
                    end
                end
                for following = index + 1, #list do
                    local other = list[following]
                    if other.t > record.t + FRAME_WINDOW + 1e-9 then break end
                    if other.event == "UNIT_COMBAT" and other.unit == "target" and other.action == "WOUND" then
                        hits = hits + 1
                    end
                end
                if hits >= 2 then
                    summary.candidates = summary.candidates + 1
                    current.candidates = current.candidates + 1
                end
            elseif event == "UNIT_SPELLCAST_SUCCEEDED" and record.spellId then
                local entry = spellCounts[record.spellId]
                if not entry then
                    entry = {id = record.spellId, name = record.spellName, count = 0}
                    spellCounts[record.spellId] = entry
                    summary.spells[#summary.spells + 1] = entry
                end
                entry.count = entry.count + 1
                entry.name = entry.name or record.spellName
            elseif event == "SPELL_UPDATE_COOLDOWN" and record.spellId then
                local entry = cooldownCounts[record.spellId]
                if not entry then
                    entry = {id = record.spellId, name = record.spellName, count = 0}
                    cooldownCounts[record.spellId] = entry
                    summary.cooldownSpells[#summary.cooldownSpells + 1] = entry
                end
                entry.count = entry.count + 1
                entry.name = entry.name or record.spellName
            elseif event == "UNIT_AURA" then
                summary.aura.total = summary.aura.total + 1
                if record.aura and record.aura.updateInfo == "lesbar" then summary.aura.readable = summary.aura.readable + 1
                else summary.aura.secret = summary.aura.secret + 1 end
            elseif overlayKinds[event] then
                local kind = overlayKinds[event]
                summary.overlay[kind] = summary.overlay[kind] + 1
            elseif event == "COMBAT_TEXT_UPDATE" then
                summary.combatText.total = summary.combatText.total + 1
                if record.textType then
                    summary.combatText.types[record.textType] = (summary.combatText.types[record.textType] or 0) + 1
                else summary.combatText.secret = summary.combatText.secret + 1 end
            elseif event == "PARTY_KILL" then
                summary.partyKill.total = summary.partyKill.total + 1
                if record.guidReadable then summary.partyKill.readable = summary.partyKill.readable + 1
                else summary.partyKill.secret = summary.partyKill.secret + 1 end
            end
        end
    end
    local function byCount(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return a.id < b.id
    end
    table.sort(summary.spells, byCount)
    while #summary.spells > MAX_SPELLS do table.remove(summary.spells) end
    table.sort(summary.cooldownSpells, byCount)
    while #summary.cooldownSpells > MAX_SPELLS do table.remove(summary.cooldownSpells) end
    return summary
end

local function combatStart()
    combatOn, records, overflow, missing, lastSummary = true, {}, false, {}, nil
    startedAt = clock()
    if not combatFrame then
        combatFrame = CreateFrame("Frame")
        combatFrame:SetScript("OnEvent", onCombatEvent)
    end
    for _, event in ipairs(globalEvents) do
        if not registerChecked(combatFrame, event) then missing[#missing + 1] = event end
    end
    for _, event in ipairs(unitEvents) do
        if not registerChecked(combatFrame, event, "player") then missing[#missing + 1] = event end
    end
    for _, event in ipairs(missing) do NS.LogStore.Note("PROC_REGISTER", event, "nicht registrierbar") end
    C.State("start")
end

local function combatStop()
    if not combatOn then return end
    C.State("stop")
    combatOn = false
    if combatFrame then pcall(combatFrame.UnregisterAllEvents, combatFrame) end
    local rec = NS.LogStore.Recording()
    local summary = C.Summarize(records, {missing = missing, overflow = overflow,
        dropped = rec and rec.dropped or 0, evicted = rec and rec.evicted or 0,
        duration = math.max(0, clock() - startedAt)})
    lastSummary = summary
    if rec then rec.summary = summary end
    NS.LogStore.Note("PROC_SUMMARY", summary)
end

-- Summary of the last recording that included "combat" (shape of the old ProcProbe.Summarize), or nil.
-- It is dropped together with the recording (clear) and is nil while a combat recording runs.
function Log.CombatSummary()
    local rec = NS.LogStore.Recording()
    if not rec then lastSummary = nil; return nil end
    if combatOn then return nil end
    -- Only the summary of the current recording counts; a replaced combat recording leaves a stale one behind.
    if lastSummary then
        if rec.summary == lastSummary then return lastSummary end
        return nil
    end
    local stored = rec.summary
    if type(stored) == "table" and type(stored.swings) == "number" then return stored end
    return nil
end

-- Marks open a new section in the summary.
local baseMark = Log.Mark
function Log.Mark(text)
    local ok = baseMark(text)
    if ok and combatOn and Log.Active("combat") then
        addRecord({event = "MARK", text = tostring(text):sub(1, 120), t = clock()})
        C.State("mark")
    end
    return ok
end

R.AddCore({id = "combat", title = {"Kampf", "Combat"}, owner = "ZenialUtility",
    onStart = combatStart, onStop = combatStop})

----------------------------------------------------------------------
-- nameplates
----------------------------------------------------------------------
local plateFrame

local function onPlateEvent(_, event, unit)
    if not Log.Active("nameplates") then return end
    if event == "PLAYER_TARGET_CHANGED" then unit = "target" end
    local token = type(unit) == "string" and A.Public(unit) and unit or nil
    local guid, canAttack
    if token then
        local value = A.Call(UnitGUID, token)
        if type(value) == "string" then guid = value end
        canAttack = A.Call(UnitCanAttack, "player", token)
    end
    Log.Write("nameplates", event, token, guid, canAttack)
end

R.AddCore({id = "nameplates", title = {"Plaketten", "Nameplates"}, owner = "ZenialUtility",
    onStart = function()
        if not plateFrame then
            plateFrame = CreateFrame("Frame")
            plateFrame:SetScript("OnEvent", onPlateEvent)
        end
        for _, event in ipairs({"NAME_PLATE_UNIT_ADDED", "NAME_PLATE_UNIT_REMOVED", "PLAYER_TARGET_CHANGED"}) do
            if not registerChecked(plateFrame, event) then NS.LogStore.Note("NAMEPLATE_REGISTER", event, "nicht registrierbar") end
        end
    end,
    onStop = function() if plateFrame then pcall(plateFrame.UnregisterAllEvents, plateFrame) end end})

----------------------------------------------------------------------
-- network: counts per prefix|channel|direction, never sender or text
----------------------------------------------------------------------
local FLUSH_SECONDS, MAX_KEYS = 5, 200
local netFrame, hooked
local traffic, trafficKeys, elapsed = {}, 0, 0

local function safeString(value, limit)
    if type(value) ~= "string" or not A.Public(value) then return "?" end
    return value:sub(1, limit)
end

local function count(prefix, channel, direction, text)
    if not Log.Active("network") then return end
    prefix, channel = safeString(prefix, 32), safeString(channel, 16)
    local bytes = 0
    if type(text) == "string" and A.Public(text) then bytes = #text end
    local entry = traffic[prefix]
    if not entry then
        if trafficKeys >= MAX_KEYS then return end
        trafficKeys = trafficKeys + 1
        entry = {changed = false, keys = {}}
        traffic[prefix] = entry
    end
    local key = channel .. "|" .. direction
    local item = entry.keys[key]
    if not item then item = {count = 0, bytes = 0}; entry.keys[key] = item end
    item.count, item.bytes = item.count + 1, item.bytes + bytes
    entry.changed = true
end

local function flushTraffic()
    local names = {}
    for prefix, entry in pairs(traffic) do if entry.changed then names[#names + 1] = prefix end end
    table.sort(names)
    for _, prefix in ipairs(names) do
        local entry = traffic[prefix]
        entry.changed = false
        local copy = {}
        for key, item in pairs(entry.keys) do copy[key] = {count = item.count, bytes = item.bytes} end
        NS.LogStore.Note("NETWORK_TRAFFIC", prefix, copy)
    end
end

-- Installed once; every call checks that a network recording runs before doing anything.
local function installNetworkHooks()
    if hooked then return end
    hooked = true
    if type(hooksecurefunc) ~= "function" or type(C_ChatInfo) ~= "table" then return end
    for _, name in ipairs({"SendAddonMessage", "SendAddonMessageLogged"}) do
        if type(C_ChatInfo[name]) == "function" then
            pcall(hooksecurefunc, C_ChatInfo, name, function(prefix, message, channel)
                if not Log.Active("network") then return end
                count(prefix, channel, "out", message)
            end)
        end
    end
end

local function onNetEvent(_, _, prefix, text, channel)
    if not Log.Active("network") then return end
    count(prefix, channel, "in", text)
end

local function onNetUpdate(_, dt)
    if not Log.Active("network") then return end
    elapsed = elapsed + (tonumber(dt) or 0)
    if elapsed >= FLUSH_SECONDS then elapsed = 0; flushTraffic() end
end

R.AddCore({id = "network", title = {"Netzwerk", "Network"}, owner = "ZenialUtility",
    onStart = function()
        traffic, trafficKeys, elapsed = {}, 0, 0
        installNetworkHooks()
        if not netFrame then
            netFrame = CreateFrame("Frame")
            netFrame:SetScript("OnEvent", onNetEvent)
        end
        netFrame:SetScript("OnUpdate", onNetUpdate)
        for _, event in ipairs({"CHAT_MSG_ADDON", "CHAT_MSG_ADDON_LOGGED"}) do
            if not registerChecked(netFrame, event) then NS.LogStore.Note("NETWORK_REGISTER", event, "nicht registrierbar") end
        end
    end,
    onStop = function()
        if netFrame then
            pcall(netFrame.UnregisterAllEvents, netFrame)
            netFrame:SetScript("OnUpdate", nil)
        end
        flushTraffic()
    end})

----------------------------------------------------------------------
-- taint: taintLog is set while recording and always restored on stop (also logout)
----------------------------------------------------------------------
local taintSaved, taintOld

local function setTaint(value)
    local api = type(C_CVar) == "table" and C_CVar.SetCVar or nil
    local ok, result = try(api, "taintLog", value)
    NS.LogStore.Note("TAINT_CVAR", "set", value, ok, ok and result or nil)
    return ok
end

R.AddCore({id = "taint", title = {"Taint", "Taint"}, owner = "ZenialUtility",
    onStart = function()
        if taintSaved then return end
        local api = type(C_CVar) == "table" and C_CVar.GetCVar or nil
        local old = A.Call(api, "taintLog")
        taintOld = type(old) == "string" and old or "0"
        taintSaved = true
        NS.LogStore.Note("TAINT_CVAR", "read", old)
        setTaint("1")
    end,
    onStop = function()
        if not taintSaved then return end
        taintSaved = false
        setTaint(taintOld or "0")
    end})
