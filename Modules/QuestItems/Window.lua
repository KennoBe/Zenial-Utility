local _, NS = ...
local Q = {rows = {}}
NS.QuestItems = Q
local T, A, tr = NS.Theme, NS.Adapter, NS.Text

-- The list of quest items no quest in the log needs. It only reads and shows; an item goes when the
-- player clicks "Destroy" on its row (through the destroy path of Inventory.lua), or it moves to the
-- character's keep list with "Keep".

local HEIGHT, ROW_HEIGHT, HEAD_HEIGHT = 440, 30, 26
-- The page of the shared window is 690 wide; the scroll rail takes 16 of it.
local WIDTH = NS.Window.metrics.pageWidth - 16
local BUTTON_W = 96

local function db() return NS.App.db end

-- Needs the module group of the inventory and the switch of the feature.
local function enabled() return db().modInventory ~= false and db().questItems == true end

local function canDestroy() return db().modInventory ~= false and db().destroyGray == true and not A.Combat() end

local function keepList()
    local data = NS.Characters.Data("questItems")
    data.keep = type(data.keep) == "table" and data.keep or {}
    return data.keep
end

function Q.KeepCount()
    local count = 0
    for _ in pairs(keepList()) do count = count + 1 end
    return count
end

function Q.ClearKeep()
    NS.Characters.Data("questItems").keep = {}
    Q.Refresh()
end

function Q.Keep(row)
    if not row or not row.item then return false end
    keepList()[row.item] = true
    Q.Refresh()
    return true
end

local function loadPosition()
    local saved = NS.Characters.Data("questItems").window
    if type(saved) ~= "table" then return nil end
    if type(saved.point) == "string" then return saved.point, saved.relative, saved.x, saved.y end
end

local function savePosition(point, relative, x, y)
    NS.Characters.Data("questItems").window = {point = point, relative = relative, x = x, y = y}
end

local function createRow(f, index)
    local row = CreateFrame("Frame", nil, f.content)
    row:SetSize(f.content:GetWidth(), ROW_HEIGHT)
    row.head = T.Text(row, "", "GameFontNormal", "gold")
    row.head:SetPoint("LEFT", 4, 0)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(24, 24)
    row.icon:SetPoint("LEFT", 4, 0)
    row.item = T.Text(row, "", "GameFontHighlightSmall", "text")
    row.item:SetPoint("LEFT", 34, 0); row.item:SetWidth(210); row.item:SetWordWrap(false)
    row.reason = T.Text(row, "", "GameFontHighlightSmall", "muted")
    row.reason:SetPoint("LEFT", 248, 0); row.reason:SetWidth(WIDTH - 248 - 2 * BUTTON_W - 18); row.reason:SetWordWrap(false)
    row.keep = T.Button(row, tr("Behalten", "Keep"), BUTTON_W, 24, function(self) Q.Keep(self:GetParent().entry) end, "secondary")
    row.keep:SetPoint("RIGHT", -(BUTTON_W + 10), 0)
    row.destroy = T.Button(row, tr("Zerstören", "Destroy"), BUTTON_W, 24, function(self)
        local entry = self:GetParent().entry
        if entry then NS.Inventory.RequestDestroyRow(entry) end
    end, "danger")
    row.destroy:SetPoint("RIGHT", -4, 0)
    f.rows[index] = row
    return row
end

local function showHeading(row, text, y)
    row.entry = nil
    row.head:SetText(text); row.head:Show()
    row.icon:Hide(); row.item:Hide(); row.reason:Hide(); row.keep:Hide(); row.destroy:Hide()
    row:SetHeight(HEAD_HEIGHT)
    row:ClearAllPoints(); row:SetPoint("TOPLEFT", 0, -y)
    row:Show()
    return HEAD_HEIGHT
end

local function showItem(row, entry, y, destroyAllowed)
    row.entry = entry
    row.head:Hide()
    row.icon:SetTexture(entry.icon); row.icon:Show()
    local text = entry.link
    if (entry.count or 1) > 1 then text = text .. " ×" .. entry.count end
    row.item:SetText(text); row.item:Show()
    row.reason:SetText(entry.text or ""); row.reason:Show()
    row.keep:Show()
    row.destroy:Show()
    row.destroy:SetEnabled(destroyAllowed)
    row:SetHeight(ROW_HEIGHT)
    row:ClearAllPoints(); row:SetPoint("TOPLEFT", 0, -y)
    row:Show()
    return ROW_HEIGHT
end

local function buildPage(f, host)
    local scroll, content = NS.Window.ScrollArea(host, WIDTH)
    scroll:SetPoint("TOPLEFT", 0, 0)
    scroll:SetPoint("BOTTOMLEFT", 0, 30)
    f.scroll = scroll
    content:SetHeight(ROW_HEIGHT)
    f.content = content
    f.empty = T.Text(content, "", "GameFontHighlightSmall", "muted")
    f.empty:SetPoint("TOPLEFT", 4, -4)
    f.empty:SetWidth(WIDTH - 10)
    f.hint = T.Text(host, "", "GameFontHighlightSmall", "muted")
    f.hint:SetPoint("BOTTOMLEFT", 4, 8)
    f.hint:SetWidth(WIDTH - 10)
end

local function windowTitle() return tr("Quest-Gegenstände", "Quest items") end

local listener = A.Listener({
    QUEST_LOG_UPDATE = function() Q.Refresh() end,
    PLAYER_REGEN_ENABLED = function() Q.Refresh() end,
    PLAYER_REGEN_DISABLED = function() Q.Refresh() end,
})
Q.listener = listener

-- Runs while the feature is on, window open or not: remembers which quest an item belongs to, reads the bank
-- while it is open and keeps the marks and tooltip lines current.
local scheduled = false
local function pass()
    NS.QuestItemScan.Update()
    if Q.frame and Q.frame:IsShown() then Q.Render() end
end

-- Bursts of events become one pass (immediately where the game has no timer).
local function schedule()
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return pass() end
    if scheduled then return end
    scheduled = true
    timer.After(0.3, function() scheduled = false; pass() end)
end
Q.Schedule = schedule

local function watching() return db().questItemsMark ~= false or db().questItemsTooltip ~= false end

local learner = A.Listener({
    BAG_UPDATE_DELAYED = schedule,
    QUEST_LOG_UPDATE = function()
        if watching() and not (Q.frame and Q.frame:IsShown()) then schedule() end
    end,
    BANKFRAME_OPENED = function() NS.QuestItemScan.SetBankOpen(true); schedule() end,
    BANKFRAME_CLOSED = function() NS.QuestItemScan.SetBankOpen(false); schedule() end,
    PLAYERBANKSLOTS_CHANGED = schedule,
    BANK_TABS_CHANGED = schedule,
    QUEST_ACCEPTED = function(first, second)
        -- Some clients send the log index first, then the quest ID; others only the quest ID.
        NS.QuestItemScan.Accepted(type(second) == "number" and second or first)
    end,
})
Q.learner = learner

local function create()
    local f
    local view = NS.Window.New({
        name = "ZenialUtilityQuestItems", label = "Utility", tr = NS.SettingsControls.Pick, height = HEIGHT,
        version = function()
            local value = A.Call(_G.C_AddOns and _G.C_AddOns.GetAddOnMetadata, "ZenialUtility", "Version")
            return type(value) == "string" and value or nil
        end,
        position = {load = loadPosition, save = savePosition},
        onHide = function() listener:Set(false) end,
        pages = {{key = "items", title = windowTitle, fixed = true, build = function(page) buildPage(f, page.frame) end}},
    })
    f = view.frame
    f.title = view.title
    f.rows = Q.rows
    view:SelectPage("items")
    Q.frame = f
end

local function dateText(stamp)
    local text = tonumber(stamp) and stamp > 0 and A.Call(_G.date, tr("%d.%m. %H:%M", "%m/%d %H:%M"), stamp)
    return type(text) == "string" and text or "?"
end

-- Draws the last scan result.
function Q.Render()
    local f = Q.frame
    if not f or not f:IsShown() then return end
    local result = NS.QuestItemScan.last or {}
    result.safe, result.loose = result.safe or {}, result.loose or {}
    local destroyAllowed = canDestroy()
    local used, y = 0, 0
    local function nextRow()
        used = used + 1
        return f.rows[used] or createRow(f, used)
    end
    local bank = result.bank or {}
    if result.problem then
        f.empty:SetText(result.problem == "collapsed" and tr("Questlog vollständig aufklappen, dann neu prüfen.", "Expand the whole quest log, then check again.") or "")
    elseif #result.safe == 0 and #result.loose == 0 and #bank == 0 then
        f.empty:SetText(tr("Keine Quest-Gegenstände, die du nicht mehr brauchst.", "No quest items you no longer need."))
    else
        f.empty:SetText("")
        local groups = {
            {result.safe, tr("Sicher", "Safe"), destroyAllowed},
            {result.loose, tr("Keine Quest im Log braucht das", "No quest in your log needs this"), destroyAllowed},
            -- The bank can only be reached while it is open.
            {bank, string.format(tr("Bank (Stand %s)", "Bank (as of %s)"), dateText(result.bankTime)), destroyAllowed and result.bankOpen == true},
        }
        for _, group in ipairs(groups) do
            if #group[1] > 0 then
                y = y + showHeading(nextRow(), group[2], y)
                for _, entry in ipairs(group[1]) do y = y + showItem(nextRow(), entry, y, group[3]) end
            end
        end
    end
    f.empty:SetShown(f.empty:GetText() ~= "")
    for index = used + 1, #f.rows do f.rows[index].entry = nil; f.rows[index]:Hide() end
    local hint = ""
    if db().destroyGray ~= true then hint = tr("Zerstören ist in den Einstellungen nicht erlaubt.", "Destroying is not allowed in the settings.") end
    f.hint:SetText(hint)
    f.content:SetHeight(math.max(ROW_HEIGHT, y))
    f.scroll:UpdateScrollChildRect()
    if f.scroll.RefreshScrollbar then f.scroll:RefreshScrollbar() end
end

function Q.Refresh()
    local f = Q.frame
    if not f or not f:IsShown() then return end
    NS.QuestItemScan.Update()
    Q.Render()
end

function Q.Show()
    if not enabled() then return false end
    if not Q.frame then create() end
    Q.frame:Show()
    listener:Set(true)
    Q.Refresh()
    return true
end

function Q.Toggle()
    if Q.frame and Q.frame:IsShown() then Q.frame:Hide(); return true end
    return Q.Show()
end

-- /zutil quest
function Q.Slash()
    if not enabled() then
        A.Print(tr("Quest-Gegenstände finden ist ausgeschaltet. Einschalten unter Beute & Händler.", "Finding quest items is off. Turn it on under Loot & vendors."))
        return false
    end
    return Q.Toggle()
end

function Q.SettingsChanged()
    local on = enabled()
    learner:Set(on)
    NS.QuestItemMarks.Apply()
    if on then
        NS.QuestItemTooltip.Apply()
        local frame, panel = _G.BankFrame, _G.BankPanel
        if (frame and frame.IsShown and frame:IsShown()) or (panel and panel.IsShown and panel:IsShown()) then NS.QuestItemScan.SetBankOpen(true) end
        if db().questItemsAddons ~= false then
            NS.QuestItemSources.StartIndex(function() schedule() end)
        end
        if watching() then schedule() end
    else
        NS.QuestItemScan.ForgetCounts()
        NS.QuestItemScan.SetBankOpen(false)
        NS.QuestItemScan.last = nil
    end
    local f = Q.frame
    if not f or not f:IsShown() then return end
    if not on then f:Hide() else Q.Refresh() end
end
