local _, NS = ...
local R = {loot = {}, rolls = {}}
NS.MasterLoot = R
local A, L, M, tr = NS.Adapter, NS.Logic, NS.MasterLootModel, NS.Text

-- Rolls for the master looter: pick an item from the open corpse (or Alt-click one), start the round, read the group's
-- /roll lines, hand the item out. The window asks twice before it gives an item away; nothing is given by a timer.

local DEFAULT_SECONDS, MIN_SECONDS, MAX_SECONDS = 15, 5, 120
local LAST_CALL = 5
-- The client's lines may come a moment after the time is up.
local GRACE = 1
-- Late rolls of a finished round must not open the roll window for /roll.
local OWNED_AFTER = 15
local GIVE_TIMEOUT = 3

local function enabled()
    local db = NS.App.db
    return db ~= nil and db.modExtras == true and db.masterLoot == true
end

local function now() return tonumber(A.Call(GetTime)) or 0 end
local function serverTime() return tonumber(A.Call(_G.GetServerTime)) or 0 end
function R.Store() return NS.Characters.Data("masterLoot") end
local function refresh() if NS.MasterLootWindow then NS.MasterLootWindow.Refresh() end end
local function status(text) R.status = text; refresh() end

function R.IsMasterLooter()
    local api, methods = _G.C_PartyInfo, _G.Enum and _G.Enum.LootMethod
    if not api then return false end
    local method, party, raid = A.Call(api.GetLootMethod)
    if method == nil or method ~= (methods and methods.Masterlooter or 2) then return false end
    if party == 0 then return true end
    return raid ~= nil and A.Call(UnitIsUnit, "raid" .. raid, "player") == true
end

----------------------------------------------------------------------
-- Settings of the window
----------------------------------------------------------------------
function R.Seconds()
    local value = tonumber(R.Store().seconds) or DEFAULT_SECONDS
    return math.max(MIN_SECONDS, math.min(MAX_SECONDS, math.floor(value)))
end
function R.SetSeconds(value) R.Store().seconds = tonumber(value); refresh() end

function R.Note()
    local note = R.Store().note
    return type(note) == "string" and note or tr("/roll für MS, /roll 99 für OS", "/roll for MS, /roll 99 for OS")
end
function R.SetNote(value) R.Store().note = tostring(value or ""):gsub("[|\n]", "") end

function R.Wins(name) return tonumber(M.Wins(R.Store(), serverTime())[name]) or 0 end
function R.ResetWins() R.Store().wins = nil; refresh() end

----------------------------------------------------------------------
-- Group
----------------------------------------------------------------------
-- Own name first, then the group: {{name, class}}.
function R.Members()
    local list, seen = {}, {}
    local function add(unit)
        local name, realm = A.Call(UnitName, unit)
        if type(name) ~= "string" then return end
        if unit ~= "player" and type(realm) == "string" and realm ~= "" then name = name .. "-" .. realm end
        if seen[name] then return end
        seen[name] = true
        list[#list + 1] = {name = name, class = select(2, A.Call(UnitClass, unit))}
    end
    add("player")
    for _, unit in ipairs(A.GroupUnits()) do add(unit) end
    return list
end

local function channel(warning)
    if A.Call(IsInRaid) == true then
        local may = warning and (A.Call(_G.UnitIsGroupLeader, "player") == true or A.Call(_G.UnitIsGroupAssistant, "player") == true)
        return may and "RAID_WARNING" or "RAID"
    end
    return A.Call(IsInGroup) == true and "PARTY" or nil
end

local function say(text, warning)
    local where = channel(warning)
    if where then A.Call(SendChatMessage, text, where) end
    return where ~= nil
end

----------------------------------------------------------------------
-- Item
----------------------------------------------------------------------
-- A running round keeps its item.
function R.Select(link)
    if R.Rolling() or type(link) ~= "string" or not link:find("|Hitem:", 1, true) then return false end
    if link ~= R.link then R.rolls, R.recipient, R.closedAt = {}, nil, nil end
    R.link, R.status = link, nil
    R.Disarm()
    return true
end

function R.Clear()
    if R.Rolling() then return end
    R.link, R.rolls, R.recipient, R.closedAt = nil, {}, nil, nil
    R.Disarm()
    status(nil)
end

local function readLoot()
    R.loot = {}
    local threshold = tonumber(A.Call(_G.GetLootThreshold)) or 2
    for slot = 1, tonumber(A.Call(GetNumLootItems)) or 0 do
        local link = A.Call(_G.GetLootSlotLink, slot)
        local icon, _, count, _, quality = A.Call(GetLootSlotInfo, slot)
        if type(link) == "string" and link:find("|Hitem:", 1, true) and (tonumber(quality) or 0) >= threshold then
            R.loot[#R.loot + 1] = {slot = slot, link = link, icon = icon, count = count, quality = quality}
        end
    end
end

-- The slot of the chosen item in the open corpse, read again from the client right before it is used.
local function lootSlot()
    for _, item in ipairs(R.loot) do
        if item.link == R.link and A.Call(_G.GetLootSlotLink, item.slot) == R.link then return item.slot end
    end
end
function R.InLoot() return R.link ~= nil and lootSlot() ~= nil end

----------------------------------------------------------------------
-- Round
----------------------------------------------------------------------
function R.Rolling() return R.endsAt ~= nil end
function R.Left() return R.endsAt and math.max(0, math.ceil(R.endsAt - now())) or 0 end
-- True while /roll lines belong to this window.
function R.Owns() return R.Rolling() or (R.closedAt ~= nil and now() - R.closedAt < OWNED_AFTER) end

local kindName = {main = "MS", off = "OS"}
function R.KindName(kind) return kindName[kind] end

local ticker = CreateFrame("Frame")
local shownSecond
local function tick()
    local left = R.endsAt - now()
    if left <= LAST_CALL and not R.lastCall then
        R.lastCall = true
        say(string.format(tr("Noch %d Sekunden für %s", "%d seconds left for %s"), LAST_CALL, R.link))
    end
    if left <= -GRACE then R.Stop(); return end
    if R.Left() ~= shownSecond then shownSecond = R.Left(); refresh() end
end

function R.Start()
    if R.Rolling() then return false end
    if not R.link then status(tr("Erst einen Gegenstand wählen.", "Choose an item first.")); return false end
    if not channel() then status(tr("Dafür braucht es eine Gruppe.", "This needs a group.")); return false end
    local seconds, note = R.Seconds(), R.Note()
    R.rolls, R.recipient, R.closedAt, R.status = {}, nil, nil, nil
    R.Disarm()
    R.endsAt = now() + seconds
    R.lastCall = seconds <= LAST_CALL + 3
    local text = string.format(tr("%s: %d Sekunden zum Würfeln.", "%s: %d seconds to roll."), R.link, seconds)
    say(note ~= "" and text .. " " .. note or text, true)
    ticker:SetScript("OnUpdate", tick)
    refresh()
    return true
end

function R.Stop()
    if not R.Rolling() then return end
    ticker:SetScript("OnUpdate", nil)
    R.endsAt, R.closedAt = nil, now()
    local best, text = M.Best(R.rolls), nil
    if #best == 0 then
        text = tr("Würfeln beendet, kein gültiger Wurf.", "Rolling is over, no valid roll.")
    elseif #best == 1 then
        R.recipient = best[1].name
        text = string.format(tr("Würfeln beendet. Höchster Wurf: %s mit %d (%s)", "Rolling is over. Highest roll: %s with %d (%s)"),
            best[1].name, best[1].roll, kindName[best[1].kind])
    else
        local names = {}
        for _, row in ipairs(best) do names[#names + 1] = row.name end
        text = string.format(tr("Würfeln beendet. Gleichstand mit %d (%s): %s", "Rolling is over. Tie at %d (%s): %s"),
            best[1].roll, kindName[best[1].kind], table.concat(names, ", "))
    end
    say(text)
    status(text)
end

local function systemMessage(message)
    if not R.Rolling() or type(message) ~= "string" or not A.Public(message) then return end
    R.pattern = R.pattern or L.RollPattern(_G.RANDOM_ROLL_RESULT)
    local row = L.ParseRoll(message, R.pattern)
    if not row then return end
    local own = NS.Helpers.IsOwnName(row.name)
    if not own and not NS.Helpers.IsGroupMember(row.name) then return end
    if own then row.name = A.Call(UnitName, "player") or row.name end
    M.Add(R.rolls, row)
    refresh()
end

----------------------------------------------------------------------
-- Award
----------------------------------------------------------------------
function R.SetRecipient(name) R.recipient = name; R.Disarm(); refresh() end
function R.Disenchanter() return R.Store().disenchanter end
function R.SetDisenchanter(name) R.Store().disenchanter = name; R.Disarm(); refresh() end
function R.Disarm() R.armed = nil end

local function finish(gift)
    R.pending = nil
    if gift.disenchant then
        say(string.format(tr("%s wird entzaubert von %s.", "%s will be disenchanted by %s."), gift.link, gift.name))
    else
        local row = gift.row
        if row and row.kind == "main" then M.AddWin(R.Store(), row.name, serverTime()) end
        say(string.format(tr("%s geht an %s%s.", "%s goes to %s%s."), gift.link, gift.name,
            row and row.kind and string.format(" (%s, %d)", kindName[row.kind], row.roll) or ""))
    end
    -- A second copy in the same corpse keeps the round: the winner leaves the list, the next one can be chosen.
    local copy = false
    for _, item in ipairs(gift.slot and R.loot or {}) do
        if item.link == gift.link and item.slot ~= gift.slot then copy = true end
    end
    if copy then
        for index, row in ipairs(R.rolls) do if row == gift.row then table.remove(R.rolls, index); break end end
        R.recipient = nil
    -- Only the item of this gift is cleared; the master looter may have chosen the next one already.
    elseif R.link == gift.link and not R.Rolling() then
        R.link, R.rolls, R.recipient = nil, {}, nil
    end
    status(gift.trade and string.format(tr("%s vergeben. Jetzt an %s handeln.", "%s awarded. Now trade it to %s."), gift.link, gift.name)
        or string.format(tr("%s an %s vergeben.", "%s given to %s."), gift.link, gift.name))
end

-- kind: "award" | "disenchant". The first click arms the button, the second one gives the item.
function R.Give(kind)
    if R.Rolling() or R.pending or not R.link then return false end
    local name = R.recipient
    if kind == "disenchant" then name = R.Disenchanter() end
    if not name then status(tr("Erst einen Spieler wählen.", "Choose a player first.")); return false end
    local key = kind .. ":" .. name .. ":" .. R.link
    if R.armed ~= key then R.armed = key; refresh(); return false end
    R.Disarm()
    local gift = {link = R.link, name = name, disenchant = kind == "disenchant", row = kind == "award" and M.Find(R.rolls, name) or nil}
    local slot = lootSlot()
    if not slot then gift.trade = true; finish(gift); return true end
    local candidates = {}
    for index = 1, tonumber(_G.MAX_RAID_MEMBERS) or 40 do
        local candidate = A.Call(_G.GetMasterLootCandidate, slot, index)
        if type(candidate) == "string" then candidates[index] = candidate end
    end
    local index = M.Candidate(candidates, name)
    if not index then
        status(string.format(tr("%s kann diesen Gegenstand gerade nicht bekommen.", "%s cannot receive this item right now."), name))
        return false
    end
    -- Announced and counted only after the client has taken the item out of the corpse.
    gift.slot, gift.at = slot, now()
    R.pending = gift
    A.Call(_G.GiveMasterLoot, slot, index)
    if _G.C_Timer then
        _G.C_Timer.After(GIVE_TIMEOUT, function()
            if R.pending ~= gift then return end
            R.pending = nil
            status(string.format(tr("%s wurde nicht vergeben.", "%s was not given out."), gift.link))
        end)
    end
    refresh()
    return true
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
local function lootOpened()
    if not R.IsMasterLooter() then return end
    readLoot()
    if #R.loot == 0 then return end
    if not R.link then R.Select(R.loot[1].link) end
    NS.MasterLootWindow.Show()
end

local function lootCleared(slot)
    local gift = R.pending
    if gift and gift.slot == slot then finish(gift) end
    if #R.loot > 0 then readLoot(); refresh() end
end

local listener = A.Listener({
    LOOT_OPENED = lootOpened,
    LOOT_SLOT_CLEARED = lootCleared,
    LOOT_CLOSED = function() R.loot = {}; refresh() end,
    CHAT_MSG_SYSTEM = systemMessage,
})

local hooked
local function hookClicks()
    if hooked or type(_G.HandleModifiedItemClick) ~= "function" or type(hooksecurefunc) ~= "function" then return end
    hooked = true
    hooksecurefunc("HandleModifiedItemClick", function(link)
        if not enabled() or A.Call(_G.IsAltKeyDown) ~= true or A.Shift() or A.Call(_G.IsControlKeyDown) == true then return end
        if A.Public(link) and R.IsMasterLooter() and R.Select(link) then NS.MasterLootWindow.Show() end
    end)
end

function R.SettingsChanged()
    listener:Set(enabled())
    if enabled() then hookClicks(); return end
    if R.Rolling() then ticker:SetScript("OnUpdate", nil); R.endsAt = nil end
    R.loot, R.pending = {}, nil
    if NS.MasterLootWindow then NS.MasterLootWindow.Hide() end
end
