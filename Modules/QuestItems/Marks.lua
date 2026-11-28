local _, NS = ...
local Marks = {slots = {}}
NS.QuestItemMarks = Marks
local A, T, tr = NS.Adapter, NS.Theme, NS.Text

-- Marks the quest items of the groups "Safe" and "No quest in your log needs this" (not the keep list) with a red,
-- half transparent fill over the icon: in the Blizzard bags and bank, in ZENIAL UI, Baganator and Bagnon. The
-- scan hands over the marked slots after every pass; nothing here reads the game's items itself.

local ALPHA = 0.45
local ZENIAL_ID = "zenialutility.questitems"
local BAGANATOR_ID = "zenialutility_questitems"

local function db() return NS.App.db end

-- Marking needs the feature, the group of the inventory and its own switch.
local function active()
    local data = db()
    return data ~= nil and data.modInventory ~= false and data.questItems == true and data.questItemsMark ~= false
end

local function key(bag, slot) return tostring(bag) .. ":" .. tostring(slot) end

-- Does the slot still hold this item? Without the call the answer is "yes".
local function holds(bag, slot, itemID)
    local api = _G.C_Container
    if type(api) ~= "table" or type(api.GetContainerItemID) ~= "function" then return true end
    local current = A.Call(api.GetContainerItemID, bag, slot)
    return current == nil or current == itemID
end

function Marks.IsMarked(bag, slot, itemID)
    if not active() or bag == nil or slot == nil then return false end
    local marked = Marks.slots[key(bag, slot)]
    if not marked then return false end
    if itemID ~= nil and itemID ~= marked then return false end
    return holds(bag, slot, marked)
end

local function later(fn)
    local timer = _G.C_Timer
    if type(timer) == "table" and type(timer.After) == "function" then timer.After(0, fn) else fn() end
end

----------------------------------------------------------------------
-- The fill: one texture per button, kept in a table of our own.
----------------------------------------------------------------------
local overlays = setmetatable({}, {__mode = "k"})

local function iconOf(button)
    return button.icon or button.Icon or button.IconTexture or button
end

local function paint(button, bag, slot, itemID)
    local texture = overlays[button]
    if Marks.IsMarked(bag, slot, itemID) then
        if not texture then
            texture = button:CreateTexture(nil, "OVERLAY", nil, 7)
            texture:SetAllPoints(iconOf(button))
            T.Tint(texture, "SetColorTexture", "danger", ALPHA)
            overlays[button] = texture
        end
        texture:Show()
    elseif texture then
        texture:Hide()
    end
end

----------------------------------------------------------------------
-- Blizzard bags
----------------------------------------------------------------------
local function containerFrames()
    local out = {}
    if _G.ContainerFrameCombinedBags then out[#out + 1] = _G.ContainerFrameCombinedBags end
    for index = 1, tonumber(_G.NUM_CONTAINER_FRAMES) or 13 do
        local frame = _G["ContainerFrame" .. index]
        if frame then out[#out + 1] = frame end
    end
    return out
end

local function paintFrame(frame)
    if type(frame) ~= "table" or not frame.IsShown or not frame:IsShown() then return end
    if frame.EnumerateValidItems then
        for _, button in frame:EnumerateValidItems() do
            local bag = button.GetBagID and button:GetBagID() or (button.GetParent and button:GetParent():GetID())
            paint(button, bag, button:GetID())
        end
    elseif frame.GetName then
        -- Container windows of the older layout: named item buttons.
        local name, bag = frame:GetName(), frame:GetID()
        for index = 1, tonumber(frame.size) or 0 do
            local button = _G[name .. "Item" .. index]
            if button then paint(button, bag, button:GetID()) end
        end
    end
end

----------------------------------------------------------------------
-- Blizzard bank: item buttons of the classic bank frame and of the tab panel
----------------------------------------------------------------------
local function call(object, method)
    if type(object[method]) ~= "function" then return nil end
    local ok, value = pcall(object[method], object)
    if ok then return value end
    return nil
end

local function bankSlotOf(button)
    if button.isBag then return nil end
    local name = button.GetName and button:GetName()
    if name and name:find("Bag") then return nil end
    local tab = call(button, "GetBankTabID") or button.bankTabID
    if tab then
        local slot = call(button, "GetContainerSlotID") or button.containerSlotID
        if slot then return tab, slot end
        return nil
    end
    local bag = call(button, "GetBagID")
    if bag then return bag, button:GetID() end
    if name and name:match("^BankFrameItem%d+$") then
        local index = _G.Enum and _G.Enum.BagIndex
        return index and index.Bank or -1, button:GetID()
    end
    return nil
end

local function paintBankFrame(root)
    if type(root) ~= "table" then return end
    local seen = {}
    local function walk(frame, depth)
        if seen[frame] or depth > 8 then return end
        seen[frame] = true
        if frame.IsObjectType and frame:IsObjectType("Button") and frame.GetID then
            local bag, slot = bankSlotOf(frame)
            if bag then paint(frame, bag, slot) end
        end
        if frame.GetChildren then
            for _, child in ipairs({frame:GetChildren()}) do walk(child, depth + 1) end
        end
    end
    walk(root, 0)
end

local function paintBank()
    for _, name in ipairs({"BankFrame", "BankPanel"}) do paintBankFrame(_G[name]) end
end

----------------------------------------------------------------------
-- Bagnon (and its forks): its item buttons draw themselves on Update
----------------------------------------------------------------------
local bagnonButtons = setmetatable({}, {__mode = "k"})

local function paintBagnon(button)
    if type(button) ~= "table" then return end
    bagnonButtons[button] = true
    local cached = button.IsCached and button:IsCached()
    local bag = button.GetBag and button:GetBag() or button.GetBagID and button:GetBagID()
    if bag == nil and button.GetParent then bag = button:GetParent():GetID() end
    if cached or bag == nil then
        paint(button, nil, nil)
        return
    end
    paint(button, bag, button:GetID())
end

----------------------------------------------------------------------
-- Hooks and registrations, each made once
----------------------------------------------------------------------
local hooked = setmetatable({}, {__mode = "k"})

local function hookMethod(object, method, fn)
    if type(object) ~= "table" or type(object[method]) ~= "function" or type(_G.hooksecurefunc) ~= "function" then return end
    hooked[object] = hooked[object] or {}
    if hooked[object][method] then return end
    hooked[object][method] = true
    _G.hooksecurefunc(object, method, fn)
end

local function hookGame()
    for _, frame in ipairs(containerFrames()) do hookMethod(frame, "UpdateItems", paintFrame) end
    local panel = _G.BankPanel
    if type(panel) == "table" then
        for _, method in ipairs({"RefreshBankPanel", "GenerateItemSlotsForSelectedTab", "RefreshAllItemsForSelectedTab"}) do
            hookMethod(panel, method, function() later(function() paintBankFrame(panel) end) end)
        end
    end
    for _, name in ipairs({"Bagnon", "Bagnonium", "BagBrother"}) do
        local addon = _G[name]
        if type(addon) == "table" then
            for _, class in ipairs({"Item", "ContainerItem"}) do hookMethod(addon[class], "Update", paintBagnon) end
        end
    end
end

local function zenialUI(on)
    local api = _G.ZenialUI
    if type(api) ~= "table" or type(api.RegisterItemMark) ~= "function" then return end
    if on and not Marks.zenialOn then
        Marks.zenialOn = api.RegisterItemMark(ZENIAL_ID, function(bag, slot, itemID) return Marks.IsMarked(bag, slot, itemID) end) == true
    elseif not on and Marks.zenialOn then
        api.RegisterItemMark(ZENIAL_ID, nil)
        Marks.zenialOn = false
    end
end

-- Baganator cannot unregister a corner widget; the widget answers "no" while marking is off.
local function baganator()
    local api = _G.Baganator and _G.Baganator.API
    if type(api) ~= "table" or type(api.RegisterCornerWidget) ~= "function" or Marks.baganatorOn then return end
    Marks.baganatorOn = pcall(api.RegisterCornerWidget,
        tr("ZENIAL Utility: Quest-Gegenstand nicht mehr benötigt", "ZENIAL Utility: quest item no longer needed"), BAGANATOR_ID,
        function(_, details)
            local location = type(details) == "table" and details.itemLocation
            if type(location) ~= "table" then return false end
            local bag, slot = location.bagID, location.slotIndex
            if type(location.GetBagAndSlot) == "function" then bag, slot = location:GetBagAndSlot() end
            return Marks.IsMarked(bag, slot, details.itemID)
        end,
        function(itemButton)
            local texture = itemButton:CreateTexture(nil, "OVERLAY")
            texture:SetSize(12, 12)
            T.Tint(texture, "SetColorTexture", "danger", 0.9)
            return texture
        end,
        {corner = "top_left", priority = 1})
end

local function refreshOthers()
    local api = _G.ZenialUI
    if Marks.zenialOn and type(api) == "table" and type(api.RefreshItemMarks) == "function" then A.Call(api.RefreshItemMarks) end
    local baganatorApi = _G.Baganator and _G.Baganator.API
    if Marks.baganatorOn and type(baganatorApi) == "table" and type(baganatorApi.RequestItemButtonsRefresh) == "function" then
        A.Call(baganatorApi.RequestItemButtonsRefresh)
    end
end

-- Draws everything again from the current marks.
function Marks.Repaint()
    for _, frame in ipairs(containerFrames()) do paintFrame(frame) end
    paintBank()
    for button in pairs(bagnonButtons) do paintBagnon(button) end
    refreshOthers()
end

-- The scan has a new result (nil: nothing to mark).
function Marks.Update(result)
    local slots = {}
    if result and active() then
        local function add(rows)
            for _, row in ipairs(rows or {}) do slots[key(row.bag, row.slot)] = row.item end
        end
        add(result.safe)
        add(result.loose)
        -- The bank is marked only while it is open.
        if result.bankOpen then add(result.bank) end
    end
    Marks.slots = slots
    Marks.Repaint()
end

-- The settings changed: hooks and registrations follow the switches.
function Marks.Apply()
    if active() then
        hookGame()
        baganator()
        zenialUI(true)
    else
        zenialUI(false)
        Marks.slots = {}
        Marks.Repaint()
    end
end
