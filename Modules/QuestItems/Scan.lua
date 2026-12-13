local _, NS = ...
local Scan = {}
NS.QuestItemScan = Scan
local A, M, S = NS.Adapter, NS.QuestItemsModel, NS.QuestItemSources

-- Reads the bags, the bank (only while it is open), the quest log and (when allowed) Questie or RestedXP,
-- then lets the model decide. It changes nothing in the game. The last result stays in Scan.last for the
-- window, the marks and the tooltip.

local function db() return NS.App.db end

local function itemIDFromLink(link)
    if type(link) ~= "string" then return nil end
    local id = link:match("item:(%d+)")
    return id and tonumber(id) or nil
end

local function bagList()
    local list = {0, 1, 2, 3, 4}
    local index = _G.Enum and _G.Enum.BagIndex
    if type(index) == "table" and type(index.Keyring) == "number" then list[#list + 1] = index.Keyring end
    return list
end

-- The containers of the bank, as far as the client has them: the bank tabs of Forever, otherwise the bank and its bags.
function Scan.BankBags()
    local out = {}
    local index = _G.Enum and _G.Enum.BagIndex
    local api = _G.C_Container
    if type(index) ~= "table" or type(api) ~= "table" then return out end
    local function add(id)
        if type(id) == "number" and (tonumber(A.Call(api.GetContainerNumSlots, id)) or 0) > 0 then out[#out + 1] = id end
    end
    if index.CharacterBankTab_1 ~= nil then
        local n = 1
        while index["CharacterBankTab_" .. n] ~= nil do add(index["CharacterBankTab_" .. n]); n = n + 1 end
    else
        add(index.Bank)
        local n = 1
        while index["BankBag_" .. n] ~= nil do add(index["BankBag_" .. n]); n = n + 1 end
    end
    table.sort(out)
    return out
end

-- Quest IDs the tooltip of a bag item names. Only when the client has both line types.
local function tooltipQuests(bag, slot)
    local lineTypes = _G.Enum and _G.Enum.TooltipDataLineType
    local api = _G.C_TooltipInfo
    if type(lineTypes) ~= "table" or type(api) ~= "table" then return nil end
    local title, objective = lineTypes.QuestTitle, lineTypes.QuestObjective
    if title == nil and objective == nil then return nil end
    local data = A.Call(api.GetBagItem, bag, slot)
    if type(data) ~= "table" or type(data.lines) ~= "table" then return nil end
    local out = {}
    for _, line in ipairs(data.lines) do
        local ok, kind, id = pcall(function() return line.type, line.id end)
        if ok and A.Public(kind) and A.Public(id) and type(id) == "number"
            and ((title ~= nil and kind == title) or (objective ~= nil and kind == objective)) then
            out[#out + 1] = id
        end
    end
    return out
end

-- Quest log: {active, names, objectiveTexts, objectives, objectiveItems, specialItems} or nil, "collapsed" when not
-- every quest is listed. An objective that names its item by ID goes to objectiveItems; only the others are text.
local function readLog()
    local api = _G.C_QuestLog
    local log = {active = {}, names = {}, objectiveTexts = {}, objectives = {}, objectiveItems = {}, specialItems = {}}
    if type(api) ~= "table" then return nil, "collapsed" end
    local shown, total = A.Call(api.GetNumQuestLogEntries)
    local found = 0
    for index = 1, tonumber(shown) or 0 do
        local info = A.Call(api.GetInfo, index)
        if type(info) == "table" and not info.isHeader and type(info.questID) == "number" and info.questID > 0 then
            local questID = info.questID
            found = found + 1
            log.active[questID] = true
            log.names[questID] = info.title
            local objectives = A.Call(api.GetQuestObjectives, questID)
            log.objectives[questID] = {}
            for _, objective in ipairs(type(objectives) == "table" and objectives or {}) do
                if type(objective) == "table" then
                    local itemID = objective.type == "item" and objective.itemID
                    if type(itemID) == "number" and A.Public(itemID) and itemID > 0 then
                        log.objectiveItems[itemID] = log.objectiveItems[itemID] or questID
                    elseif type(objective.text) == "string" then
                        log.objectiveTexts[#log.objectiveTexts + 1] = objective.text
                        log.objectives[questID][#log.objectives[questID] + 1] = objective.text
                    end
                end
            end
            local special = itemIDFromLink((A.Call(_G.GetQuestLogSpecialItemInfo, index)))
            if special then log.specialItems[special] = questID end
        end
    end
    if total ~= nil and found < (tonumber(total) or 0) then return nil, "collapsed" end
    return log
end

-- Every quest item in the given containers, in order.
local function readContainers(list)
    local api, items = _G.C_Container, _G.C_Item
    local out = {}
    if type(api) ~= "table" or type(items) ~= "table" then return out end
    for _, bag in ipairs(list) do
        for slot = 1, tonumber(A.Call(api.GetContainerNumSlots, bag)) or 0 do
            local info = A.Call(api.GetContainerItemInfo, bag, slot)
            if type(info) == "table" and info.itemID and info.hyperlink then
                local classID = select(6, A.Call(items.GetItemInfoInstant, info.itemID))
                local questInfo = A.Call(api.GetContainerItemQuestInfo, bag, slot)
                local item = {bag = bag, slot = slot, item = info.itemID, link = info.hyperlink, icon = info.iconFileID,
                    name = info.itemName, count = info.stackCount or 1, classID = classID,
                    questInfo = type(questInfo) == "table" and questInfo or nil}
                if M.IsQuestItem(item) then
                    item.tooltipQuests = tooltipQuests(bag, slot)
                    item.hasUse = A.Call(items.GetItemSpell, info.itemID) ~= nil
                    out[#out + 1] = item
                end
            end
        end
    end
    return out
end

local function serverTime()
    return tonumber(A.Call(_G.GetServerTime)) or (type(_G.time) == "function" and tonumber(_G.time())) or 0
end

local function faction() return (A.Call(_G.UnitFactionGroup, "player")) end

-- Links of the whole account: {[itemID] = {[questID] = {f = {[faction] = true}, c = {[character] = true}, t = time}}}.
local function shared()
    local data = db()
    data.questItemLinks = type(data.questItemLinks) == "table" and data.questItemLinks or {}
    return data.questItemLinks
end

local function addLink(itemID, questID)
    local list = shared()
    list[itemID] = type(list[itemID]) == "table" and list[itemID] or {}
    local link = type(list[itemID][questID]) == "table" and list[itemID][questID] or {}
    link.f = type(link.f) == "table" and link.f or {}
    link.c = type(link.c) == "table" and link.c or {}
    local side, scope = faction(), A.Scope()
    if side then link.f[side] = true end
    if scope then link.c[scope] = true end
    link.t = serverTime()
    list[itemID][questID] = link
end

-- What the character may use of the links: its own (also those stored per character before links were shared)
-- and those of characters of its faction. {[itemID] = {[questID] = {own = bool}}}, read item by item.
local function linkView()
    local account, side, scope = shared(), faction(), A.Scope()
    local old = NS.Characters.Data("questItems").links
    old = type(old) == "table" and old or {}
    return setmetatable({}, {__index = function(view, itemID)
        local out
        local function put(questID, own)
            if type(questID) ~= "number" then return end
            out = out or {}
            out[questID] = {own = own or (out[questID] and out[questID].own) or false}
        end
        if type(old[itemID]) == "table" then
            for questID in pairs(old[itemID]) do put(questID, true) end
        end
        if type(account[itemID]) == "table" then
            for questID, link in pairs(account[itemID]) do
                if type(link) == "table" then
                    local own = scope ~= nil and type(link.c) == "table" and link.c[scope] == true
                    local same = side ~= nil and type(link.f) == "table" and link.f[side] == true
                    if own or same then put(questID, own) end
                end
            end
        end
        rawset(view, itemID, out or false)
        return out or false
    end})
end

-- Every match of an item with a quest in the log is remembered for the account, by IDs.
local function learn(ctx, items)
    for _, item in ipairs(items) do
        for _, questID in ipairs(M.Learn(item, ctx)) do addLink(item.item, questID) end
    end
    M.PruneLinks(shared())
end

local function context(log)
    local data = db()
    local api = _G.C_QuestLog
    local ctx = {
        keep = NS.Characters.Data("questItems").keep or {}, links = linkView(),
        active = log.active, objectiveTexts = log.objectiveTexts, objectives = log.objectives,
        objectiveItems = log.objectiveItems, specialItems = log.specialItems,
        loose = data.questItemsLoose ~= false,
    }
    ctx.isCompleted = function(questID)
        return type(api) == "table" and A.Call(api.IsQuestFlaggedCompleted, questID) == true
    end
    -- A quest in the log with every objective met.
    ctx.isReady = function(questID)
        return log.active[questID] == true and type(api) == "table" and A.Call(api.IsComplete, questID) == true
    end
    if data.questItemsAddons ~= false then
        ctx.questie = S.Questie(log.active, ctx.isCompleted)
        ctx.rxp = S.RXP()
    end
    ctx.questName = function(questID)
        local name = log.names[questID]
        if not name and type(api) == "table" then name = A.Call(api.GetTitleForQuestID, questID) end
        if not name and ctx.questie and ctx.questie.questName then name = ctx.questie.questName(questID) end
        return type(name) == "string" and name or nil
    end
    return ctx
end

-- Counts of the quest items in the bags, by item ID.
local function counts(items)
    local out = {}
    for _, item in ipairs(items) do out[item.item] = (out[item.item] or 0) + (item.count or 1) end
    return out
end

local ACCEPT_SECONDS = 5
local BANK_FIELDS = {"bag", "slot", "item", "link", "icon", "name", "count", "classID", "hasUse", "tooltipQuests"}

-- The bank while it is open: remembered for the character, because the quest marks of its items can only be read now.
local function readBank()
    local items = readContainers(Scan.BankBags())
    local saved = {}
    for _, item in ipairs(items) do
        local copy = {}
        for _, key in ipairs(BANK_FIELDS) do copy[key] = item[key] end
        local info = item.questInfo
        if type(info) == "table" then copy.questInfo = {isQuestItem = info.isQuestItem, questID = info.questID} end
        saved[#saved + 1] = copy
    end
    NS.Characters.Data("questItems").bank = {t = serverTime(), items = saved}
    return items
end

local function savedBank()
    local bank = NS.Characters.Data("questItems").bank
    if type(bank) ~= "table" or type(bank.items) ~= "table" then return nil end
    return bank
end

function Scan.SetBankOpen(open) Scan.bankOpen = open == true end

-- One full pass: bags, bank, learning, rows and verdicts. Returns the result, or nil and "collapsed".
function Scan.Update()
    local items = readContainers(bagList())
    local now = tonumber(A.Call(_G.GetTime)) or 0
    local after = counts(items)
    local risen = M.RisenItems(Scan.counts, after)
    Scan.counts = after
    local accepted = Scan.accepted
    if accepted and now - accepted.time <= ACCEPT_SECONDS then
        for _, itemID in ipairs(risen) do addLink(itemID, accepted.quest) end
    elseif accepted then
        Scan.accepted = nil
    end
    local liveBank = Scan.bankOpen and readBank() or nil

    local log, problem = readLog()
    if not log then
        Scan.last = {problem = problem}
        NS.QuestItemMarks.Update(nil)
        return nil, problem
    end
    if db().questItemsAddons ~= false then S.StartIndex(function() if NS.QuestItems then NS.QuestItems.Schedule() end end) end
    local ctx = context(log)
    learn(ctx, items)
    ctx.links = linkView() -- read again: this pass may have learned new links
    local safeRows, looseRows, verdicts = M.Build(items, ctx)
    local result = {safe = safeRows, loose = looseRows, verdicts = verdicts, bank = {}}

    -- The bank list comes from the last visit; only an open bank is also marked.
    local bank = savedBank()
    if bank then
        local bankSafe, bankLoose, bankVerdicts = M.Build(bank.items, ctx)
        for _, row in ipairs(bankSafe) do row.inBank = true; result.bank[#result.bank + 1] = row end
        for _, row in ipairs(bankLoose) do row.inBank = true; result.bank[#result.bank + 1] = row end
        result.bankTime = bank.t
        for itemID, verdict in pairs(bankVerdicts) do
            if not verdicts[itemID] then verdicts[itemID] = verdict end
        end
    end
    result.bankOpen = Scan.bankOpen == true
    result.liveBank = liveBank ~= nil
    Scan.last = result
    NS.QuestItemMarks.Update(result)
    return result
end

Scan.Run = Scan.Update
Scan.Observe = Scan.Update

-- The player accepted a quest: items that arrive in the next seconds were handed out for it.
function Scan.Accepted(questID)
    if type(questID) ~= "number" then return end
    Scan.Update()
    Scan.accepted = {quest = questID, time = tonumber(A.Call(_G.GetTime)) or 0}
end

function Scan.ForgetCounts() Scan.counts, Scan.accepted = nil, nil end
