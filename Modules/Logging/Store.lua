local _, NS = ...
-- Logging core: value encoder, bounded recording buffer and the ZenialUtilityLog SavedVariable.
-- Ported from ZenialDevLogger/Logger.lua. Later logging files build on NS.LogStore.
local S = {}
NS.LogStore = S

S.MAX_ENTRIES = 3000
S.MAX_BYTES = 768 * 1024
S.MAX_LINE = 12000
S.MAX_STRING = 4096
S.MAX_TABLE_ITEMS = 80
S.MAX_DEPTH = 3
S.MAX_PER_SECOND = 250
S.FORMAT = 1

local function secret(value)
    if type(issecretvalue) ~= "function" then return true, "kein Secret-Inspector" end
    local ok, result = pcall(issecretvalue, value)
    if not ok then return true, "Secret-Prüfung fehlgeschlagen" end
    return result == true, result == true and "secret" or nil
end

function S.Readable(value)
    local hidden = secret(value)
    return not hidden
end

local function accessible(value)
    local hidden, why = secret(value)
    if hidden then return false, why end
    if type(value) ~= "table" then return false, "kein table" end
    if type(canaccesstable) ~= "function" then return false, "canaccesstable fehlt" end
    local ok, result = pcall(canaccesstable, value)
    if not ok or result ~= true then return false, "table gesperrt" end
    return true
end

local function quoted(value)
    if #value > S.MAX_STRING then value = value:sub(1, S.MAX_STRING) .. "…<gekürzt>" end
    return string.format("%q", value)
end

local function encode(value, depth, seen)
    local hidden, why = secret(value)
    if hidden then return "<" .. (why or "secret") .. ">" end
    local kind = type(value)
    if kind == "nil" then return "nil" end
    if kind == "boolean" or kind == "number" then return tostring(value) end
    if kind == "string" then return quoted(value) end
    if kind ~= "table" then return "<" .. kind .. ">" end
    if depth >= S.MAX_DEPTH then return "<table:tiefe>" end
    local ok, whyTable = accessible(value)
    if not ok then return "<" .. whyTable .. ">" end
    if seen[value] then return "<table:zyklus>" end
    seen[value] = true
    local out, count, failed = {}, 0, nil
    local iterOK = pcall(function()
        for key, item in pairs(value) do
            count = count + 1
            if count > S.MAX_TABLE_ITEMS then out[#out + 1] = "…<weitere Einträge>"; break end
            out[#out + 1] = "[" .. encode(key, depth + 1, seen) .. "]=" .. encode(item, depth + 1, seen)
        end
    end)
    if not iterOK then failed = "<table:Lesefehler>" end
    seen[value] = nil
    return failed or ("{" .. table.concat(out, ", ") .. "}")
end

function S.Encode(value)
    return encode(value, 0, {})
end

function S.Clock()
    local fn = type(GetTimePreciseSec) == "function" and GetTimePreciseSec or GetTime
    if type(fn) ~= "function" then return 0 end
    local ok, value = pcall(fn)
    if not ok or not S.Readable(value) or type(value) ~= "number" then return 0 end
    return value
end

local function finite(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function whole(value)
    return finite(value) and value == math.floor(value)
end

-- Types alone are not enough: absurd counters must not reach the eviction loop.
local function validRecording(rec)
    if not (type(rec) == "table" and type(rec.meta) == "table" and type(rec.header) == "table"
        and type(rec.entries) == "table") then return false end
    if not (whole(rec.first) and whole(rec.last) and finite(rec.bytes) and finite(rec.dropped) and finite(rec.evicted)) then
        return false
    end
    if rec.first < 1 or rec.first > rec.last + 1 or rec.last - rec.first + 1 > S.MAX_ENTRIES then return false end
    if rec.bytes < 0 or rec.bytes > S.MAX_BYTES or rec.dropped < 0 or rec.evicted < 0 then return false end
    return true
end

-- Reads and repairs the SavedVariable. Anything of a foreign format is replaced, not guessed at.
function S.Init()
    local raw = _G.ZenialUtilityLog
    local log
    if type(raw) == "table" and raw.format == S.FORMAT then
        log = raw
        if type(log.errors) ~= "table" then log.errors = {} end
        if type(log.perf) ~= "table" then log.perf = {} end
        if not validRecording(log.recording) then log.recording = nil end
    else
        log = {format = S.FORMAT, errors = {}, perf = {}}
    end
    _G.ZenialUtilityLog = log
    S.log = log
    S.bucket, S.bucketCount, S.bucketDropped = nil, 0, 0
    return log
end

function S.Recording()
    return S.log and S.log.recording or nil
end

function S.BeginRecording(meta, header)
    if not S.log then S.Init() end
    S.log.recording = {
        meta = type(meta) == "table" and meta or {}, header = type(header) == "table" and header or {},
        entries = {}, first = 1, last = 0, bytes = 0, dropped = 0, evicted = 0,
    }
    S.bucket, S.bucketCount, S.bucketDropped = nil, 0, 0
    return S.log.recording
end

local function store(line)
    local rec = S.Recording()
    if not rec or type(line) ~= "string" then return false end
    if #line > S.MAX_LINE then line = line:sub(1, S.MAX_LINE) .. "…<Zeile gekürzt>" end
    rec.last = rec.last + 1
    rec.entries[rec.last] = line
    rec.bytes = rec.bytes + #line
    while rec.first <= rec.last and (rec.last - rec.first + 1 > S.MAX_ENTRIES or rec.bytes > S.MAX_BYTES) do
        local old = rec.entries[rec.first]
        if type(old) == "string" then rec.bytes = math.max(0, rec.bytes - #old) end
        rec.entries[rec.first] = nil
        rec.first = rec.first + 1
        rec.evicted = rec.evicted + 1
    end
    if rec.first > rec.last then rec.bytes = 0 end
    return true
end
S.Store = store

-- Records that must survive the rate limit (marks, snapshots, summaries).
function S.Note(kind, ...)
    local fields = {string.format("%.3f %s argc=%d", S.Clock(), tostring(kind), select("#", ...))}
    for index = 1, select("#", ...) do
        fields[#fields + 1] = "  [" .. index .. "]=" .. S.Encode((select(index, ...)))
    end
    return store(table.concat(fields, "\n"))
end

-- Rate-limited append for high-frequency sources. Returns true when the line was stored.
-- line may be a function that builds the text; it only runs for lines that pass the rate limit.
function S.Append(line)
    local rec = S.Recording()
    if not rec then return false end
    local t = S.Clock()
    local second = math.floor(t)
    if S.bucket ~= second then
        if (S.bucketDropped or 0) > 0 then
            store(string.format("%.3f <LIMIT> %d Einträge in der vorherigen Sekunde verworfen", t, S.bucketDropped))
        end
        S.bucket, S.bucketCount, S.bucketDropped = second, 0, 0
    end
    S.bucketCount = S.bucketCount + 1
    if S.bucketCount > S.MAX_PER_SECOND then
        S.bucketDropped = S.bucketDropped + 1
        rec.dropped = rec.dropped + 1
        return false
    end
    if type(line) == "function" then
        local ok, built = pcall(line)
        if not ok then return false end
        line = built
    end
    return store(line)
end
