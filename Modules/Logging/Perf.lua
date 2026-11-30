local _, NS = ...
-- Always-on performance measurement per loaded addon: CPU through the game's profiler (cheap, every
-- 2 s), memory rarely (UpdateAddOnMemoryUsage is expensive and never runs in combat), growth and a
-- session summary that is written to ZenialUtilityLog.perf on logout. CPU history stays in memory.
local P = {}
NS.LogPerf = P
local A = NS.Adapter

P.CPU_INTERVAL = 2
P.MEMORY_INTERVAL = 300
P.HISTORY = 60
P.FIRST_SAMPLE_DELAY = 30
P.GROWTH_WINDOW = 1800
P.GROWTH_MIN_SPAN = 600
P.CPU_WARN, P.CPU_BAD = 0.3, 1.0
P.GROWTH_WARN, P.GROWTH_BAD = 256, 1024
P.ERRORS_WARN, P.ERRORS_BAD = 1, 10

local stats = {}     -- folder name -> {name, title, cpu, history, memoryKB, samples, peak, sum, count}
local order = {}     -- folder names of loaded addons
local listed = false
local cpuTicker, memoryTicker, frame
local pending, firstScheduled = false, false

local function clock()
    local value = A.Call(GetTime)
    return type(value) == "number" and value or 0
end

local function enabled()
    local db = NS.App and NS.App.db
    return not (db and db.logAlwaysOn == false)
end

local function metricKey()
    local enum = _G.Enum and _G.Enum.AddOnProfilerMetric
    return enum and enum.RecentAverageTime
end

local function profilerReady()
    local api = _G.C_AddOnProfiler
    return api and type(api.GetAddOnMetric) == "function" and metricKey() ~= nil
end

-- Rebuilds the list of loaded addons; statistics of addons that stay loaded are kept.
local function refreshList()
    local api = _G.C_AddOns
    if not api or type(api.GetNumAddOns) ~= "function" then return end
    local out = {}
    for index = 1, tonumber(A.Call(api.GetNumAddOns)) or 0 do
        local name, title = A.Call(api.GetAddOnInfo, index)
        if type(name) == "string" and A.Call(api.IsAddOnLoaded, name) == true then
            out[#out + 1] = name
            local row = stats[name]
            if not row then
                row = {name = name, history = {}, samples = {}, peak = 0, sum = 0, count = 0}
                stats[name] = row
            end
            row.title = type(title) == "string" and title ~= "" and title or name
        end
    end
    order = out
    listed = true
end

local function ensureList()
    if not listed then refreshList() end
end

local function cpuTick()
    ensureList()
    if not profilerReady() then return end
    local api, key = _G.C_AddOnProfiler, metricKey()
    for _, name in ipairs(order) do
        local row = stats[name]
        local value = A.Call(api.GetAddOnMetric, name, key)
        if type(value) == "number" and value == value then
            row.cpu = value
            local history = row.history
            history[#history + 1] = value
            if #history > P.HISTORY then table.remove(history, 1) end
            if value > row.peak then row.peak = value end
            row.sum, row.count = row.sum + value, row.count + 1
        end
    end
end

local function growthOf(row)
    local samples = row.samples
    local last = samples[#samples]
    if not last then return nil end
    local oldest
    for _, sample in ipairs(samples) do
        if last.t - sample.t <= P.GROWTH_WINDOW then oldest = sample; break end
    end
    if not oldest or last.t - oldest.t < P.GROWTH_MIN_SPAN then return nil end
    return (last.kb - oldest.kb) / ((last.t - oldest.t) / 60)
end

-- Refuses in combat and catches up after it. Task 7 calls this when the page opens.
function P.MeasureMemoryNow()
    if A.Combat() then pending = true; return false end
    pending = false
    if type(_G.UpdateAddOnMemoryUsage) ~= "function" or type(_G.GetAddOnMemoryUsage) ~= "function" then return false end
    A.Call(_G.UpdateAddOnMemoryUsage)
    refreshList()
    local now = clock()
    for _, name in ipairs(order) do
        local row = stats[name]
        local kb = A.Call(_G.GetAddOnMemoryUsage, name)
        if type(kb) == "number" and kb == kb then
            row.memoryKB = kb
            local samples = row.samples
            samples[#samples + 1] = {t = now, kb = kb}
            while #samples > 1 and now - samples[1].t > P.GROWTH_WINDOW do table.remove(samples, 1) end
        end
    end
    return true
end

-- Errors of this session only (since login), not the stored history of the last days.
local function errorsByAddon()
    if NS.LogErrors and type(NS.LogErrors.SessionByAddon) == "function" then
        local ok, counts = pcall(NS.LogErrors.SessionByAddon)
        if ok and type(counts) == "table" then return counts end
    end
    return {}
end

local RANK = {ok = 1, warn = 2, bad = 3}

local function level(value, warn, bad)
    if type(value) ~= "number" then return "ok" end
    if value >= bad then return "bad" end
    if value >= warn then return "warn" end
    return "ok"
end

function P.Severity(cpu, growth, errors)
    local worst = "ok"
    for _, item in ipairs({level(cpu, P.CPU_WARN, P.CPU_BAD), level(growth, P.GROWTH_WARN, P.GROWTH_BAD),
        level(errors, P.ERRORS_WARN, P.ERRORS_BAD)}) do
        if RANK[item] > RANK[worst] then worst = item end
    end
    return worst
end

function P.Rows()
    ensureList()
    local errors = errorsByAddon()
    local rows = {}
    for _, name in ipairs(order) do
        local row = stats[name]
        local growth = growthOf(row)
        local count = errors[name] or 0
        local history = {}
        for index, value in ipairs(row.history) do history[index] = value end
        rows[#rows + 1] = {
            name = name, title = row.title, zenial = name:lower():sub(1, 6) == "zenial",
            cpu = row.cpu, cpuHistory = history, memoryKB = row.memoryKB or 0,
            growthKBPerMin = growth, errors = count, severity = P.Severity(row.cpu, growth, count),
        }
    end
    table.sort(rows, function(a, b)
        if RANK[a.severity] ~= RANK[b.severity] then return RANK[a.severity] > RANK[b.severity] end
        local ca, cb = a.cpu or -1, b.cpu or -1
        if ca ~= cb then return ca > cb end
        return a.name < b.name
    end)
    return rows
end

function P.Summary()
    ensureList()
    local out = {}
    for _, name in ipairs(order) do
        local row = stats[name]
        out[name] = {
            peakCpu = row.count > 0 and row.peak or nil,
            avgCpu = row.count > 0 and row.sum / row.count or nil,
            memoryKB = row.memoryKB, growthKBPerMin = growthOf(row),
        }
    end
    return out
end

local function writeSummary()
    local log = NS.LogStore and NS.LogStore.log
    if not log or not next(stats) then return end
    local ok, saved = pcall(time)
    log.perf = {saved = ok and type(saved) == "number" and saved or 0, addons = P.Summary()}
end

local function stopTickers()
    if cpuTicker then cpuTicker:Cancel(); cpuTicker = nil end
    if memoryTicker then memoryTicker:Cancel(); memoryTicker = nil end
end

function P.SettingsChanged()
    if not enabled() then stopTickers(); return end
    if cpuTicker or not (_G.C_Timer and type(C_Timer.NewTicker) == "function") then return end
    cpuTicker = C_Timer.NewTicker(P.CPU_INTERVAL, cpuTick)
    memoryTicker = C_Timer.NewTicker(P.MEMORY_INTERVAL, P.MeasureMemoryNow)
    -- No synchronous scan here: it would hitch the login and sample a low baseline while addons still load.
    if not firstScheduled and type(C_Timer.After) == "function" then
        firstScheduled = true
        C_Timer.After(P.FIRST_SAMPLE_DELAY, function()
            firstScheduled = false
            if cpuTicker and enabled() then P.MeasureMemoryNow() end
        end)
    end
end

function P.Install()
    if frame or type(CreateFrame) ~= "function" then return end
    frame = CreateFrame("Frame")
    for _, event in ipairs({"PLAYER_REGEN_ENABLED", "PLAYER_LOGOUT", "ADDON_LOADED"}) do pcall(frame.RegisterEvent, frame, event) end
    frame:SetScript("OnEvent", function(_, event)
        if event == "ADDON_LOADED" then
            refreshList()
        elseif event == "PLAYER_REGEN_ENABLED" then
            if pending and enabled() then P.MeasureMemoryNow() end
        elseif event == "PLAYER_LOGOUT" then
            pcall(writeSummary)
        end
    end)
    P.SettingsChanged()
end
