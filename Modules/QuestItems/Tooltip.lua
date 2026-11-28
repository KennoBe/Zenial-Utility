local _, NS = ...
local Tip = {}
NS.QuestItemTooltip = Tip
local A, tr = NS.Adapter, NS.Text

-- Adds the reason of the last scan to the tooltip of a quest item: which quest needs it, or that it is no longer needed.

local function db() return NS.App.db end

local function on()
    local data = db()
    return data ~= nil and data.modInventory ~= false and data.questItems == true and data.questItemsTooltip ~= false
end

-- Lines for an item ID from the last scan, or nil.
function Tip.Lines(itemID)
    if not on() then return nil end
    local last = NS.QuestItemScan.last
    local verdict = last and last.verdicts and last.verdicts[itemID]
    if not verdict or #verdict.lines == 0 then return nil end
    return verdict.lines, verdict.group
end

local function postCall(tooltip, data)
    if tooltip ~= _G.GameTooltip or type(data) ~= "table" then return end
    local ok, id = pcall(function() return data.id end)
    if not ok or not A.Public(id) or type(id) ~= "number" then return end
    local lines, group = Tip.Lines(id)
    if not lines then return end
    for index, text in ipairs(lines) do
        if group ~= "keep" and index == 1 then tooltip:AddLine(text, 1, 0.45, 0.4)
        else tooltip:AddLine(text, 0.75, 0.75, 0.75) end
    end
end

-- Registered once; the handler checks the switches itself because the game cannot unregister it.
function Tip.Apply()
    if Tip.registered then return end
    local processor, kinds = _G.TooltipDataProcessor, _G.Enum and _G.Enum.TooltipDataType
    if type(processor) ~= "table" or type(processor.AddTooltipPostCall) ~= "function" or type(kinds) ~= "table" or kinds.Item == nil then return end
    if not on() then return end
    Tip.registered = pcall(processor.AddTooltipPostCall, kinds.Item, postCall)
end
