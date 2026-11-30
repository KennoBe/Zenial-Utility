local _, NS = ...
-- Logging recorder: the public ZenialLog interface other addons write to, the recording header,
-- the "events" category, marks and /zlog. Records through NS.LogStore (bounded, rate-limited).
local R = {}
NS.LogRecorder = R
local A = NS.Adapter

local MAX_SECONDS, DEFAULT_SECONDS, MAX_MARK = 300, 60, 120

local defs, coreOrder = {}, {}   -- category id -> definition, core ids in registration order
local active = {}                -- category id -> true while the running recording has that category
local running, endAt, generation = false, 0, 0
local eventFilter
local pseudonyms = {}            -- kind -> {count, map}
local capture, control

local Log = {Version = 1}
_G.ZenialLog = Log
R.Log = Log

local function pick(title, id)
    if type(title) == "table" then
        local isGerman = type(GetLocale) == "function" and GetLocale() == "deDE"
        return title[isGerman and 1 or 2] or title[1] or id
    end
    return type(title) == "string" and title or id
end

local function register(def, core)
    if type(def) ~= "table" or type(def.id) ~= "string" or def.id == "" then return false end
    if not core and defs[def.id] and defs[def.id].core then return false end
    defs[def.id] = {id = def.id, title = def.title, owner = def.owner, core = core,
        onStart = type(def.onStart) == "function" and def.onStart or nil,
        onStop = type(def.onStop) == "function" and def.onStop or nil}
    if core then
        local known = false
        for _, id in ipairs(coreOrder) do if id == def.id then known = true end end
        if not known then coreOrder[#coreOrder + 1] = def.id end
    end
    return true
end

function Log.RegisterCategory(def) return register(def, false) end
function R.AddCore(def) return register(def, true) end

-- Core categories first (in registration order), then addon categories alphabetically.
function R.Categories()
    local out, isCore = {}, {}
    for _, id in ipairs(coreOrder) do
        local def = defs[id]
        if def and def.core then
            isCore[id] = true
            out[#out + 1] = {id = id, title = pick(def.title, id), owner = def.owner, core = true}
        end
    end
    local rest = {}
    for id in pairs(defs) do if not isCore[id] then rest[#rest + 1] = id end end
    table.sort(rest)
    for _, id in ipairs(rest) do
        local def = defs[id]
        out[#out + 1] = {id = id, title = pick(def.title, id), owner = def.owner, core = false}
    end
    return out
end

----------------------------------------------------------------------
-- Interface
----------------------------------------------------------------------
function Log.Active(id) return active[id] == true end

local function fields(id, kind, ...)
    local S = NS.LogStore
    local out = {string.format("%.3f %s %s argc=%d", S.Clock(), tostring(id), tostring(kind), select("#", ...))}
    for index = 1, select("#", ...) do
        out[#out + 1] = "  [" .. index .. "]=" .. S.Encode((select(index, ...)))
    end
    return table.concat(out, "\n")
end

function Log.Write(id, kind, ...)
    if not active[id] then return end
    local args = {n = select("#", ...), ...}
    -- Encoding happens only for lines that pass the rate limit.
    NS.LogStore.Append(function() return fields(id, kind, unpack(args, 1, args.n)) end)
end

-- Records only the kind, the argument count and optionally a name; no argument values.
function R.WriteBare(id, kind, argc, name)
    if not active[id] then return end
    NS.LogStore.Append(function()
        local line = string.format("%.3f %s %s argc=%d", NS.LogStore.Clock(), tostring(id), tostring(kind), tonumber(argc) or 0)
        if name ~= nil then line = line .. "\n  [1]=" .. NS.LogStore.Encode(name) end
        return line
    end)
end

function Log.Mark(text)
    if not running then return false end
    if (type(text) ~= "string" and type(text) ~= "number") or not A.Public(text) then return false end
    text = tostring(text):sub(1, MAX_MARK)
    return NS.LogStore.Note("MARK", text)
end

function Log.Running()
    if not running then return false, 0 end
    return true, math.max(0, endAt - NS.LogStore.Clock())
end

local function letters(index)
    local out = ""
    while index > 0 do
        local rest = (index - 1) % 26
        out = string.char(65 + rest) .. out
        index = (index - rest - 1) / 26
    end
    return out
end

function Log.Pseudonym(kind, value)
    if (type(value) ~= "string" and type(value) ~= "number") or value ~= value or not A.Public(value)
        or (type(kind) ~= "string" and type(kind) ~= "number") or not A.Public(kind) then return "?" end
    kind = tostring(kind)
    local set = pseudonyms[kind]
    if not set then set = {count = 0, map = {}}; pseudonyms[kind] = set end
    local key = type(value) == "number" and value or tostring(value)
    if not set.map[key] then
        set.count = set.count + 1
        local isGerman = type(GetLocale) == "function" and GetLocale() == "deDE"
        local label
        if kind == "account" then label = isGerman and "Konto" or "Account"
        elseif kind == "gameaccount" then label = isGerman and "Spielkonto" or "Game account"
        else label = kind end
        set.map[key] = label .. " " .. letters(set.count)
    end
    return set.map[key]
end

----------------------------------------------------------------------
-- Header ("Steckbrief"): build, addon list, class, level, zone. No character or realm name.
----------------------------------------------------------------------
local function addonList()
    local out = {}
    local api = C_AddOns
    if type(api) ~= "table" then return out end
    local count = A.Call(api.GetNumAddOns) or 0
    for index = 1, count do
        local name = A.Call(api.GetAddOnInfo, index)
        if type(name) == "string" then
            local loaded = A.Call(api.IsAddOnLoaded, name)
            out[#out + 1] = {name = name, version = A.Call(api.GetAddOnMetadata, name, "Version"),
                loaded = loaded and true or false}
        end
    end
    return out
end

local function buildHeader(ids, seconds)
    local version, build, date, interface = A.Call(GetBuildInfo)
    return {
        build = {version = version, build = build, date = date, interface = interface},
        addons = addonList(),
        class = A.PlayerClass(),
        level = A.Call(UnitLevel, "player"),
        zone = A.Call(GetRealZoneText),
        categories = ids,
        seconds = seconds,
    }
end

----------------------------------------------------------------------
-- Events category
----------------------------------------------------------------------
local function registerChecked(frame, event)
    local ok = pcall(frame.RegisterEvent, frame, event)
    if ok and type(frame.IsEventRegistered) == "function" then
        local good, registered = pcall(frame.IsEventRegistered, frame, event)
        if good and registered == false then ok = false end
    end
    if not ok then pcall(frame.UnregisterEvent, frame, event) end
    return ok
end

local function startCapture()
    if not capture then return false end
    if eventFilter then return registerChecked(capture, eventFilter) end
    if type(capture.RegisterAllEvents) ~= "function" then return false end
    return (pcall(capture.RegisterAllEvents, capture))
end

local PRIVATE_EVENTS = {"^CHAT_MSG_", "^BN_", "^CLUB_", "^PARTY_INVITE", "^GUILD_INVITE", "^DUEL_", "^TRADE_"}

local function onCaptureEvent(_, event, ...)
    if not active.events or not A.Public(event) then return end
    if eventFilter and event ~= eventFilter then return end
    -- Chat, Battle.net, club, invite, duel and trade events carry names and texts: name and count only.
    if type(event) == "string" then
        for _, pattern in ipairs(PRIVATE_EVENTS) do
            if event:find(pattern) then R.WriteBare("events", event, select("#", ...)); return end
        end
    end
    Log.Write("events", event, ...)
end

R.AddCore({id = "events", title = {"Ereignisse", "Events"}, owner = "ZenialUtility"})

----------------------------------------------------------------------
-- Start / Stop
----------------------------------------------------------------------
local function call(fn)
    if type(fn) == "function" then pcall(fn) end
end

function Log.Stop(reason)
    if not running then return false end
    running = false
    generation = generation + 1
    reason = type(reason) == "string" and reason or "user"
    local rec = NS.LogStore.Recording()
    local elapsed = rec and rec.meta.startedAt and (NS.LogStore.Clock() - rec.meta.startedAt) or 0
    NS.LogStore.Note("STOP", reason, elapsed)
    if rec then rec.meta.stopReason = reason end
    if capture then pcall(capture.UnregisterAllEvents, capture) end
    for id in pairs(active) do
        local def = defs[id]
        active[id] = nil
        if def then call(def.onStop) end
    end
    eventFilter = nil
    return true
end

function Log.Start(opts)
    opts = type(opts) == "table" and opts or {}
    local filter
    if opts.event ~= nil then
        if type(opts.event) ~= "string" or not opts.event:match("^[A-Z0-9_]+$") then return false, "bad_event" end
        filter = opts.event
    end
    local ids, seen = {}, {}
    if type(opts.categories) == "table" then
        for _, id in ipairs(opts.categories) do
            if type(id) == "string" and defs[id] and not seen[id] then seen[id] = true; ids[#ids + 1] = id end
        end
    end
    if #ids == 0 then return false, "no_categories" end
    if (running or NS.LogStore.Recording()) and opts.replace ~= true then return false, "running" end

    local seconds = math.max(1, math.min(MAX_SECONDS, math.floor(tonumber(opts.seconds) or DEFAULT_SECONDS)))
    -- Check the event on a scratch frame first, so a failed replace leaves the old recording intact.
    if seen.events and filter and type(CreateFrame) == "function" then
        local probe = CreateFrame("Frame")
        local good = registerChecked(probe, filter)
        pcall(probe.UnregisterAllEvents, probe)
        if not good then return false, "bad_event" end
    end
    if running then Log.Stop("replaced") end

    eventFilter = seen.events and filter or nil
    if seen.events and not startCapture() then
        if capture then pcall(capture.UnregisterAllEvents, capture) end
        eventFilter = nil
        return false, "bad_event"
    end

    pseudonyms = {}
    generation = generation + 1
    local mine = generation
    running = true
    endAt = NS.LogStore.Clock() + seconds
    NS.LogStore.BeginRecording({startedAt = NS.LogStore.Clock(), started = type(time) == "function" and time() or nil,
        seconds = seconds, categories = ids}, buildHeader(ids, seconds))
    for _, id in ipairs(ids) do active[id] = true end
    NS.LogStore.Note("START", seconds, ids, eventFilter)
    for _, id in ipairs(ids) do call(defs[id].onStart) end

    if C_Timer and type(C_Timer.After) == "function" then
        C_Timer.After(seconds, function()
            if running and generation == mine then Log.Stop("time") end
        end)
    end
    return true
end

----------------------------------------------------------------------
-- Frames and /zlog
----------------------------------------------------------------------
function R.Install()
    if control or type(CreateFrame) ~= "function" then return end
    capture = CreateFrame("Frame")
    capture:SetScript("OnEvent", onCaptureEvent)
    R.frame = capture
    control = CreateFrame("Frame")
    pcall(control.RegisterEvent, control, "PLAYER_LOGOUT")
    control:SetScript("OnEvent", function(_, event)
        if event == "PLAYER_LOGOUT" and running then Log.Stop("logout") end
    end)
    R.control = control
end

local PRESETS = {
    proc = {"combat"},
    crit = {"combat", "nameplates", "crit"},
    shots = {"combat", "gunsound"},
    community = {"community"},
}

local function say(text) A.Print(text) end

local function status()
    local on, remaining = Log.Running()
    local rec = NS.LogStore.Recording()
    local entries = rec and (rec.last - rec.first + 1) or 0
    if on then say(string.format(NS.Text("Aufnahme läuft, noch %d s, %d Einträge", "Recording running, %d s left, %d entries"),
        math.ceil(remaining), entries))
    elseif rec then say(string.format(NS.Text("Aufnahme gespeichert, %d Einträge", "Recording saved, %d entries"), entries))
    else say(NS.Text("Keine Aufnahme", "No recording")) end
end

local function begin(opts)
    if Log.Running() then
        say(NS.Text("Aufnahme läuft – erst /zlog stop", "Recording running – /zlog stop first"))
        return false
    end
    opts.replace = true
    local ok, reason = Log.Start(opts)
    if ok then say(NS.Text("Aufnahme läuft", "Recording running"))
    elseif reason == "bad_event" then say(NS.Text("Unbekanntes Ereignis", "Unknown event"))
    else say(NS.Text("Keine passende Kategorie", "No matching category")) end
    return ok
end

local function seconds(text)
    local value = tonumber(text)
    return value and math.max(1, math.min(MAX_SECONDS, math.floor(value))) or DEFAULT_SECONDS
end

function R.Slash(input)
    if not A.Public(input) or type(input) ~= "string" then input = "" end
    local command, rest = input:match("^%s*(%S*)%s*(.-)%s*$")
    command = string.lower(command or "")
    if command == "" then
        local settings = NS.SettingsUI
        if settings and type(settings.Open) == "function" and type(settings.Resolve) == "function"
            and settings.Resolve("logging") then
            settings.Open("logging")
        else status() end
    elseif command == "start" then begin({categories = {"events"}, seconds = seconds(rest)})
    elseif command == "event" then
        local name, secs = rest:match("^(%S+)%s*(%d*)$")
        begin({categories = {"events"}, seconds = seconds(secs), event = string.upper(name or "")})
    elseif PRESETS[command] then begin({categories = PRESETS[command], seconds = seconds(rest)})
    elseif command == "stop" then Log.Stop("user")
    elseif command == "mark" then
        if not Log.Mark(rest) then say(NS.Text("Keine Aufnahme aktiv", "No recording active")) end
    elseif command == "export" then
        if NS.LogExport and type(NS.LogExport.Show) == "function" then NS.LogExport.Show() else status() end
    elseif command == "clear" then
        Log.Stop("user")
        if NS.LogStore.log then NS.LogStore.log.recording = nil end
    elseif command == "status" then status()
    else say("/zlog start [s] | event NAME [s] | proc | crit | shots | community | stop | mark TEXT | export | clear | status") end -- command syntax, same in both languages
end

SLASH_ZENIALLOG1 = "/zlog"
SlashCmdList.ZENIALLOG = function(input) R.Slash(input) end
