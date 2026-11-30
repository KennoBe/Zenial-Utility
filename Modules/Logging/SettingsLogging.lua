local _, NS = ...
-- Page "Logging": overview per addon (CPU, memory, growth, errors), error list and the recording controls.
-- The page refreshes once per second through a ticker that only runs while the page is shown.
local U = NS.SettingsUI
local T, K, tr, A, L = NS.Theme, NS.Kit, NS.Text, NS.Adapter, NS.Logic

local ROWS, ERROR_ROWS, BOXES = 12, 8, 16
local ROW_H, BOX_COLUMNS = 22, 4
local DURATIONS = {30, 60, 120, 300}
local TONE = {ok = "text", warn = "warning", bad = "dangerText"}
local SPARK = {ok = "dim", warn = "warning", bad = "danger"}
local PATH = "WTF\\Account\\<Account>\\SavedVariables\\ZenialUtility.lua"

local function number(value, decimals)
    local text = string.format("%." .. decimals .. "f", value)
    if NS.IsGerman() then text = text:gsub("%.", ",") end
    return text
end

local function memoryText(kb)
    if type(kb) ~= "number" or kb <= 0 then return "–" end
    if kb >= 1024 then return number(kb / 1024, 1) .. " MB" end
    return string.format("%d KB", math.floor(kb))
end

local function growthText(kb)
    if type(kb) ~= "number" then return "–" end
    return string.format("%+d KB", math.floor(kb))
end

local function cell(frame, width, justify)
    local fs = T.Text(frame, "", "GameFontHighlightSmall", "text")
    fs:SetWidth(width); fs:SetHeight(ROW_H); fs:SetJustifyH(justify or "RIGHT"); fs:SetJustifyV("MIDDLE")
    if fs.SetWordWrap then fs:SetWordWrap(false) end
    return fs
end

local function paint(fs, level, text)
    fs:SetText(text)
    T.Tint(fs, "SetTextColor", TONE[level] or "text")
end

-- One overview row: name, ZENIAL mark, sparkline, CPU, memory, growth, errors from the right edge inward.
local function buildRow(parent)
    local row = CreateFrame("Frame", nil, parent)
    row:SetHeight(ROW_H)
    row.errors = cell(row, 40);  row.errors:SetPoint("TOPRIGHT", 0, 0)
    row.growth = cell(row, 74);  row.growth:SetPoint("TOPRIGHT", -44, 0)
    row.memory = cell(row, 74);  row.memory:SetPoint("TOPRIGHT", -122, 0)
    row.cpu = cell(row, 50);     row.cpu:SetPoint("TOPRIGHT", -200, 0)
    row.spark = K.Sparkline(row, {bars = 30, width = 60, height = 14})
    row.spark:SetPoint("TOPRIGHT", -256, -4)
    row.badge = K.Badge(row, "ZENIAL", "gold")
    row.badge:SetPoint("TOPRIGHT", -324, -2)
    row.name = cell(row, 200, "LEFT"); row.name:SetPoint("TOPLEFT", 4, 0)
    return row
end

local function fillRow(row, data)
    local P = NS.LogPerf
    row.severity = data.severity
    row.tone = TONE[data.severity]
    row.addon = data.name
    paint(row.name, data.severity == "ok" and "ok" or data.severity, data.title or data.name)
    row.badge:SetShown(data.zenial == true)
    row.spark:SetTone(SPARK[data.severity] or "dim")
    row.spark:SetValues(data.cpuHistory)
    paint(row.cpu, P.Severity(data.cpu, nil, nil), data.cpu and number(data.cpu, 2) or "–")
    paint(row.memory, "ok", memoryText(data.memoryKB))
    paint(row.growth, P.Severity(nil, data.growthKBPerMin, nil), growthText(data.growthKBPerMin))
    paint(row.errors, P.Severity(nil, nil, data.errors), tostring(data.errors))
end

local function firstLine(text)
    return (tostring(text or ""):match("^[^\n]*"))
end

function U.fixed.logging(v, page)
    local P, E, R = NS.LogPerf, NS.LogErrors, NS.LogRecorder
    local chosen = {combat = true, nameplates = true}
    local seconds = 60
    local selected          -- key of the error whose details are open
    local layoutKey

    local scroll, content = NS.Window.ScrollArea(page)
    scroll:SetPoint("TOPLEFT", 0, 0)
    scroll:SetPoint("BOTTOMRIGHT", -18, 0)
    local function fit()
        local width = (scroll:GetWidth() or 600) - 4
        if width > 100 then content:SetWidth(width) end
        scroll:UpdateScrollChildRect()
        scroll:RefreshScrollbar()
    end
    scroll:HookScript("OnSizeChanged", fit)

    local function frame(height)
        local f = CreateFrame("Frame", nil, content)
        f:SetHeight(height)
        return f
    end

    ------------------------------------------------------------------ top: switch and file path
    local top = frame(48)
    local always = CreateFrame("CheckButton", nil, top, "UICheckButtonTemplate")
    always:SetSize(24, 24)
    v.loggingAlways = always
    always:SetPoint("TOPLEFT", 0, 0)
    T.StyleCheckbox(always)
    local alwaysLabel = T.Text(top, tr("Immer messen", "Always measure"), "GameFontHighlight", "text")
    alwaysLabel:SetPoint("LEFT", always, "RIGHT", 6, 0)
    NS.Form.Tooltip(always, tr("Immer messen", "Always measure"),
        tr("Fehler und Leistung aller Addons werden laufend erfasst.", "Errors and performance of all addons are recorded continuously."))
    always:SetScript("OnClick", function(self)
        NS.App.db.logAlwaysOn = self:GetChecked() and true or false
        v:Changed()
    end)
    local pathText = T.Text(top, PATH, "GameFontHighlightSmall", "muted")
    pathText:SetPoint("TOPLEFT", 0, -28)
    v.loggingPath = pathText

    ------------------------------------------------------------------ overview
    local overview = K.SectionHeader(content, tr("Übersicht", "Overview"))
    local heads = frame(16)
    local function head(text, width, point, x, justify)
        local fs = T.Text(heads, text, "GameFontHighlightSmall", "muted")
        fs:SetWidth(width); fs:SetJustifyH(justify or "RIGHT"); fs:SetPoint(point, x, 0)
    end
    head("Addon", 200, "TOPLEFT", 4, "LEFT")
    head("CPU", 50, "TOPRIGHT", -200)
    head(tr("Speicher", "Memory"), 74, "TOPRIGHT", -122)
    head(tr("+/min", "+/min"), 74, "TOPRIGHT", -44)
    head(tr("Fehler", "Errors"), 40, "TOPRIGHT", 0)
    local rows = {}
    for index = 1, ROWS do rows[index] = buildRow(content) end
    v.loggingRows = rows
    local more = T.Text(content, "", "GameFontHighlightSmall", "muted")

    ------------------------------------------------------------------ errors
    local errorHeader = K.SectionHeader(content, tr("Fehler", "Errors"))
    v.loggingErrorHeader = errorHeader
    local errorButtons = frame(28)
    local copyErrors = T.Button(errorButtons, tr("Kopieren", "Copy"), 110, 26, function() NS.LogExport.Show("errors") end, "secondary")
    copyErrors:SetPoint("TOPLEFT", 0, 0)
    local clear = T.Button(errorButtons, tr("Leeren", "Clear"), 110, 26, function()
        selected = nil
        E.Clear()
        U.Refresh()
    end, "danger")
    clear:SetPoint("TOPLEFT", 116, 0)
    v.loggingCopyErrors, v.loggingClear = copyErrors, clear
    local empty = K.EmptyState(content, {icon = "info", title = tr("Keine Fehler", "No errors"),
        hint = tr("Auch Fehler anderer Addons erscheinen hier.", "Errors of other addons show up here too."), width = 360})
    local errorRows = {}
    for index = 1, ERROR_ROWS do
        local button = T.Button(content, "", 300, 24, function(self)
            selected = selected ~= self.key and self.key or nil
            v.loggingUpdate()
        end, "secondary")
        local fs = button.GetFontString and button:GetFontString()
        if fs and fs.SetJustifyH then fs:SetJustifyH("LEFT") end
        errorRows[index] = button
    end
    v.loggingErrorRows = errorRows
    local detail = T.Text(content, "", "GameFontHighlightSmall", "textSoft")
    detail:SetJustifyV("TOP")
    v.loggingDetail = detail

    ------------------------------------------------------------------ recording
    local record = K.SectionHeader(content, tr("Aufnahme", "Recording"))
    local boxes = {}
    for index = 1, BOXES do
        local box = CreateFrame("CheckButton", nil, content, "UICheckButtonTemplate")
        box:SetSize(24, 24)
        T.StyleCheckbox(box)
        box.label = T.Text(content, "", "GameFontHighlightSmall", "text")
        box.label:SetPoint("LEFT", box, "RIGHT", 4, 0)
        box:SetScript("OnClick", function(self) if self.id then chosen[self.id] = self:GetChecked() and true or nil end end)
        boxes[index] = box
    end
    v.loggingBoxes = boxes
    local groupLabel = T.Text(content, "ZENIAL", "GameFontHighlightSmall", "muted")
    local duration = K.Segmented(content, (function()
        local items = {}
        for _, value in ipairs(DURATIONS) do items[#items + 1] = {key = value, label = value .. " s"} end
        return items
    end)(), function(key) seconds = key end)
    duration:SetSegmentWidth(70)
    duration:Select(seconds)
    v.loggingDuration = duration
    local controls = frame(30)
    local function startRecording(replace)
        local ids = {}
        for _, category in ipairs(R.Categories()) do if chosen[category.id] then ids[#ids + 1] = category.id end end
        local ok, reason = ZenialLog.Start({categories = ids, seconds = seconds, replace = replace})
        if ok then
            v:SetMessage(tr("Aufnahme läuft.", "Recording started."))
        elseif reason == "running" then
            U.Confirm(v, tr("Aufnahme ersetzen?", "Replace the recording?"),
                tr("Die vorhandene Aufnahme geht verloren.", "The existing recording is lost."),
                tr("Ersetzen", "Replace"), function() startRecording(true) end, "danger")
        else
            v:SetMessage(tr("Wähle mindestens eine Kategorie.", "Pick at least one category."))
        end
        v.loggingUpdate()
    end
    v.loggingStart = T.Button(controls, tr("Start", "Start"), 90, 26, function() startRecording(false) end, "primary")
    v.loggingStart:SetPoint("TOPLEFT", 0, 0)
    v.loggingStop = T.Button(controls, tr("Stop", "Stop"), 90, 26, function()
        ZenialLog.Stop("user")
        v.loggingUpdate()
    end, "secondary")
    v.loggingStop:SetPoint("TOPLEFT", 96, 0)
    v.loggingMark = T.Button(controls, tr("Markierung", "Mark"), 110, 26, function()
        if ZenialLog.Mark(tr("Markierung", "Mark")) then v:SetMessage(tr("Markierung gesetzt.", "Mark added.")) end
    end, "secondary")
    v.loggingMark:SetPoint("TOPLEFT", 192, 0)
    v.loggingCopyAll = T.Button(controls, tr("Log kopieren", "Copy log"), 120, 26, function() NS.LogExport.Show("all") end, "secondary")
    v.loggingCopyAll:SetPoint("TOPLEFT", 308, 0)
    local bar = K.ProgressBar(content, {width = 300, height = 6, tone = "gold"})
    v.loggingBar = bar
    local status = T.Text(content, "", "GameFontHighlightSmall", "textSoft")
    v.loggingStatus = status
    local fileHint = T.Text(content, tr("Nach /reload liegt die Aufnahme in der Datei oben.", "After /reload the recording is in the file above."), "GameFontHighlightSmall", "muted")

    ------------------------------------------------------------------ layout (only when the shape changes)
    local function place(item, y, height)
        item:ClearAllPoints()
        item:SetPoint("TOPLEFT", content, "TOPLEFT", 4, y)
        item:SetPoint("TOPRIGHT", content, "TOPRIGHT", -4, y)
        if height and item.SetHeight then item:SetHeight(height) end
    end

    local function layout(rowCount, errorCount, hasDetail, categories)
        local key = table.concat({rowCount, errorCount, hasDetail and 1 or 0, #categories, content:GetWidth() or 0}, ":")
        if key == layoutKey then return end
        layoutKey = key
        local y = 0
        place(top, y); y = y - 52
        place(overview, y); y = y - 22
        place(heads, y); y = y - 18
        for index, row in ipairs(rows) do
            row:ClearAllPoints()
            if index <= rowCount then
                row:SetPoint("TOPLEFT", content, "TOPLEFT", 4, y)
                row:SetPoint("TOPRIGHT", content, "TOPRIGHT", -4, y)
                y = y - ROW_H
            end
        end
        more:ClearAllPoints(); more:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y - 2); y = y - 22
        place(errorHeader, y); y = y - 22
        place(errorButtons, y); y = y - 32
        empty:ClearAllPoints()
        if errorCount == 0 then
            empty:SetPoint("TOP", content, "TOP", 0, y); y = y - 100
        end
        for index, button in ipairs(errorRows) do
            button:ClearAllPoints()
            if index <= errorCount then
                button:SetPoint("TOPLEFT", content, "TOPLEFT", 4, y)
                button:SetPoint("TOPRIGHT", content, "TOPRIGHT", -4, y)
                y = y - 26
            end
        end
        detail:ClearAllPoints()
        if hasDetail then
            detail:SetPoint("TOPLEFT", content, "TOPLEFT", 12, y - 4)
            detail:SetPoint("TOPRIGHT", content, "TOPRIGHT", -12, y - 4)
            detail:SetHeight(150)
            y = y - 160
        end
        y = y - 8
        place(record, y); y = y - 26
        -- Core categories first, then a ZENIAL group on its own line.
        local width = (content:GetWidth() or 600) - 8
        local column, width1 = 0, math.floor(width / BOX_COLUMNS)
        local addonGroup = false
        for index, box in ipairs(boxes) do
            box:ClearAllPoints(); box.label:ClearAllPoints()
            local category = categories[index]
            if category then
                if not category.core and not addonGroup then
                    addonGroup = true
                    if column > 0 then column = 0; y = y - 26 end
                    groupLabel:ClearAllPoints(); groupLabel:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y - 4); y = y - 20
                end
                box:SetPoint("TOPLEFT", content, "TOPLEFT", 4 + column * width1, y)
                box.label:SetPoint("LEFT", box, "RIGHT", 4, 0)
                box.label:SetWidth(width1 - 34)
                column = column + 1
                if column >= BOX_COLUMNS then column = 0; y = y - 26 end
            end
        end
        if column > 0 then y = y - 26 end
        groupLabel:SetShown(addonGroup)
        y = y - 6
        duration:ClearAllPoints(); duration:SetPoint("TOPLEFT", content, "TOPLEFT", 4, y); y = y - 36
        controls:ClearAllPoints(); controls:SetPoint("TOPLEFT", content, "TOPLEFT", 4, y); controls:SetWidth(440); y = y - 34
        bar:ClearAllPoints(); bar:SetPoint("TOPLEFT", content, "TOPLEFT", 4, y - 2); y = y - 14
        status:ClearAllPoints(); status:SetPoint("TOPLEFT", content, "TOPLEFT", 4, y); status:SetPoint("TOPRIGHT", content, "TOPRIGHT", -4, y); y = y - 20
        fileHint:ClearAllPoints(); fileHint:SetPoint("TOPLEFT", content, "TOPLEFT", 4, y); y = y - 24
        content:SetHeight(-y + 8)
        fit()
    end

    ------------------------------------------------------------------ update
    local function update()
        always:SetChecked(not (NS.App.db and NS.App.db.logAlwaysOn == false))

        local list = P.Rows()
        local shown = math.min(#list, ROWS)
        for index, row in ipairs(rows) do
            if index <= shown then fillRow(row, list[index]) end
            row:SetShown(index <= shown)
        end
        overview:SetCount(#list > 0 and #list or "")
        more:SetText(#list > shown and string.format(tr("+ %d weitere Addons", "+ %d more addons"), #list - shown) or "")

        local errs = E.List()
        local errorCount = math.min(#errs, ERROR_ROWS)
        local open
        for index, button in ipairs(errorRows) do
            local entry = errs[index]
            if entry and index <= errorCount then
                button.key = entry.key
                button:SetText(L.TrimUTF8(string.format("%d× %s: %s", entry.count, entry.addon, firstLine(entry.message)), 110))
                if selected == entry.key then open = entry end
            end
            button:SetShown(index <= errorCount)
        end
        errorHeader:SetCount(#errs > errorCount and string.format(tr("%d von %d", "%d of %d"), errorCount, #errs) or (#errs > 0 and #errs or ""))
        empty:SetShown(#errs == 0)
        copyErrors:SetEnabled(#errs > 0)
        clear:SetEnabled(#errs > 0)
        if open then
            local stack = L.TrimUTF8(open.stack or "", 1200)
            local locals = L.TrimUTF8(open.locals or "", 500)
            detail:SetText(stack .. (locals ~= "" and ("\n\n" .. locals) or ""))
        end
        detail:SetShown(open ~= nil)

        local categories = R.Categories()
        for index, box in ipairs(boxes) do
            local category = categories[index]
            box.id = category and category.id
            if category then
                box.label:SetText(category.title)
                box:SetChecked(chosen[category.id] == true)
            end
            box:SetShown(category ~= nil)
            box.label:SetShown(category ~= nil)
        end
        duration:Select(seconds)

        local running, remaining = ZenialLog.Running()
        local rec = NS.LogStore.Recording()
        local entries = rec and (rec.last - rec.first + 1) or 0
        local lost = rec and ((rec.dropped or 0) + (rec.evicted or 0)) or 0
        if running then
            status:SetText(string.format(tr("Läuft · noch %d s · %d Einträge · %d verworfen", "Running · %d s left · %d entries · %d discarded"),
                math.ceil(remaining), entries, lost))
            bar:SetValue(remaining, rec and rec.meta and rec.meta.seconds or seconds)
        elseif rec then
            status:SetText(string.format(tr("Gespeichert · %d Einträge · %d verworfen", "Saved · %d entries · %d discarded"), entries, lost))
            bar:SetValue(0, 1)
        else
            status:SetText(tr("Keine Aufnahme", "No recording"))
            bar:SetValue(0, 1)
        end
        v.loggingStart:SetEnabled(not running)
        v.loggingStop:SetEnabled(running)
        v.loggingMark:SetEnabled(running)
        v.loggingCopyAll:SetEnabled(true)

        layout(shown, errorCount, open ~= nil, categories)
    end
    v.loggingUpdate = update
    v:AddUpdate(update)

    ------------------------------------------------------------------ ticker, only while visible
    local ticker
    local function stop() if ticker then ticker:Cancel(); ticker = nil end end
    local function begin()
        if P.MeasureMemoryNow then P.MeasureMemoryNow() end
        update()
        if not ticker and _G.C_Timer and type(C_Timer.NewTicker) == "function" then
            ticker = C_Timer.NewTicker(1, function()
                if page:IsVisible() then update() else stop() end
            end)
        end
    end
    page:HookScript("OnShow", begin)
    page:HookScript("OnHide", stop)
    v.loggingBegin, v.loggingStop_ = begin, stop
    if page:IsVisible() then begin() end
    fit()
end
