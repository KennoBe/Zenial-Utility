local _, NS = ...
-- Copy text of the log (for Discord and support) and the dialog that shows it. The first line names the
-- format, so a later reader can tell versions apart. No character or realm names go into the text.
local X = {}
NS.LogExport = X
local T, K, tr, A = NS.Theme, NS.Kit, NS.Text, NS.Adapter

X.FORMAT = 1
X.MAX_ENTRIES = 300      -- recording lines in the copy text; the rest stays in the file
X.MAX_ERROR_STACK = 700
X.MAX_BYTES = 65536      -- whole copy text; the rest stays in the file

local function enc(value) return NS.LogStore.Encode(value) end

local function stamp(seconds)
    if type(seconds) ~= "number" or seconds <= 0 then return "?" end
    local ok, text = pcall(date, "%Y-%m-%d %H:%M:%S", seconds)
    return ok and text or "?"
end

-- Build, interface and addon list. The recording header has the same data from the moment it started.
local function profile(lines)
    local rec = NS.LogStore.Recording()
    local head = rec and rec.header
    lines[#lines + 1] = "[Steckbrief]"
    if head and type(head.build) == "table" then
        lines[#lines + 1] = "build=" .. enc(head.build)
        lines[#lines + 1] = "class=" .. enc(head.class) .. " level=" .. enc(head.level) .. " zone=" .. enc(head.zone)
        for _, addon in ipairs(type(head.addons) == "table" and head.addons or {}) do
            lines[#lines + 1] = string.format("addon %s %s %s", enc(addon.name), enc(addon.version), addon.loaded and "loaded" or "off")
        end
        return
    end
    local version, build, day, interface = A.Call(GetBuildInfo)
    lines[#lines + 1] = "build=" .. enc({version = version, build = build, date = day, interface = interface})
    local api = C_AddOns
    if type(api) ~= "table" then return end
    for index = 1, A.Call(api.GetNumAddOns) or 0 do
        local name = A.Call(api.GetAddOnInfo, index)
        if type(name) == "string" then
            lines[#lines + 1] = string.format("addon %s %s %s", enc(name), enc(A.Call(api.GetAddOnMetadata, name, "Version")),
                A.Call(api.IsAddOnLoaded, name) and "loaded" or "off")
        end
    end
end

local function errors(lines)
    local list = NS.LogErrors.List()
    lines[#lines + 1] = string.format("[Fehler] %d", #list)
    for _, entry in ipairs(list) do
        lines[#lines + 1] = string.format("%dx %s: %s", entry.count, entry.addon, entry.message)
        lines[#lines + 1] = "  first=" .. stamp(entry.first) .. " last=" .. stamp(entry.last)
        local stack = entry.stack or ""
        if #stack > X.MAX_ERROR_STACK then stack = NS.Logic.TrimUTF8(stack, X.MAX_ERROR_STACK) .. "…" end
        if stack ~= "" then lines[#lines + 1] = "  " .. stack:gsub("\n", "\n  ") end
        local locals = type(entry.locals) == "string" and entry.locals or ""
        if #locals > NS.LogErrors.MAX_LOCALS then locals = NS.Logic.TrimUTF8(locals, NS.LogErrors.MAX_LOCALS) .. "…" end
        if locals ~= "" then lines[#lines + 1] = "  locals: " .. locals end
    end
end

local function performance(lines)
    lines[#lines + 1] = "[Leistung] cpu in ms/Frame, Speicher in KB, Wachstum in KB/min"
    local count = 0
    for _, row in ipairs(NS.LogPerf.Rows()) do
        count = count + 1
        if count > 20 then break end
        lines[#lines + 1] = string.format("%s cpu=%s mem=%d growth=%s errors=%d %s", row.name,
            row.cpu and string.format("%.2f", row.cpu) or "-", math.floor(row.memoryKB or 0),
            row.growthKBPerMin and string.format("%+d", math.floor(row.growthKBPerMin)) or "-", row.errors, row.severity)
    end
end

local function recording(lines)
    local rec = NS.LogStore.Recording()
    if not rec then lines[#lines + 1] = "[Aufnahme] keine"; return end
    lines[#lines + 1] = string.format("[Aufnahme] %s seconds=%s stop=%s entries=%d dropped=%d evicted=%d",
        enc(rec.meta and rec.meta.categories), enc(rec.meta and rec.meta.seconds), enc(rec.meta and rec.meta.stopReason),
        rec.last - rec.first + 1, rec.dropped or 0, rec.evicted or 0)
    local first = math.max(rec.first, rec.last - X.MAX_ENTRIES + 1)
    if first > rec.first then lines[#lines + 1] = string.format("(%d ältere Einträge nur in der Datei)", first - rec.first) end
    for index = first, rec.last do
        if type(rec.entries[index]) == "string" then lines[#lines + 1] = rec.entries[index] end
    end
end

-- scope "errors": steckbrief and errors only. Anything else: everything.
function X.Text(scope)
    local lines = {"ZENIAL-LOG format=" .. X.FORMAT}
    profile(lines)
    errors(lines)
    if scope ~= "errors" then
        performance(lines)
        recording(lines)
    end
    local text = table.concat(lines, "\n")
    if #text > X.MAX_BYTES then
        local notice = "\n" .. tr("(Rest nur in der Datei)", "(Rest only in the file)")
        text = NS.Logic.TrimUTF8(text, X.MAX_BYTES - #notice) .. notice
    end
    return text
end

----------------------------------------------------------------------
-- Dialog with the text selected, like the layout export (copy with Ctrl+C).
----------------------------------------------------------------------
local function create()
    if X.frame then return X.frame end
    local f = CreateFrame("Frame", "ZenialUtilityLogExport", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    f:SetSize(620, 420)
    f:SetPoint("CENTER", 0, 20)
    f:SetFrameStrata("FULLSCREEN_DIALOG")
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    T.Shell(f)
    K.DialogHeader(f, K.Text(f, tr("Log kopieren", "Copy log"), "title"), function() f:Hide() end)
    local hint = T.Text(f, tr("Mit Strg+C kopieren.", "Copy with Ctrl+C."), "GameFontHighlightSmall", "muted")
    hint:SetPoint("TOPLEFT", 18, -52)
    local scroll, content = NS.Window.ScrollArea(f, 560)
    scroll:SetPoint("TOPLEFT", 18, -76)
    scroll:SetPoint("BOTTOMLEFT", 18, 18)
    local edit = CreateFrame("EditBox", nil, content, BackdropTemplateMixin and "BackdropTemplate" or nil)
    edit:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
    edit:SetWidth(560)
    edit:SetMultiLine(true); edit:SetAutoFocus(false); edit:SetMaxLetters(0); edit:SetFontObject("ChatFontNormal")
    T.StyleEditBox(edit)
    edit:SetScript("OnEscapePressed", function() f:Hide() end)
    local function fit()
        local _, breaks = (edit:GetText() or ""):gsub("\n", "\n")
        local height = math.max(tonumber(scroll:GetHeight()) or 0, 200, (breaks + 1) * 15 + 20)
        edit:SetHeight(height); content:SetHeight(height)
        scroll:UpdateScrollChildRect()
    end
    edit:SetScript("OnTextChanged", fit)
    f.edit = edit
    f:Hide()
    X.frame = f
    return f
end

function X.Show(scope)
    local f = create()
    f.edit:SetText(X.Text(scope))
    f:Show()
    f.edit:SetFocus()
    f.edit:HighlightText()
    return f
end
