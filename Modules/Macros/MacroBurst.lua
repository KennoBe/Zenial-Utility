local _, NS = ...
local B = {}
NS.MacroBurst = B
local A, tr, M = NS.Adapter, NS.Text, NS.Macros

-- Building blocks of the burst macro: pure data and text logic, no frames.
-- It never rotates or automates anything: it only lists what the player ticked, one line each.

local function data() return NS.MacroBurstData or {} end

local function classEntries(section, key)
    local group = data()[section]
    local list = group and group[key]
    return type(list) == "table" and list or {}
end

local function spellOption(kind, row)
    return {
        key = row.key, kind = kind, spell = row.spell, label = A.SpellName(row.spell) or row.key, known = A.SpellKnown(row.spell),
        spec = row.spec, talent = row.talent, lvl = row.lvl, cd = row.cd, cat = row.cat,
    }
end

-- Selectable blocks for this class and race in a fixed order. Unlearned spells stay listed with known = false.
function B.Options()
    local class, options = A.PlayerClass(), {}
    if class == "HUNTER" or class == "WARLOCK" then
        options[#options + 1] = {key = "PET", kind = "pet", label = tr("Begleiter angreifen", "Pet attack"), known = true}
    end
    for slot = 13, 14 do
        options[#options + 1] = {key = "TRINKET" .. slot, kind = "trinket", slot = slot,
            label = tr("Schmuckstück ", "Trinket ") .. (slot - 12), known = true}
    end
    local race = A.PlayerRace()
    for _, row in ipairs(race and classEntries("racials", race) or {}) do options[#options + 1] = spellOption("racial", row) end
    for _, row in ipairs(classEntries("classes", class)) do options[#options + 1] = spellOption("cooldown", row) end
    for _, row in ipairs(classEntries("finishers", class)) do options[#options + 1] = spellOption("finisher", row) end
    return options
end

local function store(create)
    local db = NS.App and NS.App.db
    if not db then return nil end
    if create and type(db.macroBurst) ~= "table" then db.macroBurst = {} end
    return db.macroBurst
end

local function specMatches(option, spec)
    if not option.spec or #option.spec == 0 or not spec then return true end
    for _, key in ipairs(option.spec) do
        if key == spec then return true end
    end
    return false
end

local function defaultSelection(options)
    local keys, spec = {}, M.PlayerSpec()
    for _, option in ipairs(options) do
        if option.known and (option.kind == "racial" or (option.kind == "cooldown" and specMatches(option, spec))) then
            keys[option.key] = true
        end
    end
    return {keys = keys}
end

-- The saved choice of this class without unknown or no longer learned entries; the default when nothing is saved.
function B.Selection()
    local options = B.Options()
    local saved = store()
    saved = saved and saved[A.PlayerClass()]
    if type(saved) ~= "table" then return defaultSelection(options) end
    local byKey = {}
    for _, option in ipairs(options) do byKey[option.key] = option end
    local keys = {}
    for key, on in pairs(type(saved.keys) == "table" and saved.keys or {}) do
        local option = byKey[key]
        if on == true and option and option.kind ~= "finisher" and option.known then keys[key] = true end
    end
    local finisher = byKey[saved.finisher]
    return {keys = keys, finisher = finisher and finisher.kind == "finisher" and finisher.known and finisher.key or nil}
end

-- Saves the current choice (starting from the default the first time) so one change keeps the rest.
local function writable()
    local db = store(true)
    if not db then return nil end
    local class = A.PlayerClass()
    if type(db[class]) ~= "table" then
        local current = B.Selection()
        db[class] = {keys = current.keys, finisher = current.finisher}
    end
    if type(db[class].keys) ~= "table" then db[class].keys = {} end
    return db[class]
end

function B.Toggle(key, on)
    local target
    for _, option in ipairs(B.Options()) do
        if option.key == key then target = option end
    end
    if not target or target.kind == "finisher" or (on and not target.known) then return false end
    local saved = writable()
    if not saved then return false end
    saved.keys[key] = on and true or nil
    return true
end

function B.SetFinisher(key)
    local target
    for _, option in ipairs(B.Options()) do
        if option.key == key and option.kind == "finisher" then target = option end
    end
    if key ~= nil and (not target or not target.known) then return false end
    local saved = writable()
    if not saved then return false end
    saved.finisher = key
    return true
end

-- The macro as a NS.MacroData style row, plus size and overlap information for the window.
function B.Build()
    local options, selection = B.Options(), B.Selection()
    local pet, trinkets, racials, cooldowns, finisher = false, {}, {}, {}, nil
    for _, option in ipairs(options) do
        if option.kind == "pet" and selection.keys[option.key] then pet = true
        elseif option.kind == "trinket" and selection.keys[option.key] then trinkets[#trinkets + 1] = option.slot
        elseif option.kind == "racial" and selection.keys[option.key] then racials[#racials + 1] = option
        elseif option.kind == "cooldown" and selection.keys[option.key] then cooldowns[#cooldowns + 1] = option
        elseif option.kind == "finisher" and selection.finisher == option.key then finisher = option end
    end
    local lines, spells, chosen = {}, {}, {}
    local tooltip = finisher or cooldowns[1]
    lines[1] = tooltip and ("#showtooltip {s:" .. tooltip.spell .. "}") or "#showtooltip"
    if pet then lines[#lines + 1] = "/petattack" end
    for _, slot in ipairs(trinkets) do lines[#lines + 1] = "/use " .. slot end
    for _, group in ipairs({racials, cooldowns, {finisher}}) do
        for _, option in ipairs(group) do
            lines[#lines + 1] = "/cast {s:" .. option.spell .. "}"
            spells[#spells + 1] = option.spell
            chosen[#chosen + 1] = option
        end
    end
    local entry = {
        id = "BURST", class = A.PlayerClass(), nameDE = "Burst-Makro", nameEN = "Burst macro", shortDE = "Burst", shortEN = "Burst",
        descDE = "", descEN = "", body = table.concat(lines, "\n"), spells = #spells > 0 and spells or nil,
    }
    local resolved = entry.body:gsub("{s:(%d+)}", function(id) return A.SpellName(tonumber(id)) or "" end)
    local shared = {}
    for first = 1, #chosen do
        for second = first + 1, #chosen do
            if chosen[first].cat and chosen[first].cat == chosen[second].cat then
                shared[#shared + 1] = {a = chosen[first].key, b = chosen[second].key}
            end
        end
    end
    return entry, {
        length = #resolved, max = M.MAX_BODY, tooLong = #resolved > M.MAX_BODY,
        empty = not pet and #trinkets == 0 and #chosen == 0, shared = shared,
    }
end
