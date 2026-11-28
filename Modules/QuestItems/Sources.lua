local _, NS = ...
local S = {}
NS.QuestItemSources = S

-- Questie and RestedXP are read only when they are loaded, only by quest and item IDs, and only for
-- what a quest in the log needs. Nothing is copied, nothing is required: every read is guarded and a
-- failure simply means "no data from this addon".

local function safe(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, result = pcall(fn, ...)
    if ok then return result end
    return nil
end

local function questieLib()
    local lib = rawget(_G, "LibQuestieDB")
    if type(lib) ~= "table" or type(lib.Quest) ~= "table" then return nil end
    return lib
end

-- RestedXP exposes its data only through the global RXP (it sets it itself for debugging).
local function rxpAddon()
    local addon = rawget(_G, "RXP")
    if type(addon) ~= "table" then return nil end
    return addon
end

function S.QuestieLoaded() return questieLib() ~= nil end
function S.RXPLoaded() return rxpAddon() ~= nil end

-- Text for the settings page: "Questie", "RestedXP", "Questie und RestedXP" or nil.
function S.Found()
    local questie, rxp = S.QuestieLoaded(), S.RXPLoaded()
    if questie and rxp then return NS.Text("Questie und RestedXP", "Questie and RestedXP") end
    if questie then return "Questie" end
    if rxp then return "RestedXP" end
    return nil
end

local function addNeeded(lib, questID, out)
    local objectives = safe(lib.Quest.objectives, questID)
    if type(objectives) == "table" and type(objectives[3]) == "table" then
        for _, entry in ipairs(objectives[3]) do
            local id = type(entry) == "table" and entry[1] or entry
            if type(id) == "number" then out[id] = questID end
        end
    end
    local required = safe(lib.Quest.requiredSourceItems, questID)
    if type(required) == "table" then
        for _, id in ipairs(required) do
            if type(id) == "number" then out[id] = questID end
        end
    end
    local given = safe(lib.Quest.sourceItemId, questID)
    if type(given) == "number" and given > 0 then out[given] = questID end
end

-- Reverse index item -> quests, built once after login in small batches over several frames: the
-- item lists of the quests (handed out, required, objective, quest start) complete what Item.relatedQuests knows.
local INDEX_FIELDS = {"sourceItemId", "requiredSourceItems", "objectives", "startedBy"}
local BATCH = 200

local function indexQuest(index, lib, questID)
    local values = safe(lib.Quest.GetAll, questID, INDEX_FIELDS)
    if type(values) ~= "table" then return end
    local function add(itemID)
        if type(itemID) == "number" and itemID > 0 then
            local list = index[itemID]
            if not list then list = {}; index[itemID] = list end
            list[#list + 1] = questID
        end
    end
    local source, required, objectives, startedBy = values[1], values[2], values[3], values[4]
    add(source)
    if type(required) == "table" then for _, itemID in ipairs(required) do add(itemID) end end
    if type(objectives) == "table" and type(objectives[3]) == "table" then
        for _, entry in ipairs(objectives[3]) do
            if type(entry) == "table" then add(entry[1]) end
        end
    end
    if type(startedBy) == "table" and type(startedBy[3]) == "table" then
        for _, itemID in ipairs(startedBy[3]) do add(itemID) end
    end
end

function S.IndexReady() return S.index ~= nil end

-- Starts the index once; calls onDone when it is complete. Safe to call again and again.
function S.StartIndex(onDone)
    if S.index or S.indexing then return end
    local lib = questieLib()
    if not lib or type(lib.Quest.GetAllIds) ~= "function" or type(lib.Quest.GetAll) ~= "function" then return end
    local ids = safe(lib.Quest.GetAllIds)
    if type(ids) ~= "table" then return end
    S.indexing = true
    local index, position = {}, 1
    local function step()
        local last = math.min(position + BATCH - 1, #ids)
        for i = position, last do indexQuest(index, lib, ids[i]) end
        position = last + 1
        if position <= #ids then
            local timer = _G.C_Timer
            if type(timer) == "table" and type(timer.After) == "function" then timer.After(0, step) else return step() end
        else
            S.index, S.indexing = index, nil
            if onDone then onDone() end
        end
    end
    step()
end

local function hasBit(mask, bit) return math.floor(mask / bit) % 2 == 1 end

-- Race and class of the character as Questie encodes them; nil where unknown.
local function playerMasks(lib)
    local raceMask, classMask
    if safe(lib.RequireContract, 3) and type(lib.Enum) == "table" and type(lib.Enum.raceMaskById) == "table" and type(_G.UnitRace) == "function" then
        local raceID = select(3, _G.UnitRace("player"))
        raceMask = raceID and lib.Enum.raceMaskById[raceID]
    end
    if type(_G.UnitClass) == "function" then
        local classID = select(3, _G.UnitClass("player"))
        if type(classID) == "number" and classID > 0 then classMask = 2 ^ (classID - 1) end
    end
    return raceMask, classMask
end

local MAX_CHAIN = 15

-- {needed, known, related, rewards, available, chain, repeatable, ready, questName} for the quests in the
-- log, or nil without Questie. isCompleted(questID) answers from the game.
function S.Questie(active, isCompleted)
    local lib = questieLib()
    if not lib then return nil end
    local needed = {}
    for questID in pairs(active) do addNeeded(lib, questID, needed) end
    local data = {needed = needed, ready = S.IndexReady()}
    local raceMask, classMask = playerMasks(lib)
    local forPlayer = {}
    local function doable(questID)
        if forPlayer[questID] ~= nil then return forPlayer[questID] end
        local result = true
        if raceMask then
            local races = safe(lib.Quest.requiredRaces, questID)
            if type(races) == "number" and races > 0 and not hasBit(races, raceMask) then result = false end
        end
        if result and classMask then
            local classes = safe(lib.Quest.requiredClasses, questID)
            if type(classes) == "number" and classes > 0 and not hasBit(classes, classMask) then result = false end
        end
        forPlayer[questID] = result
        return result
    end
    -- Not done, doable for race and class, and no exclusive alternative done.
    data.available = function(questID)
        if isCompleted(questID) or not doable(questID) then return false end
        local exclusive = safe(lib.Quest.exclusiveTo, questID)
        if type(exclusive) == "table" then
            for _, other in ipairs(exclusive) do if isCompleted(other) then return false end end
        end
        return true
    end
    data.chain = function(questID, isActive)
        local seen = {}
        local function walk(id, depth)
            if depth > MAX_CHAIN or seen[id] then return false end
            seen[id] = true
            local list = {}
            for _, field in ipairs({"preQuestGroup", "preQuestSingle"}) do
                local quests = safe(lib.Quest[field], id)
                if type(quests) == "table" then for _, q in ipairs(quests) do list[#list + 1] = q end end
            end
            local parent = safe(lib.Quest.parentQuest, id)
            if type(parent) == "number" and parent > 0 then list[#list + 1] = parent end
            for _, pre in ipairs(list) do
                if type(pre) == "number" and (isActive(pre) or walk(pre, depth + 1)) then return true end
            end
            return false
        end
        return walk(questID, 1)
    end
    data.repeatable = function(questID)
        local flags = safe(lib.Quest.specialFlags, questID)
        return type(flags) == "number" and hasBit(flags, 1) and data.available(questID)
    end
    if type(lib.Item) == "table" then
        data.known = function(itemID)
            if type(lib.Item.Exists) == "function" then return safe(lib.Item.Exists, itemID) == true end
            return safe(lib.Item.name, itemID) ~= nil
        end
        local cache = {}
        data.related = function(itemID)
            if cache[itemID] then return cache[itemID] end
            local out, seen = {}, {}
            local function add(questID)
                if type(questID) == "number" and questID > 0 and not seen[questID] then
                    seen[questID] = true
                    out[#out + 1] = questID
                end
            end
            local list = safe(lib.Item.relatedQuests, itemID)
            if type(list) == "table" then for _, questID in ipairs(list) do add(questID) end end
            add(safe(lib.Item.startQuest, itemID))
            if S.index and S.index[itemID] then for _, questID in ipairs(S.index[itemID]) do add(questID) end end
            table.sort(out)
            cache[itemID] = out
            return out
        end
        data.rewards = function(itemID)
            local out = {}
            local list = safe(lib.Item.questRewards, itemID)
            if type(list) == "table" then
                for _, questID in ipairs(list) do
                    if type(questID) == "number" and questID > 0 then out[#out + 1] = questID end
                end
            end
            return out
        end
    end
    data.questName = function(questID) return safe(lib.Quest.name, questID) end
    return data
end

local function addQuest(map, itemID, questID)
    if type(itemID) ~= "number" or type(questID) ~= "number" then return end
    local list = map[itemID]
    if not list then list = {}; map[itemID] = list end
    for _, known in ipairs(list) do if known == questID then return end end
    list[#list + 1] = questID
end

-- item -> quests from RestedXP: the .collect list of the guides read so far and its three tables of
-- quest -> item (a value can be one item or a list).
function S.RXP()
    local addon = rxpAddon()
    if not addon then return nil end
    local map = {}
    local ok = pcall(function()
        if type(addon.questItemList) == "table" then
            for itemID, questID in pairs(addon.questItemList) do addQuest(map, itemID, questID) end
        end
        for _, field in ipairs({"questCompleteItems", "questTurnInItems", "questAcceptItems"}) do
            local list = addon[field]
            if type(list) == "table" then
                for questID, value in pairs(list) do
                    if type(value) == "table" then
                        for _, itemID in pairs(value) do addQuest(map, itemID, questID) end
                    else
                        addQuest(map, value, questID)
                    end
                end
            end
        end
    end)
    if not ok then return nil end
    return {quests = function(itemID) return map[itemID] end}
end
