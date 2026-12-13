local _, NS = ...
local M = {}
NS.QuestItemsModel = M
local tr = NS.Text

-- Which quest items in the bags no quest needs any more. Pure logic: everything the game, Questie or
-- RestedXP know arrives in `ctx` (built by Scan.lua), so this file never calls the client.
--
-- Rule of thumb: when in doubt the item stays. Only IDs decide that something may go; the name match
-- and the tooltip lines can only make an item stay.

M.QUEST_CLASS = 12 -- Enum.ItemClass.Questitem

-- Groups of an item.
M.KEEP, M.SAFE, M.LOOSE = "keep", "safe", "loose"

function M.IsQuestItem(item)
    if item.classID == M.QUEST_CLASS then return true end
    local info = item.questInfo
    return type(info) == "table" and (info.isQuestItem == true or info.questID ~= nil)
end

-- Name comparison without colour codes and case.
local function normalize(text)
    if type(text) ~= "string" then return nil end
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    return text:lower()
end

function M.NameInObjectives(name, texts)
    local wanted = normalize(name)
    if not wanted or wanted == "" then return false end
    for _, text in ipairs(texts or {}) do
        local value = normalize(text)
        if value and value:find(wanted, 1, true) then return true end
    end
    return false
end

local function anyActive(ctx, list)
    for _, questID in ipairs(list or {}) do
        if ctx.active[questID] then return questID end
    end
    return nil
end

-- A repeatable quest that hands the item over each time it is taken: out of the log the copy kept is no use,
-- taking the quest again brings a new one. Not for the item that starts the quest.
local function suppliedAgain(ctx, questID, id, starter)
    local questie = ctx.questie
    return questie ~= nil and questID ~= starter and questie.supplies ~= nil and questie.repeatable ~= nil
        and questie.supplies(questID, id) and questie.repeatable(questID) or false
end

local function doneFor(ctx, questID, id, starter)
    return ctx.isCompleted(questID) or suppliedAgain(ctx, questID, id, starter)
end

local function allDone(ctx, list, id, starter)
    for _, questID in ipairs(list) do
        if not doneFor(ctx, questID, id, starter) then return false, questID end
    end
    return true
end

local RESTRICTED = {faction = "otherFaction", race = "otherRace", class = "otherClass"}

-- Every open quest of the item is one the character cannot take: the reason, its quest and a done quest if any.
local function restrictedAll(ctx, list, id, starter)
    local questie = ctx.questie
    if not questie or not questie.restriction then return nil end
    local why, whyQuest, anyDone
    for _, questID in ipairs(list) do
        if doneFor(ctx, questID, id, starter) then
            anyDone = anyDone or questID
        else
            local kind = questie.restriction(questID)
            if not RESTRICTED[kind] then return nil end
            if not why then why, whyQuest = RESTRICTED[kind], questID end
        end
    end
    return why, whyQuest, anyDone
end

local function name(ctx, questID)
    return questID and ctx.questName and ctx.questName(questID) or nil
end

local function isActive(ctx) return function(questID) return ctx.active[questID] == true end end

-- The learned quest of an item when it is no longer in the log: reason and quest, or nil. A link is true or
-- {own = bool}: seen by this character, or only by another one of the account (then it says nothing of abandoning).
local function learnedGone(id, ctx)
    local links = ctx.links and ctx.links[id]
    if type(links) ~= "table" then return nil end
    local lowest
    for questID in pairs(links) do
        if type(questID) == "number" and (not lowest or questID < lowest) then lowest = questID end
    end
    if not lowest then return nil end
    if ctx.isCompleted(lowest) then return "done", lowest end
    local link = links[lowest]
    local own = link == true or (type(link) == "table" and link.own == true)
    return own and "abandoned" or "notInLog", lowest
end

-- What Questie says about quests that are not in the log but may still come: a follow-up quest of a chain
-- that is running, a repeatable quest, or (without any quest needing the item) a quest that rewards it.
local function questieKeeps(id, ctx, related, starter)
    local questie = ctx.questie
    local active = isActive(ctx)
    for _, questID in ipairs(related or {}) do
        if not active(questID) and questie.available and questie.available(questID) and questie.chain and questie.chain(questID, active) then
            return "followUp", questID
        end
    end
    for _, questID in ipairs(related or {}) do
        if not active(questID) and questie.repeatable and questie.repeatable(questID) and not suppliedAgain(ctx, questID, id, starter) then
            return "repeatable", questID
        end
    end
    if (not related or #related == 0) and questie.rewards then
        local rewards = questie.rewards(id)
        if type(rewards) == "table" and #rewards > 0 then return "reward", rewards[1] end
    end
    return nil
end

-- Returns group, reason, questID. Reasons: see M.ReasonText.
-- item: {item, name, classID, hasUse, questInfo = {isQuestItem, questID, isActive}, tooltipQuests = {questID...}}
-- ctx: {keep = {[itemID]=true}, links = {[itemID]={[questID]=true|{own}}}, active = {[questID]=true}, objectiveTexts,
--       objectiveItems = {[itemID]=questID}, specialItems = {[itemID]=questID}, isCompleted(questID), isReady(questID),
--       questName(questID),
--       questie = nil or {needed = {[itemID]=questID}, known(itemID) -> bool|nil, related(itemID) -> {questID}|nil,
--                         rewards(itemID), available(questID), restriction(questID) -> "faction"|"race"|"class"|nil,
--                         supplies(questID, itemID), chain(questID, isActive), repeatable(questID), ready},
--       rxp = nil or {quests(itemID) -> {questID}|nil}}
function M.Classify(item, ctx)
    local id = item.item
    if ctx.keep and ctx.keep[id] then return M.KEEP, "list" end
    local questie, rxp = ctx.questie, ctx.rxp

    local info = item.questInfo
    local starter = type(info) == "table" and info.questID
    if starter then
        if ctx.active[starter] or info.isActive then return M.KEEP, "starterActive", starter end
        if ctx.isCompleted(starter) then
            if questie then
                local reason, questID = questieKeeps(id, ctx, questie.related and questie.related(id), starter)
                if reason then return M.KEEP, reason, questID end
            end
            return M.SAFE, "done", starter
        end
        return M.KEEP, "starterNew", starter
    end

    if ctx.specialItems and ctx.specialItems[id] then
        local owner = ctx.specialItems[id]
        return M.KEEP, "special", type(owner) == "number" and owner or nil
    end
    -- The log names the item of an objective by its ID: no name match needed.
    local wanted = ctx.objectiveItems and ctx.objectiveItems[id]
    if wanted then return M.KEEP, "objectiveID", wanted end
    local tipped = anyActive(ctx, item.tooltipQuests)
    if tipped then return M.KEEP, "tooltip", tipped end
    if M.NameInObjectives(item.name, ctx.objectiveTexts) then
        local owner
        for questID, texts in pairs(ctx.objectives or {}) do
            if M.NameInObjectives(item.name, texts) and (not owner or questID < owner) then owner = questID end
        end
        return M.KEEP, "objective", owner
    end
    if type(info) == "table" and info.isActive then return M.KEEP, "flagged" end

    local related, rxpRelated
    if questie then
        local needed = questie.needed and questie.needed[id]
        if needed then return M.KEEP, "questie", needed end
        if questie.known and questie.known(id) == false then return M.KEEP, "unknown" end
        related = questie.related and questie.related(id)
        local active = type(related) == "table" and anyActive(ctx, related)
        if active then return M.KEEP, "questie", active end
    end
    if rxp then
        rxpRelated = rxp.quests and rxp.quests(id)
        local active = type(rxpRelated) == "table" and anyActive(ctx, rxpRelated)
        if active then return M.KEEP, "rxp", active end
    end
    local links = ctx.links and ctx.links[id]
    if type(links) == "table" then
        local lowest
        for questID in pairs(links) do
            if ctx.active[questID] and (not lowest or questID < lowest) then lowest = questID end
        end
        if lowest then return M.KEEP, "learned", lowest end
    end
    if questie then
        local reason, questID = questieKeeps(id, ctx, related, starter)
        if reason then return M.KEEP, reason, questID end
    end

    local gone, goneQuest = learnedGone(id, ctx)
    if questie and type(related) == "table" and #related > 0 then
        local done, pending = allDone(ctx, related, id, starter)
        -- Safe only once Questie's whole item index is built.
        if done and questie.ready ~= false then return M.SAFE, "done", related[1] end
        if gone then return M.LOOSE, gone, goneQuest end
        if done then return M.LOOSE, "done", related[1] end
        local why, whyQuest, anyDone = restrictedAll(ctx, related, id, starter)
        if anyDone then return M.LOOSE, "done", anyDone end
        if why then return M.LOOSE, why, whyQuest end
        return M.LOOSE, "notInLog", pending
    end
    -- RestedXP and learned links only explain; they never make an item safe.
    if gone then return M.LOOSE, gone, goneQuest end
    if type(rxpRelated) == "table" and #rxpRelated > 0 then
        local done, pending = allDone(ctx, rxpRelated)
        if done then return M.LOOSE, "done", rxpRelated[1] end
        return M.LOOSE, "notInLog", pending
    end
    -- No quest known anywhere, but the item can be used: it may be a part of something else.
    if item.hasUse then return M.KEEP, "use" end
    return M.LOOSE, "none"
end

-- The active quests an item belongs to, by every source that names the quest. The scan stores them as learned links.
function M.Learn(item, ctx)
    local id, out, seen = item.item, {}, {}
    local function add(questID)
        if type(questID) == "number" and ctx.active[questID] and not seen[questID] then
            seen[questID] = true
            out[#out + 1] = questID
        end
    end
    local info = item.questInfo
    if type(info) == "table" then add(info.questID) end
    add(ctx.specialItems and ctx.specialItems[id])
    add(ctx.objectiveItems and ctx.objectiveItems[id])
    for _, questID in ipairs(item.tooltipQuests or {}) do add(questID) end
    for questID, texts in pairs(ctx.objectives or {}) do
        if M.NameInObjectives(item.name, texts) then add(questID) end
    end
    local questie, rxp = ctx.questie, ctx.rxp
    if questie then
        add(questie.needed and questie.needed[id])
        for _, questID in ipairs(questie.related and questie.related(id) or {}) do add(questID) end
    end
    if rxp then
        for _, questID in ipairs(rxp.quests and rxp.quests(id) or {}) do add(questID) end
    end
    table.sort(out)
    return out
end

-- Items whose count rose between two snapshots ({[itemID] = count}). Without an earlier snapshot nothing rose.
function M.RisenItems(before, after)
    local out = {}
    if type(before) ~= "table" then return out end
    for id, count in pairs(after) do
        if count > (before[id] or 0) then out[#out + 1] = id end
    end
    table.sort(out)
    return out
end

M.MAX_LINKS = 2000

-- Keeps the account's links small: past the cap, the items whose newest link is oldest go first.
-- links: {[itemID] = {[questID] = {t = time, ...}}}
function M.PruneLinks(links, cap)
    cap = cap or M.MAX_LINKS
    local items = {}
    for id, quests in pairs(links) do
        local newest = 0
        if type(quests) == "table" then
            for _, link in pairs(quests) do
                local t = type(link) == "table" and tonumber(link.t) or 0
                if t > newest then newest = t end
            end
        end
        items[#items + 1] = {id = id, t = newest}
    end
    if #items <= cap then return #items end
    table.sort(items, function(a, b) if a.t ~= b.t then return a.t < b.t end return a.id < b.id end)
    for index = 1, #items - cap do links[items[index].id] = nil end
    return cap
end

-- The short reason shown in a row.
function M.ReasonText(reason, questID, ctx)
    local quest = name(ctx or {}, questID)
    local function with(de, en, plainDe, plainEn)
        return quest and string.format(tr(de, en), quest) or tr(plainDe, plainEn)
    end
    if reason == "done" then
        return with("Quest abgeschlossen: %s", "Quest completed: %s", "Quest abgeschlossen", "Quest completed")
    elseif reason == "abandoned" then
        return with("Quest abgebrochen: %s", "Quest abandoned: %s", "Quest abgebrochen", "Quest abandoned")
    elseif reason == "notInLog" then
        return with("Quest nicht im Log: %s", "Quest not in log: %s", "Quest nicht im Log", "Quest not in log")
    elseif reason == "followUp" then
        return with("Für Folgequest: %s", "For follow-up quest: %s", "Für Folgequest", "For follow-up quest")
    elseif reason == "otherFaction" then
        return tr("Quest für andere Fraktion", "Quest for the other faction")
    elseif reason == "otherRace" then
        return tr("Quest für andere Völker", "Quest for other races")
    elseif reason == "otherClass" then
        return tr("Quest für andere Klassen", "Quest for other classes")
    end
    return tr("Quest nicht im Log", "Quest not in log")
end

-- The lines the item tooltip adds. Keep reasons without a quest name give no line rather than a vague one.
local KEEP_LINES = {
    starterActive = {"Startet Quest: %s", "Starts quest: %s"}, starterNew = {"Startet Quest: %s", "Starts quest: %s"},
    questie = {"Für Quest: %s", "For quest: %s"}, rxp = {"Für Quest: %s", "For quest: %s"},
    learned = {"Für Quest: %s", "For quest: %s"}, tooltip = {"Für Quest: %s", "For quest: %s"},
    special = {"Für Quest: %s", "For quest: %s"}, objective = {"Für Quest: %s", "For quest: %s"},
    objectiveID = {"Für Quest: %s", "For quest: %s"},
    followUp = {"Für Folgequest: %s", "For follow-up quest: %s"},
    repeatable = {"Für wiederholbare Quest: %s", "For repeatable quest: %s"},
    reward = {"Belohnung aus: %s", "Reward from: %s"},
}

function M.TooltipLines(group, reason, questID, ctx)
    if group == M.KEEP then
        if reason == "list" then return {tr("Auf der Behalten-Liste", "On the keep list")} end
        local text = KEEP_LINES[reason]
        local quest = text and name(ctx, questID)
        if not quest then return {} end
        -- Every objective met: only the hand-in is left.
        if reason == "objectiveID" and ctx.isReady and ctx.isReady(questID) then
            return {string.format(tr("Für Quest: %s (bereit zur Abgabe)", "For quest: %s (ready to turn in)"), quest)}
        end
        return {string.format(tr(text[1], text[2]), quest)}
    end
    return {tr("Nicht mehr benötigt", "No longer needed"), M.ReasonText(reason, questID, ctx)}
end

-- Sorted rows of both groups, and what is known about every quest item ID: {[itemID] = {group, reason, quest, lines}}.
-- `ctx.loose == false` leaves the second group out of the rows (not out of the verdicts).
function M.Build(items, ctx)
    local safe, loose, verdicts = {}, {}, {}
    for _, item in ipairs(items) do
        if M.IsQuestItem(item) then
            local group, reason, questID = M.Classify(item, ctx)
            if not verdicts[item.item] then
                verdicts[item.item] = {group = group, reason = reason, quest = questID, lines = M.TooltipLines(group, reason, questID, ctx)}
            end
            if group ~= M.KEEP and (group == M.SAFE or ctx.loose ~= false) then
                local row = {}
                for key, value in pairs(item) do row[key] = value end
                row.group, row.reason, row.text = group, reason, M.ReasonText(reason, questID, ctx)
                local list = group == M.SAFE and safe or loose
                list[#list + 1] = row
            end
        end
    end
    return safe, loose, verdicts
end
