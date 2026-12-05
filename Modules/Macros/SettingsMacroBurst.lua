local _, NS = ...
local U = NS.SettingsUI
local T, tr, A, M = NS.Theme, NS.Text, NS.Adapter, NS.Macros
local Form = NS.Form

local ROW_HEIGHT, MAX_ROWS = 38, 14
local FALLBACK_ICON = "Interface\\Icons\\INV_Misc_Note_01"

local function db() return NS.App.db end

-- Groups in display order: kind of the building block, title.
local GROUPS = {
    {"pet", {"Begleiter", "Pet"}},
    {"trinket", {"Schmuckstücke", "Trinkets"}},
    {"racial", {"Volksfähigkeit", "Racial ability"}},
    {"cooldown", {"Klassenfähigkeiten", "Class abilities"}},
    {"finisher", {"Abschluss", "Finisher"}},
}

local function optionLabel(option)
    if option.kind == "pet" then return tr("Begleiter greift an", "Pet attacks") end
    if option.kind == "trinket" then
        return option.slot == 13 and tr("Schmuckstück oben (Platz 13)", "Upper trinket (slot 13)")
            or tr("Schmuckstück unten (Platz 14)", "Lower trinket (slot 14)")
    end
    return option.label
end

local function cooldownText(seconds)
    seconds = tonumber(seconds)
    if not seconds or seconds <= 0 then return nil end
    if seconds >= 60 and seconds % 60 == 0 then return string.format(tr("%d Min.", "%d min"), seconds / 60) end
    return string.format(tr("%d Sek.", "%d sec"), seconds)
end

-- The muted second line of a row: learned state, cooldown, talent, specialization.
local function optionExtra(option, class)
    local parts = {}
    if not option.known then parts[#parts + 1] = tr("nicht gelernt", "not learned") end
    local cooldown = cooldownText(option.cd)
    if cooldown then parts[#parts + 1] = cooldown end
    if option.talent then parts[#parts + 1] = tr("Talent", "Talent") end
    if type(option.spec) == "table" and #option.spec > 0 then
        local names = {}
        for _, key in ipairs(option.spec) do names[#names + 1] = M.SpecName(class, key) end
        parts[#parts + 1] = table.concat(names, "/")
    end
    return table.concat(parts, "  ·  ")
end

local function optionIcon(option)
    return option.spell and A.SpellIcon(option.spell) or FALLBACK_ICON
end

-- The third tab of the macro page: pick building blocks, see the macro, create it.
function U.MacroBurstPage(v, page, state)
    state.burstScope, state.burstArmed, state.burstOffset = "character", false, 0

    local list = CreateFrame("Frame", nil, page, BackdropTemplateMixin and "BackdropTemplate" or nil)
    list:SetPoint("TOPLEFT", 0, 0)
    list:SetPoint("BOTTOMLEFT", 0, 0)
    list:SetWidth(340)
    T.Panel(list, "inset")

    local function changed()
        state.burstArmed = false
        v:RenderBurst()
    end
    local function activate(row)
        local option = row.option
        if not option or not option.known then return end
        if option.kind == "finisher" then
            -- Choosing the chosen one again takes it out; "and nil or" would not work here.
            if NS.MacroBurst.Selection().finisher == option.key then NS.MacroBurst.SetFinisher(nil)
            else NS.MacroBurst.SetFinisher(option.key) end
        else
            NS.MacroBurst.Toggle(option.key, not NS.MacroBurst.Selection().keys[option.key])
        end
        changed()
    end

    v.burstRows = {}
    for index = 1, MAX_ROWS do
        local row = CreateFrame("Button", nil, list, BackdropTemplateMixin and "BackdropTemplate" or nil)
        row:SetHeight(ROW_HEIGHT - 2)
        row:SetPoint("TOPLEFT", 5, -5 - (index - 1) * ROW_HEIGHT)
        row:SetPoint("TOPRIGHT", -20, -5 - (index - 1) * ROW_HEIGHT)
        T.StyleRow(row)
        row.heading = T.Text(row, "", "GameFontNormal", "gold")
        row.heading:SetPoint("LEFT", 8, 0)
        row.check = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
        row.check:SetSize(22, 22)
        row.check:SetPoint("LEFT", 8, 0)
        T.StyleCheckbox(row.check)
        row.check:SetScript("OnClick", function() activate(row) end)
        row.icon = row:CreateTexture(nil, "ARTWORK")
        row.icon:SetSize(24, 24)
        row.icon:SetPoint("LEFT", 36, 0)
        row.title = T.Text(row, "", "GameFontHighlightSmall", "text")
        row.title:SetPoint("TOPLEFT", 68, -5)
        row.title:SetPoint("RIGHT", row, "RIGHT", -6, 0)
        row.title:SetWordWrap(false)
        row.sub = T.Text(row, "", "GameFontHighlightSmall", "muted")
        row.sub:SetPoint("TOPLEFT", 68, -20)
        row.sub:SetPoint("RIGHT", row, "RIGHT", -6, 0)
        row.sub:SetWordWrap(false)
        row:SetScript("OnClick", function(self) activate(self) end)
        row:SetScript("OnEnter", function(self)
            local tip = _G.GameTooltip
            local option = self.option
            if not (tip and option and option.spell and tip.SetOwner and tip.SetSpellByID) then return end
            tip:SetOwner(self, "ANCHOR_RIGHT")
            if pcall(tip.SetSpellByID, tip, option.spell) then tip:Show() end
        end)
        row:SetScript("OnLeave", function() if _G.GameTooltip and _G.GameTooltip.Hide then _G.GameTooltip:Hide() end end)
        v.burstRows[index] = row
    end
    local bar = T.CreateScrollBar(list, function(value)
        local next = math.floor(value + .5)
        if next ~= state.burstOffset then state.burstOffset = next; v:RenderBurst() end
    end)
    bar:SetPoint("TOPRIGHT", -4, -6)
    v.burstBar = bar
    list:EnableMouseWheel(true)
    list:SetScript("OnMouseWheel", function(_, delta)
        state.burstOffset = math.max(0, state.burstOffset - delta)
        v:RenderBurst()
    end)
    v.burstList = list

    -- Preview
    local panel = CreateFrame("Frame", nil, page, BackdropTemplateMixin and "BackdropTemplate" or nil)
    panel:SetPoint("TOPLEFT", list, "TOPRIGHT", 10, 0)
    panel:SetPoint("BOTTOMRIGHT", 0, 0)
    T.Panel(panel, "surface")
    local title = T.Text(panel, tr("Burst-Makro", "Burst macro"), "GameFontNormal", "gold")
    title:SetPoint("TOPLEFT", 14, -14)
    local code = CreateFrame("Frame", nil, panel, BackdropTemplateMixin and "BackdropTemplate" or nil)
    code:SetPoint("TOPLEFT", 12, -42)
    code:SetPoint("RIGHT", panel, "RIGHT", -12, 0)
    code:SetHeight(150)
    T.Panel(code, "inset")
    local body = T.Text(code, "", "GameFontHighlightSmall", "goldText")
    T.Tint(body, "SetTextColor", "goldText")
    body:SetPoint("TOPLEFT", 10, -9)
    body:SetPoint("BOTTOMRIGHT", -10, 9)
    local counter = T.Text(panel, "", "GameFontHighlightSmall", "muted")
    counter:SetPoint("TOPLEFT", code, "BOTTOMLEFT", 2, -6)
    local tooLong = T.Text(panel, "", "GameFontHighlightSmall", "warning")
    tooLong:SetPoint("TOPLEFT", counter, "BOTTOMLEFT", 0, -4)
    tooLong:SetPoint("RIGHT", panel, "RIGHT", -14, 0)
    local shared = T.Text(panel, "", "GameFontHighlightSmall", "text")
    shared:SetPoint("TOPLEFT", tooLong, "BOTTOMLEFT", 0, -4)
    shared:SetPoint("RIGHT", panel, "RIGHT", -14, 0)
    local empty = T.Text(panel, "", "GameFontHighlightSmall", "muted")
    empty:SetPoint("TOPLEFT", shared, "BOTTOMLEFT", 0, -4)
    empty:SetPoint("RIGHT", panel, "RIGHT", -14, 0)

    local footer = CreateFrame("Frame", nil, panel)
    footer:SetPoint("BOTTOMLEFT", 14, 10)
    footer:SetPoint("BOTTOMRIGHT", -14, 10)
    footer:SetHeight(62)
    local hint = T.Text(panel, tr("Ein Tastendruck löst höchstens eine Fähigkeit mit globaler Abklingzeit aus. Die Bausteine oben haben keine; nur der Abschluss hat eine.",
        "One key press triggers at most one ability with a global cooldown. The parts above have none; only the finisher has one."), "GameFontHighlightSmall", "muted")
    hint:SetPoint("BOTTOMLEFT", footer, "TOPLEFT", 0, 8)
    hint:SetPoint("RIGHT", panel, "RIGHT", -14, 0)
    local scope = Form.Dropdown(footer, {width = 200,
        options = {{"account", tr("Für alle Charaktere", "For all characters")}, {"character", tr("Nur dieser Charakter", "This character only")}},
        get = function() return state.burstScope end,
        set = function(value) state.burstScope = value; changed() end})
    scope:SetPoint("TOPLEFT", footer, "TOPLEFT", 0, 0)
    v.controls.macroBurstScope = scope
    v:AddUpdate(function() scope:Refresh() end)
    v.burstImport = T.Button(footer, tr("Makro erstellen", "Create macro"), 170, 28, function() v:ImportBurst() end, "primary")
    v.burstImport:SetPoint("TOPLEFT", 0, -32)
    Form.Tooltip(v.burstImport, tr("Makro erstellen", "Create macro"), tr("Legt das Makro im Makrofenster des Spiels an. Gibt es den Namen schon, fragt der Button einmal nach, bevor er ersetzt.", "Creates the macro in the game's macro window. If the name exists, the button asks once before replacing it."))

    function v:ImportBurst()
        local entry, info = NS.MacroBurst.Build()
        if info.empty or info.tooLong then return end
        local ok, reason, value = M.Import(entry, nil, state.burstScope == "character", state.burstArmed)
        state.burstArmed = (not ok and reason == "exists") or false
        self:SetMessage(M.Reason(reason, value))
        self:RenderBurst()
    end

    -- Flat list of group headings and building blocks.
    local function items()
        local options, out = NS.MacroBurst.Options(), {}
        for _, group in ipairs(GROUPS) do
            local first = true
            for _, option in ipairs(options) do
                if option.kind == group[1] then
                    if first then out[#out + 1] = {heading = tr(group[2][1], group[2][2])}; first = false end
                    out[#out + 1] = {option = option}
                end
            end
        end
        return out, options
    end

    function v:RenderBurst()
        local B = NS.MacroBurst
        local rows, options = items()
        local class, selection = A.PlayerClass(), B.Selection()
        local visible = math.max(1, math.min(MAX_ROWS, math.floor(((list:GetHeight() or 400) - 10) / ROW_HEIGHT)))
        local maximum = math.max(0, #rows - visible)
        state.burstOffset = math.max(0, math.min(maximum, state.burstOffset))
        for index, row in ipairs(self.burstRows) do
            local item = index <= visible and rows[index + state.burstOffset] or nil
            row.option = item and item.option or nil
            if not item then
                row:Hide()
            elseif item.heading then
                T.UpdateRow(row, {section = true})
                row.heading:SetText(item.heading)
                row.heading:Show()
                row.check:Hide(); row.icon:Hide(); row.title:SetText(""); row.sub:SetText("")
                row:Show()
            else
                local option = item.option
                local on = option.kind == "finisher" and selection.finisher == option.key or selection.keys[option.key] == true
                T.UpdateRow(row, {selected = false})
                row.heading:Hide()
                row.check:Show(); row.icon:Show()
                row.check:SetChecked(on and option.known)
                row.check:SetEnabled(option.known)
                row.icon:SetTexture(optionIcon(option))
                if row.icon.SetDesaturated then row.icon:SetDesaturated(not option.known) end
                row.title:SetText(optionLabel(option))
                T.Tint(row.title, "SetTextColor", option.known and "text" or "disabledText")
                row.sub:SetText(optionExtra(option, class))
                row:Show()
            end
        end
        T.UpdateScrollBar(self.burstBar, maximum, state.burstOffset, list:GetHeight() or 400, (list:GetHeight() or 400) + maximum * ROW_HEIGHT)

        local entry, info = B.Build()
        body:SetText(M.Preview(entry))
        counter:SetText(string.format(tr("%d / %d Zeichen", "%d / %d characters"), info.length, info.max))
        tooLong:SetText(info.tooLong and tr("Zu lang: nimm einen Baustein heraus.", "Too long: remove one part.") or "")
        T.Tint(counter, "SetTextColor", info.tooLong and "warning" or "muted")
        local names = {}
        for _, option in ipairs(options) do names[option.key] = option end
        local lines = {}
        for _, pair in ipairs(info.shared) do
            lines[#lines + 1] = string.format(tr("%s und %s teilen sich eine Abklingzeit, es wirkt nur eine.", "%s and %s share a cooldown, only one takes effect."),
                optionLabel(names[pair.a]), optionLabel(names[pair.b]))
        end
        shared:SetText(table.concat(lines, "\n"))
        empty:SetText(info.empty and tr("Wähle mindestens einen Baustein.", "Choose at least one part.") or "")
        self.burstImport:SetEnabled(not A.Combat() and not info.empty and not info.tooLong)
        self.burstImport:SetText(state.burstArmed and tr("Vorhandenes ersetzen", "Replace existing") or tr("Makro erstellen", "Create macro"))
    end

    list:SetScript("OnSizeChanged", function() if v.index == "macros" and state.tab == "burst" then v:RenderBurst() end end)
end
