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

-- One field of a quest or item: through its own reader (lib.Quest.objectives(id)) or through Get(id, field).
local function field(entity, id, name)
    if type(entity) ~= "table" then return nil end
    local ok, reader = pcall(function() return entity[name] end)
    if ok and type(reader) == "function" then return safe(reader, id) end
    return safe(entity.Get, id, name)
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
    local objectives = field(lib.Quest, questID, "objectives")
    if type(objectives) == "table" and type(objectives[3]) == "table" then
        for _, entry in ipairs(objectives[3]) do
            local id = type(entry) == "table" and entry[1] or entry
            if type(id) == "number" then out[id] = questID end
        end
    end
    local required = field(lib.Quest, questID, "requiredSourceItems")
    if type(required) == "table" then
        for _, id in ipairs(required) do
            if type(id) == "number" then out[id] = questID end
        end
    end
    local given = field(lib.Quest, questID, "sourceItemId")
    if type(given) == "number" and given > 0 then out[given] = questID end
end

-- Reverse index item -> quests over every quest (handed out, required, objective, quest start): completes what
-- Item.relatedQuests knows. Built once in the background, with a time limit per step, and kept in the saved
-- variables until QuestieDB itself changes.
local INDEX_FIELDS = {"sourceItemId", "requiredSourceItems", "objectives", "startedBy"}
local INDEX_SCHEMA = 1
local STEP_MS = 2         -- at most this long per step, whatever the machine
local STEP_SECONDS = 0.05 -- pause between steps
local STEP_QUESTS = 200   -- per step where the client has no precise clock

local function indexQuest(index, lib, questID)
    local values = safe(lib.Quest.GetAll, questID, INDEX_FIELDS)
    if type(values) ~= "table" then return end
    local function add(itemID)
        if type(itemID) == "number" and itemID > 0 then
            local list = index[itemID]
            if not list then list = {}; index[itemID] = list end
            for _, known in ipairs(list) do if known == questID then return end end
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

-- Which QuestieDB the index was built from: "Version/X-BUILD-COMMIT/X-Flavor", or nil where the client cannot say.
local function dataVersion(lib)
    local addons = rawget(_G, "C_AddOns")
    local get = type(addons) == "table" and addons.GetAddOnMetadata or rawget(_G, "GetAddOnMetadata")
    if type(get) ~= "function" then return nil end
    local name = type(lib.addonName) == "string" and lib.addonName or "QuestieDB"
    local version = safe(get, name, "Version")
    if type(version) ~= "string" or version == "" then return nil end
    local commit, flavor = safe(get, name, "X-BUILD-COMMIT"), safe(get, name, "X-Flavor")
    return string.format("%s/%s/%s", version, type(commit) == "string" and commit or "?", type(flavor) == "string" and flavor or "?")
end

local function store() return NS.App and NS.App.db end

function S.IndexReady() return S.index ~= nil end

-- Loads the saved index or starts building it; calls onDone when a build is complete. Safe to call again and again.
function S.StartIndex(onDone)
    if S.index or S.indexing then return end
    local lib = questieLib()
    if not lib or type(lib.Quest.GetAllIds) ~= "function" or type(lib.Quest.GetAll) ~= "function" then return end
    local version = dataVersion(lib)
    local db = store()
    local saved = db and db.questieIndex
    if version and type(saved) == "table" and saved.version == version and saved.schema == INDEX_SCHEMA and type(saved.items) == "table" then
        S.index = saved.items
        return
    end
    local ids = safe(lib.Quest.GetAllIds)
    if type(ids) ~= "table" then return end
    S.indexing = true
    local index, position = {}, 1
    local clock = rawget(_G, "debugprofilestop")
    local function step()
        local started = type(clock) == "function" and clock() or nil
        local count = 0
        repeat
            local questID = ids[position]
            if questID == nil then break end
            position = position + 1
            count = count + 1
            indexQuest(index, lib, questID)
        until (started and clock() - started >= STEP_MS) or (not started and count >= STEP_QUESTS)
        if position <= #ids then
            local timer = rawget(_G, "C_Timer")
            if type(timer) == "table" and type(timer.After) == "function" then timer.After(STEP_SECONDS, step) else return step() end
        else
            S.index, S.indexing = index, nil
            if version and db then db.questieIndex = {version = version, schema = INDEX_SCHEMA, items = index} end
            if onDone then onDone() end
        end
    end
    step()
end

local function hasBit(mask, bit) return math.floor(mask / bit) % 2 == 1 end

-- Race masks that stand for a whole faction: the original ones and those of the Burning Crusade. They predate the
-- races added since (the Skyborne of Forever), so they are matched by faction, not by bit.
local FACTION_MASKS = {[77] = "Alliance", [1101] = "Alliance", [178] = "Horde", [690] = "Horde"}
-- Each faction's race bits, for masks that are neither: human, dwarf, night elf, gnome, draenei, High Order
-- Skyborne; orc, undead, tauren, troll, blood elf, Windshaper Skyborne.
local FACTION_BITS = {Alliance = {1, 4, 8, 64, 1024, 2 ^ 32}, Horde = {2, 16, 32, 128, 512, 2 ^ 33}}
local SKYBORNE_BITS = {[95] = 2 ^ 32, [96] = 2 ^ 33}

local function namesAny(races, bits)
    for _, bit in ipairs(bits) do if hasBit(races, bit) then return true end end
    return false
end

-- Race bit, class bit and faction of the character; nil where unknown.
local function player()
    local raceBit, classBit
    local raceID = type(_G.UnitRace) == "function" and select(3, _G.UnitRace("player"))
    if type(raceID) == "number" and raceID > 0 then raceBit = SKYBORNE_BITS[raceID] or 2 ^ (raceID - 1) end
    local classID = type(_G.UnitClass) == "function" and select(3, _G.UnitClass("player"))
    if type(classID) == "number" and classID > 0 then classBit = 2 ^ (classID - 1) end
    local faction = type(_G.UnitFactionGroup) == "function" and _G.UnitFactionGroup("player") or nil
    return raceBit, classBit, faction
end

-- Why the character cannot take a quest: "class", "faction", "race", or nil when it can.
local function restriction(races, classes, me)
    if type(classes) == "number" and classes > 0 and me.class and not hasBit(classes, me.class) then return "class" end
    if type(races) ~= "number" or races <= 0 then return nil end
    local whole = FACTION_MASKS[races]
    if whole then return me.faction and whole ~= me.faction and "faction" or nil end
    if not me.race or hasBit(races, me.race) then return nil end
    local alliance, horde = namesAny(races, FACTION_BITS.Alliance), namesAny(races, FACTION_BITS.Horde)
    if me.faction and alliance and not horde and me.faction ~= "Alliance" then return "faction" end
    if me.faction and horde and not alliance and me.faction ~= "Horde" then return "faction" end
    return "race"
end

-- Questie's own lists of quests that are not there to be done: unused or removed, and the AQ war effort unless the
-- player has Questie show it. Quests it hides only until their phase of Forever opens still come.
local HIDDEN_LISTS = {
    {module = "QuestieCorrections", field = "hiddenQuests"},
    {module = "QuestieQuestBlacklist", field = "AQWarEffortQuests", shownBy = "showAQWarEffortQuests"},
}

local function importModule(name)
    local loader = rawget(_G, "QuestieLoader")
    if type(loader) ~= "table" or type(loader.ImportModule) ~= "function" then return nil end
    local ok, module = pcall(loader.ImportModule, loader, name)
    return ok and type(module) == "table" and module or nil
end

local function shownByQuestie(option)
    local questie = rawget(_G, "Questie")
    local ok, value = pcall(function() return questie.db.profile[option] end)
    return ok and value == true
end

-- Quests of phases of Forever that have not opened yet, or false when Questie keeps no such list.
local function comingQuests()
    local phases = importModule("ContentPhases")
    if not phases then return false end
    local ok, list = pcall(function()
        local active = phases.activePhases
        if type(phases.BlacklistForeverQuestsByPhase) ~= "function" or type(active) ~= "table" or type(active.Forever) ~= "number" then return nil end
        return phases.BlacklistForeverQuestsByPhase({}, active.Forever)
    end)
    return ok and type(list) == "table" and list or false
end

local function hiddenCheck()
    local lists, coming = {}, nil
    for _, entry in ipairs(HIDDEN_LISTS) do
        local module = importModule(entry.module)
        if module then lists[#lists + 1] = {module = module, field = entry.field, shownBy = entry.shownBy} end
    end
    return function(questID)
        for _, list in ipairs(lists) do
            -- Questie replaces these tables while it starts, so they are looked up each time.
            local quests = list.module[list.field]
            if type(quests) == "table" and quests[questID] == true and not (list.shownBy and shownByQuestie(list.shownBy)) then
                if coming == nil then coming = comingQuests() end
                return not (coming and coming[questID] == true)
            end
        end
        return false
    end
end

-- The standing with a faction, counted from the start of Neutral, or nil.
local function standing(factionID)
    local api = rawget(_G, "C_Reputation")
    local A = NS.Adapter
    if type(api) == "table" and type(api.GetFactionDataByID) == "function" then
        local data = A.Call(api.GetFactionDataByID, factionID)
        local value = type(data) == "table" and data.currentStanding
        if type(value) == "number" and A.Public(value) then return value end
        return nil
    end
    local value = select(6, A.Call(rawget(_G, "GetFactionInfoByID"), factionID))
    if type(value) == "number" and A.Public(value) then return value end
    return nil
end

local MAX_CHAIN = 15

-- {needed, known, related, rewards, available, restriction, supplies, chain, repeatable, ready, questName} for the
-- quests in the log, or nil without Questie. isCompleted(questID) answers from the game.
function S.Questie(active, isCompleted)
    local lib = questieLib()
    if not lib then return nil end
    local needed = {}
    for questID in pairs(active) do addNeeded(lib, questID, needed) end
    local data = {needed = needed, ready = S.IndexReady()}
    local raceBit, classBit, faction = player()
    local me = {race = raceBit, class = classBit, faction = faction}
    local isHidden = hiddenCheck()
    local restricted = {}
    data.restriction = function(questID)
        if restricted[questID] == nil then
            restricted[questID] = restriction(field(lib.Quest, questID, "requiredRaces"), field(lib.Quest, questID, "requiredClasses"), me) or false
        end
        return restricted[questID] or nil
    end
    -- A standing too high closes the quests that win back an angered faction.
    local function tooWellLiked(questID)
        local limit = field(lib.Quest, questID, "requiredMaxRep")
        if type(limit) ~= "table" or type(limit[1]) ~= "number" or type(limit[2]) ~= "number" then return false end
        local value = standing(limit[1])
        return value ~= nil and value >= limit[2]
    end
    -- Not done, doable for faction, race and class, not hidden by Questie, standing not too high, and no
    -- exclusive alternative done.
    data.available = function(questID)
        if isCompleted(questID) or data.restriction(questID) or isHidden(questID) or tooWellLiked(questID) then return false end
        local exclusive = field(lib.Quest, questID, "exclusiveTo")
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
            for _, name in ipairs({"preQuestGroup", "preQuestSingle"}) do
                local quests = field(lib.Quest, id, name)
                if type(quests) == "table" then for _, q in ipairs(quests) do list[#list + 1] = q end end
            end
            local parent = field(lib.Quest, id, "parentQuest")
            if type(parent) == "number" and parent > 0 then list[#list + 1] = parent end
            for _, pre in ipairs(list) do
                if type(pre) == "number" and (isActive(pre) or walk(pre, depth + 1)) then return true end
            end
            return false
        end
        return walk(questID, 1)
    end
    data.repeatable = function(questID)
        local flags = field(lib.Quest, questID, "specialFlags")
        return type(flags) == "number" and hasBit(flags, 1) and data.available(questID)
    end
    -- The containers the item comes out of (QuestieDB's itemDrops of the item).
    local function containers(itemID)
        local list = type(lib.Item) == "table" and field(lib.Item, itemID, "itemDrops")
        return type(list) == "table" and list or {}
    end
    -- Whether the quest hands the item over: as its source item, or inside a container it hands over.
    data.supplies = function(questID, itemID)
        local given = field(lib.Quest, questID, "sourceItemId")
        if type(given) ~= "number" or given <= 0 then return false end
        if given == itemID then return true end
        for _, container in ipairs(containers(itemID)) do if container == given then return true end end
        return false
    end
    if type(lib.Item) == "table" then
        data.known = function(itemID)
            if type(lib.Item.Exists) == "function" then return safe(lib.Item.Exists, itemID) == true end
            return field(lib.Item, itemID, "name") ~= nil
        end
        local function directly(itemID, add)
            local list = field(lib.Item, itemID, "relatedQuests")
            if type(list) == "table" then for _, questID in ipairs(list) do add(questID) end end
            if S.index and S.index[itemID] then for _, questID in ipairs(S.index[itemID]) do add(questID) end end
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
            directly(itemID, add)
            add(field(lib.Item, itemID, "startQuest"))
            -- What comes out of a container a quest hands over belongs to that quest too.
            for _, container in ipairs(containers(itemID)) do
                directly(container, function(questID)
                    if type(questID) == "number" and field(lib.Quest, questID, "sourceItemId") == container then add(questID) end
                end)
            end
            table.sort(out)
            cache[itemID] = out
            return out
        end
        data.rewards = function(itemID)
            local out = {}
            local list = field(lib.Item, itemID, "questRewards")
            if type(list) == "table" then
                for _, questID in ipairs(list) do
                    if type(questID) == "number" and questID > 0 then out[#out + 1] = questID end
                end
            end
            return out
        end
    end
    data.questName = function(questID) return field(lib.Quest, questID, "name") end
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
        for _, name in ipairs({"questCompleteItems", "questTurnInItems", "questAcceptItems"}) do
            local list = addon[name]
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
