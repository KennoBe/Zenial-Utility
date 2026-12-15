local _, NS = ...
local W = {rows = {}, slots = {}}
NS.MasterLootWindow = W
local T, K, L, A, R, tr = NS.Theme, NS.Kit, NS.Logic, NS.Adapter, NS.MasterLoot, NS.Text

-- The master looter's window: loot of the open corpse, item, time and note, the sorted rolls and the two ways out
-- (award, disenchant). It only shows and calls NS.MasterLoot.

local WIDTH, HEIGHT, PAD, ROW_HEIGHT, LOOT_SLOTS = 460, 500, 14, 20, 12
local INNER = WIDTH - 2 * PAD
local LIST = INNER - 20
-- Columns of the table: player, roll, kind, wins.
local COLUMNS = {{"name", 6, 190}, {"roll", 200, 70}, {"kind", 280, 60}, {"wins", 345, 60}}

local function place(f)
    local saved = R.Store().window
    f:ClearAllPoints()
    if type(saved) == "table" and type(saved.x) == "number" and type(saved.y) == "number" then
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", saved.x, saved.y)
    else
        f:SetPoint("CENTER", UIParent, "CENTER", 260, 60)
    end
end

local function itemInfo(link)
    local icon = _G.C_Item and select(5, A.Call(_G.C_Item.GetItemInfoInstant, link))
    return {itemID = L.LinkItemID(link), icon = icon, quality = L.LinkQuality(link, _G.ITEM_QUALITY_COLORS)}
end

local function classNames()
    local colors = {}
    for _, member in ipairs(R.Members()) do colors[member.name] = T.ClassColorHex(member.class) end
    return colors
end

local function colored(name, colors) return colors[name] and ("|cff" .. colors[name] .. name .. "|r") or name end

local function memberOptions()
    local options, colors = {}, classNames()
    for _, member in ipairs(R.Members()) do options[#options + 1] = {member.name, colored(member.name, colors)} end
    return options
end

local function createRow(f, index)
    local row = CreateFrame("Button", nil, f.content)
    row:SetSize(LIST, ROW_HEIGHT)
    row:SetPoint("TOPLEFT", 0, -(index - 1) * ROW_HEIGHT)
    row.mark = row:CreateTexture(nil, "BACKGROUND"); row.mark:SetAllPoints()
    T.Tint(row.mark, "SetColorTexture", "hover", .25)
    row.hover = row:CreateTexture(nil, "HIGHLIGHT"); row.hover:SetAllPoints()
    T.Tint(row.hover, "SetColorTexture", "hover", .12)
    for _, column in ipairs(COLUMNS) do
        local text = T.Text(row, "", "GameFontHighlightSmall", "text")
        text:SetPoint("LEFT", column[2], 0); text:SetWidth(column[3]); text:SetWordWrap(false)
        row[column[1]] = text
    end
    row:SetScript("OnClick", function(self) R.SetRecipient(self.player) end)
    f.rows[index] = row
    return row
end

local function create()
    local f = CreateFrame("Frame", "ZenialUtilityMasterLoot", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    f:SetSize(WIDTH, HEIGHT)
    f:SetFrameStrata("HIGH")
    f:SetClampedToScreen(true)
    f:EnableMouse(true); f:SetMovable(true); f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        R.Store().window = {x = self:GetLeft(), y = self:GetTop()}
        place(self)
    end)
    f:SetScript("OnHide", function() R.Disarm() end)
    T.Shell(f)
    f.rows, f.slots = W.rows, W.slots
    K.DialogHeader(f, K.Text(f, tr("Plündermeister", "Master looter"), "title"), function() f:Hide() end)

    -- Loot of the open corpse; without one the hint how else an item gets here.
    for index = 1, LOOT_SLOTS do
        local slot = K.ItemSlot(f, 30)
        slot:SetPoint("TOPLEFT", PAD + (index - 1) * 36, -54)
        slot:SetOnClick(function(self) if self.link and R.Select(self.link) then W.Refresh() end end)
        f.slots[index] = slot
    end
    f.hint = T.Text(f, tr("Alt-Klick auf einen Gegenstand in Beute, Taschen oder Chat wählt ihn aus.",
        "Alt-click an item in loot, bags or chat to choose it."), "GameFontHighlightSmall", "muted")
    f.hint:SetPoint("TOPLEFT", PAD, -62); f.hint:SetWidth(INNER)

    f.item = K.ItemSlot(f, 40)
    f.item:SetPoint("TOPLEFT", PAD, -94)
    f.itemName = T.Text(f, "", "GameFontHighlight", "text")
    f.itemName:SetPoint("TOPLEFT", PAD + 50, -98); f.itemName:SetWidth(INNER - 150); f.itemName:SetWordWrap(false)
    f.source = T.Text(f, "", "GameFontHighlightSmall", "muted")
    f.source:SetPoint("TOPLEFT", PAD + 50, -117); f.source:SetWidth(INNER - 150); f.source:SetWordWrap(false)
    f.time = K.Text(f, "", "title", "gold")
    f.time:SetPoint("TOPRIGHT", -PAD, -104); f.time:SetWidth(90); f.time:SetJustifyH("RIGHT")

    local noteLabel = T.Text(f, tr("Infotext", "Note"), "GameFontHighlightSmall", "dim")
    noteLabel:SetPoint("TOPLEFT", PAD, -144)
    f.note = NS.Form.Edit(f, {width = INNER - 100, maxLetters = 90, live = true, get = R.Note, set = R.SetNote})
    f.note:SetPoint("TOPLEFT", PAD, -160)
    local timeLabel = T.Text(f, tr("Sekunden", "Seconds"), "GameFontHighlightSmall", "dim")
    timeLabel:SetPoint("TOPLEFT", WIDTH - PAD - 88, -144)
    f.seconds = NS.Form.Edit(f, {width = 88, maxLetters = 3, numeric = true, get = R.Seconds, set = R.SetSeconds})
    f.seconds:SetPoint("TOPRIGHT", -PAD, -160)

    f.start = T.Button(f, tr("Würfeln lassen", "Start rolling"), 150, 26, function()
        f.note:ClearFocus(); f.seconds:ClearFocus()
        R.Start()
    end, "primary")
    f.start:SetPoint("TOPLEFT", PAD, -196)
    f.stop = T.Button(f, tr("Beenden", "Stop"), 110, 26, function() R.Stop() end, "secondary")
    f.stop:SetPoint("LEFT", f.start, "RIGHT", 8, 0)
    f.clear = T.Button(f, tr("Leeren", "Clear"), 110, 26, function() R.Clear() end, "secondary")
    f.clear:SetPoint("TOPRIGHT", -PAD, -196)

    local heads = {name = tr("Spieler", "Player"), roll = tr("Wurf", "Roll"), kind = tr("Art", "Type"), wins = "+1"}
    for _, column in ipairs(COLUMNS) do
        local head = T.Text(f, heads[column[1]], "GameFontHighlightSmall", "dim")
        head:SetPoint("TOPLEFT", PAD + column[2], -234)
    end
    local scroll, content = NS.Window.ScrollArea(f, LIST)
    scroll:SetPoint("TOPLEFT", PAD, -250)
    scroll:SetPoint("BOTTOMLEFT", PAD, 106)
    content:SetHeight(ROW_HEIGHT)
    f.scroll, f.content = scroll, content
    f.empty = T.Text(content, tr("Noch keine Würfe.", "No rolls yet."), "GameFontHighlightSmall", "muted")
    f.empty:SetPoint("TOPLEFT", 6, -4)

    f.status = T.Text(f, "", "GameFontHighlightSmall", "goldText")
    f.status:SetPoint("BOTTOMLEFT", PAD, 82); f.status:SetWidth(INNER); f.status:SetWordWrap(false)

    f.recipient = NS.Form.Dropdown(f, {width = 250, placement = "up", options = memberOptions,
        placeholder = tr("Empfänger wählen", "Choose a recipient"), get = function() return R.recipient end, set = R.SetRecipient})
    f.recipient:SetPoint("BOTTOMLEFT", PAD, 46)
    f.award = T.Button(f, "", 150, 26, function() R.Give("award") end, "primary")
    f.award:SetPoint("BOTTOMRIGHT", -PAD, 46)
    f.disenchanter = NS.Form.Dropdown(f, {width = 250, placement = "up", options = memberOptions,
        placeholder = tr("Entzauberer wählen", "Choose a disenchanter"), get = R.Disenchanter, set = R.SetDisenchanter})
    f.disenchanter:SetPoint("BOTTOMLEFT", PAD, 14)
    f.disenchant = T.Button(f, "", 150, 26, function() R.Give("disenchant") end, "secondary")
    f.disenchant:SetPoint("BOTTOMRIGHT", -PAD, 14)

    place(f)
    f:Hide()
    W.frame = f
end

local function refreshLoot(f)
    for index, slot in ipairs(f.slots) do
        local item = R.loot[index]
        slot.link = item and item.link or nil
        if item then
            slot:SetItem({itemID = L.LinkItemID(item.link), icon = item.icon, count = item.count, quality = item.quality})
            slot:SetAlpha(item.link == R.link and 1 or .6)
        end
        slot:SetShown(item ~= nil)
    end
    f.hint:SetShown(#R.loot == 0)
end

local function refreshItem(f)
    if R.link then
        local name, prefix = L.LinkParts(R.link)
        f.item:SetItem(itemInfo(R.link))
        f.itemName:SetText((prefix or "") .. (name or "?") .. (prefix and "|r" or ""))
        f.source:SetText(R.InLoot() and tr("Liegt in der Beute", "In the open loot")
            or tr("Nicht in der Beute, wird per Handel übergeben", "Not in the open loot, handed over by trade"))
    else
        f.item:SetEmpty()
        f.itemName:SetText(tr("Kein Gegenstand gewählt", "No item chosen"))
        f.source:SetText("")
    end
end

local function refreshRows(f)
    local best, colors = {}, classNames()
    for _, row in ipairs(NS.MasterLootModel.Best(R.rolls)) do best[row] = true end
    for index, data in ipairs(R.rolls) do
        local row = f.rows[index] or createRow(f, index)
        row.player = data.name
        row.name:SetText(data.kind and colored(data.name, colors) or data.name)
        row.roll:SetText(data.roll .. (data.kind and "" or L.RollRange(data)))
        row.kind:SetText(data.kind and R.KindName(data.kind) or tr("ungültig", "invalid"))
        local wins = R.Wins(data.name)
        row.wins:SetText(wins > 0 and "+" .. wins or "")
        local color = best[data] and "gold" or data.kind and "text" or "muted"
        for _, column in ipairs(COLUMNS) do T.Tint(row[column[1]], "SetTextColor", color) end
        row.mark:SetShown(data.name == R.recipient)
        row:Show()
    end
    for index = #R.rolls + 1, #f.rows do f.rows[index].player = nil; f.rows[index]:Hide() end
    f.empty:SetShown(#R.rolls == 0)
    f.content:SetHeight(math.max(1, #R.rolls) * ROW_HEIGHT)
    f.scroll:UpdateScrollChildRect()
    f.scroll:RefreshScrollbar()
end

local function setEnabled(button, on) if on then button:Enable() else button:Disable() end end

function W.Refresh()
    local f = W.frame
    if not f or not f:IsShown() then return end
    local rolling, armed = R.Rolling(), R.armed
    refreshLoot(f); refreshItem(f); refreshRows(f)
    f.time:SetText(rolling and string.format(tr("%d Sek.", "%d sec"), R.Left()) or "")
    f.status:SetText(R.status or "")
    f.note:Refresh(); f.seconds:Refresh(); f.recipient:Refresh(); f.disenchanter:Refresh()
    local sure = tr("Wirklich vergeben?", "Really give it?")
    f.award:SetText(armed and armed:find("^award:") and sure or tr("Vergeben", "Award"))
    f.disenchant:SetText(armed and armed:find("^disenchant:") and sure or tr("Entzaubern", "Disenchant"))
    setEnabled(f.start, R.link ~= nil and not rolling)
    setEnabled(f.stop, rolling)
    setEnabled(f.clear, R.link ~= nil and not rolling)
    local ready = R.link ~= nil and not rolling and R.pending == nil
    setEnabled(f.award, ready and R.recipient ~= nil)
    setEnabled(f.disenchant, ready and R.Disenchanter() ~= nil)
end

function W.Show()
    if not W.frame then create() end
    W.frame:Show()
    W.Refresh()
end
function W.Hide() if W.frame then W.frame:Hide() end end
