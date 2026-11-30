local _, NS = ...
-- Always-on Lua error capture (BugSack replacement). Chains the previous error handler and keeps
-- a bounded, deduplicated error list in ZenialUtilityLog.errors. Also records blocked actions.
local E = {}
NS.LogErrors = E

E.MAX_ERRORS = 200
E.MAX_AGE = 7 * 86400
E.MAX_STACK = 4096
E.MAX_LOCALS = 2048
E.MAX_MESSAGE = 1024

local previous, installed, busy
local index = {}      -- key -> persisted entry
local size = 0        -- number of entries in index
local byMessage = {}  -- normalised message -> key, for the storm fast path
local lastPrune = 0
local windowStart, windowCalls = 0, 0
local bugGrabberOn, noted = false, false
local sessionTotal = 0
local sessionByAddon = {}   -- addon -> errors since login (the stored counts include older sessions)

E.STORM_CALLS = 20    -- handler calls per second above which only known errors are counted
local lastBadge, badgePending = nil, false
local frame

local function now()
    local ok, value = pcall(time)
    if ok and type(value) == "number" and value == value then return value end
    return 0
end

local function readable(value)
    return NS.LogStore.Readable(value)
end

local function cut(value, limit)
    if #value > limit then return value:sub(1, limit) .. "…" end
    return value
end

-- Always returns a plain string; secret or foreign values become a placeholder or an encoded copy.
local function text(value, limit)
    if not readable(value) then return "<secret>" end
    if type(value) ~= "string" then value = NS.LogStore.Encode(value) end
    return cut(value, limit)
end

local function refreshBadge()
    local hub = _G.ZenialMinimapHub
    if not (hub and type(hub.RefreshBadge) == "function") then return end
    local ok, clock = pcall(GetTime)
    clock = ok and type(clock) == "number" and clock or 0
    if lastBadge and clock - lastBadge < 1 then
        if not badgePending and C_Timer and C_Timer.After then
            badgePending = true
            C_Timer.After(1, function()
                badgePending = false
                lastBadge = nil
                refreshBadge()
            end)
        end
        return
    end
    lastBadge = clock
    pcall(hub.RefreshBadge)
end

-- Addon folder of the first Interface/AddOns/<Name>/ path found in the given strings.
function E.AddonFrom(...)
    for position = 1, select("#", ...) do
        local source = select(position, ...)
        if type(source) == "string" and readable(source) then
            local name = source:match("Interface[/\\]AddOns[/\\]([^/\\:%]]+)[/\\]")
            if name then return name end
        end
    end
    return "?"
end

local function enabled()
    local db = NS.App and NS.App.db
    return not (db and db.logAlwaysOn == false)
end

local function sorted()
    local out = {}
    for _, entry in pairs(index) do out[#out + 1] = entry end
    table.sort(out, function(a, b)
        if a.last ~= b.last then return a.last > b.last end
        return a.key < b.key
    end)
    return out
end

local function persist()
    -- Refill the existing table so the SavedVariable keeps its identity.
    local log = NS.LogStore.log
    if type(log.errors) ~= "table" then log.errors = {} end
    local list = log.errors
    for position = #list, 1, -1 do list[position] = nil end
    for stale in pairs(list) do list[stale] = nil end
    for _, entry in pairs(index) do list[#list + 1] = entry end
end

local function prune()
    lastPrune = now()
    local limit = lastPrune - E.MAX_AGE
    for key, entry in pairs(index) do
        if entry.last < limit then index[key] = nil end
    end
    local list = sorted()
    for position = E.MAX_ERRORS + 1, #list do
        index[list[position].key] = nil
    end
    size = 0
    for _ in pairs(index) do size = size + 1 end
    byMessage = {}
    persist()
end

local function normalize(message)
    return (message:gsub("0x%x+", "0x"))
end

local function add(key, addon, message, stack, locals)
    local stamp = now()
    local entry = index[key]
    if entry then
        entry.count, entry.last = entry.count + 1, stamp
    else
        entry = {key = key, addon = addon, message = message, stack = stack, locals = locals,
            count = 1, first = stamp, last = stamp}
        index[key] = entry
        size = size + 1
        byMessage[normalize(message)] = key
        local log = NS.LogStore.log
        if log and type(log.errors) == "table" then log.errors[#log.errors + 1] = entry end
        -- Pruning sorts the whole list, so it runs when the list is full or from time to time, not per new key.
        if size > E.MAX_ERRORS or stamp - lastPrune >= 60 then prune() end
    end
    sessionTotal = sessionTotal + 1
    sessionByAddon[entry.addon] = (sessionByAddon[entry.addon] or 0) + 1
    refreshBadge()
end

-- Leading frames of our own handler (and the pcall around it) are not the error's origin.
local function trimStack(stack)
    local lines, first = {}, 1
    for line in (stack .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
    while first <= #lines do
        local line = lines[first]
        if line:find("Logging[/\\]Errors%.lua") or line:find("%[C%]: in function [`'<]?pcall") then
            first = first + 1
        else
            break
        end
    end
    return table.concat(lines, "\n", first)
end

-- Builds message, stack, addon and dedupe key. Returns nil while recording is off.
local function prepare(message, rawStack)
    if not enabled() then return nil end
    local hidden = not readable(message)
    local msg = hidden and "<secret>" or text(message, E.MAX_MESSAGE)
    local stack = trimStack(type(rawStack) == "string" and text(rawStack, E.MAX_STACK) or "")
    local addon = hidden and E.AddonFrom(stack) or E.AddonFrom(msg, stack)
    local key = msg:gsub("0x%x+", "0x") .. "\n" .. (stack:match("^[^\n]*") or "")
    return key, addon, msg, stack
end

local function clockNow()
    local ok, value = pcall(GetTime)
    if ok and type(value) == "number" and value == value then return value end
    return 0
end

-- Storm path: only the counter of an already known error moves; nothing is captured.
local function countKnown(message)
    sessionTotal = sessionTotal + 1
    if not readable(message) or type(message) ~= "string" then return end
    local key = byMessage[normalize(cut(message, E.MAX_MESSAGE))]
    local entry = key and index[key]
    if entry then
        entry.count, entry.last = entry.count + 1, now()
        sessionByAddon[entry.addon] = (sessionByAddon[entry.addon] or 0) + 1
    end
end

-- Stack level that skips the error handler frames, as the Blizzard and BugGrabber handlers compute it.
-- The pcall around debugstack adds one frame of its own.
local function stackLevel()
    if type(GetCallstackHeight) == "function" and type(GetErrorCallstackHeight) == "function" then
        local okA, height = pcall(GetCallstackHeight)
        local okB, errorHeight = pcall(GetErrorCallstackHeight)
        if okA and okB and type(height) == "number" and type(errorHeight) == "number" then
            return math.max(1, height - (errorHeight - 1) + 1)
        end
    end
    return 3
end

local function handler(message, ...)
    if not busy and enabled() then
        busy = true
        local stamp = clockNow()
        if stamp - windowStart >= 1 or stamp < windowStart then windowStart, windowCalls = stamp, 0 end
        windowCalls = windowCalls + 1
        if windowCalls > E.STORM_CALLS then
            pcall(countKnown, message)
        else
            -- Capture inside the handler: pcall adds one frame, so the level skips pcall and this handler.
            local stack
            if type(debugstack) == "function" then
                local ok, value = pcall(debugstack, stackLevel())
                if ok then stack = value end
            end
            local ok, key, addon, msg, trimmed = pcall(prepare, message, stack)
            if ok and key then
                local locals = ""
                if not index[key] and type(debuglocals) == "function" then
                    local got, value = pcall(debuglocals, 3)
                    if got and value ~= nil then locals = text(value, E.MAX_LOCALS) end
                end
                pcall(add, key, addon, msg, trimmed, locals)
            end
        end
        busy = false
    end
    if previous then return previous(message, ...) end
end

-- BugGrabber takes over the error handler and disables seterrorhandler, so its callback is the way in.
local function fromBugGrabber(...)
    if busy then return end
    local object
    for position = 1, select("#", ...) do
        local value = select(position, ...)
        if type(value) == "table" and rawget(value, "message") ~= nil then object = value; break end
        if (type(value) == "number" or type(value) == "string") and type(_G.BugGrabber) == "table"
            and type(_G.BugGrabber.GetErrorByID) == "function" then
            local ok, found = pcall(_G.BugGrabber.GetErrorByID, _G.BugGrabber, value)
            if ok and type(found) == "table" then object = found; break end
        end
    end
    if not object then return end
    busy = true
    pcall(function()
        local message = object.message
        -- Blocked actions come from our own events already.
        if type(message) == "string" and readable(message)
            and (message:find("^%[ADDON_ACTION_BLOCKED%]") or message:find("^%[ADDON_ACTION_FORBIDDEN%]")) then return end
        local key, addon, msg, stack = prepare(message, type(object.stack) == "string" and object.stack or nil)
        if not key then return end
        local locals = ""
        if not index[key] and object.locals ~= nil then locals = text(object.locals, E.MAX_LOCALS) end
        add(key, addon, msg, stack, locals)
    end)
    busy = false
end

local function subscribeBugGrabber()
    if bugGrabberOn then return true end
    local registry = _G.EventRegistry
    if type(_G.BugGrabber) ~= "table" or type(registry) ~= "table" or type(registry.RegisterCallback) ~= "function" then
        return false
    end
    local ok = pcall(registry.RegisterCallback, registry, "BugGrabber.BugGrabbed", fromBugGrabber, E)
    bugGrabberOn = ok and true or false
    return bugGrabberOn
end

-- Our handler can be replaced later without chaining. Without a BugGrabber callback that is worth one note.
function E.CheckHandler()
    if type(geterrorhandler) ~= "function" or geterrorhandler() == handler then return true end
    if subscribeBugGrabber() then return false end
    if not noted and enabled() then
        noted = true
        local msg = "Error handler replaced by another addon; Lua errors may not be recorded"
        add("ZENIAL_NOTE_HANDLER_REPLACED", "ZenialUtility", msg, "", "")
    end
    return false
end

local function blocked(event, addon, func)
    if not enabled() then return end
    local who, what = text(addon, 200), text(func, 200)
    local msg = event .. " " .. who .. " " .. what
    add(msg, who, msg, "", "")
end

local function validEntry(entry)
    if type(entry) ~= "table" then return nil end
    local count, first, last = entry.count, entry.first, entry.last
    local key = entry.key
    if key == nil then key = entry.sig end
    if type(key) ~= "string" or type(entry.message) ~= "string" then return nil end
    if type(count) ~= "number" or count ~= count or count < 1 then return nil end
    if type(first) ~= "number" or first ~= first or type(last) ~= "number" or last ~= last then return nil end
    return {
        key = cut(key, E.MAX_MESSAGE + E.MAX_STACK), addon = type(entry.addon) == "string" and entry.addon or "?",
        message = cut(entry.message, E.MAX_MESSAGE),
        stack = type(entry.stack) == "string" and cut(entry.stack, E.MAX_STACK) or "",
        locals = type(entry.locals) == "string" and cut(entry.locals, E.MAX_LOCALS) or "",
        count = math.floor(count), first = first, last = last,
    }
end

-- Installs the handler once; reads and repairs the persisted list first.
function E.Install()
    if installed then return end
    installed = true
    if not NS.LogStore.log then NS.LogStore.Init() end
    index, sessionTotal, size, byMessage, sessionByAddon = {}, 0, 0, {}, {}
    local raw = NS.LogStore.log.errors
    if type(raw) == "table" then
        for _, item in pairs(raw) do
            local entry = validEntry(item)
            if entry then
                local known = index[entry.key]
                if not known or known.last < entry.last then index[entry.key] = entry end
            end
        end
    end
    prune()
    if type(geterrorhandler) == "function" then previous = geterrorhandler() end
    if type(seterrorhandler) == "function" then pcall(seterrorhandler, handler) end
    -- !BugGrabber replaces seterrorhandler with an empty function, so this call may not have taken effect.
    if type(geterrorhandler) == "function" and geterrorhandler() ~= handler then subscribeBugGrabber() end
    if type(CreateFrame) == "function" then
        frame = CreateFrame("Frame")
        for _, event in ipairs({"ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN"}) do pcall(frame.RegisterEvent, frame, event) end
        pcall(frame.RegisterEvent, frame, "PLAYER_LOGIN")
        frame:SetScript("OnEvent", function(_, event, addon, func)
            if event == "PLAYER_LOGIN" then pcall(E.CheckHandler) else pcall(blocked, event, addon, func) end
        end)
    end
end

function E.List()
    return sorted()
end

function E.SessionByAddon()
    local copy = {}
    for addon, count in pairs(sessionByAddon) do copy[addon] = count end
    return copy
end

function E.Count()
    return sessionTotal
end

function E.Clear()
    index, sessionTotal, size, byMessage, sessionByAddon = {}, 0, 0, {}, {}
    if NS.LogStore.log then persist() end
    refreshBadge()
end

function E.SettingsChanged()
    refreshBadge()
end
