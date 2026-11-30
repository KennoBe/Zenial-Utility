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
local sessionTotal = 0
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
    local limit = now() - E.MAX_AGE
    for key, entry in pairs(index) do
        if entry.last < limit then index[key] = nil end
    end
    local list = sorted()
    for position = E.MAX_ERRORS + 1, #list do
        index[list[position].key] = nil
    end
    persist()
end

local function add(key, addon, message, stack, locals)
    local stamp = now()
    local entry = index[key]
    if entry then
        entry.count, entry.last = entry.count + 1, stamp
    else
        index[key] = {key = key, addon = addon, message = message, stack = stack, locals = locals,
            count = 1, first = stamp, last = stamp}
        prune()
    end
    sessionTotal = sessionTotal + 1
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

local function handler(message, ...)
    if not busy then
        busy = true
        -- Capture inside the handler: pcall adds one frame, so level 3 skips pcall and this handler.
        local stack
        if type(debugstack) == "function" then
            local ok, value = pcall(debugstack, 3)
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
        busy = false
    end
    if previous then return previous(message, ...) end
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
    index, sessionTotal = {}, 0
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
    if type(seterrorhandler) == "function" then seterrorhandler(handler) end
    if type(CreateFrame) == "function" then
        frame = CreateFrame("Frame")
        for _, event in ipairs({"ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN"}) do pcall(frame.RegisterEvent, frame, event) end
        frame:SetScript("OnEvent", function(_, event, addon, func) pcall(blocked, event, addon, func) end)
    end
end

function E.List()
    return sorted()
end

function E.Count()
    return sessionTotal
end

function E.Clear()
    index, sessionTotal = {}, 0
    if NS.LogStore.log then persist() end
    refreshBadge()
end

function E.SettingsChanged()
    refreshBadge()
end
