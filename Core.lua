local addonName, NS = ...
local A, L, G, H, MT = NS.Adapter, NS.Logic, NS.Graphics, NS.Helpers, NS.MapTools
local App = {missingEvents = {}}
NS.App = App

function App:Changed()
    self.db = L.Sanitize(self.db)
    ZenialUtilityDB = self.db
    NS.Profiles.Store()
    MT.Refresh()
    NS.SettingsUI.Refresh()
    NS.RollWindow.SettingsChanged()
    self:ModulesChanged()
    self:WakeTick()
end

-- Modules register here and switch their own events and frames on or off.
App.modules = {}
function App:AddModule(module) self.modules[#self.modules + 1] = module end
function App:ModulesChanged()
    for _, module in ipairs(self.modules) do
        if module.SettingsChanged then module.SettingsChanged() end
    end
end
App:AddModule(NS.Characters)
App:AddModule(NS.AutoBuy)
App:AddModule(NS.Reminders)
App:AddModule(NS.Quests)
App:AddModule(NS.InfoBar)
App:AddModule(NS.Inventory)
App:AddModule(NS.QuestItems)
App:AddModule(NS.Tooltips)
App:AddModule(NS.Comfort)
App:AddModule(NS.LootFeed)
App:AddModule(NS.FlightTimer)
App:AddModule(NS.LootRoll)
App:AddModule(NS.MasterLoot)
App:AddModule(NS.ActionRanks)
App:AddModule(NS.LogErrors)
App:AddModule(NS.LogPerf)
App:AddModule(NS.LogRecorder)

function App:GraphicsConfirm()
    NS.GraphicsConfirm.Show()
    self:WakeTick()
end
function App:GraphicsConfirmDone()
    NS.GraphicsConfirm.Hide()
    NS.SettingsUI.Refresh()
end

function App:Initialize()
    if self.db then return end
    NS.LogStore.Init()
    NS.LogErrors.Install()
    local fresh = type(ZenialUtilityDB) ~= "table" or next(ZenialUtilityDB) == nil
    self.db = L.Sanitize(ZenialUtilityDB)
    ZenialUtilityDB = self.db
    NS.Profiles.Initialize()
    NS.Setup.Initialize(fresh)
    NS.LogPerf.Install()
    NS.LogRecorder.Install()
end

local driver = CreateFrame("Frame")
NS.Driver = driver
local events = {"ADDON_LOADED", "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED",
    "CVAR_UPDATE", "UPDATE_MACROS", "PLAYER_MONEY", "QUEST_TURNED_IN", "MERCHANT_SHOW", "MERCHANT_CLOSED", "QUEST_DETAIL", "QUEST_PROGRESS", "QUEST_COMPLETE",
    "QUEST_GREETING", "GOSSIP_SHOW", "UPDATE_INVENTORY_DURABILITY", "BAG_UPDATE_DELAYED", "UNIT_INVENTORY_CHANGED",
    "PLAYER_LEVEL_UP", "BOSS_KILL", "ENCOUNTER_END", "TIME_PLAYED_MSG", "CHAT_MSG_SYSTEM"}
for _, event in ipairs(events) do
    if not pcall(driver.RegisterEvent, driver, event) then App.missingEvents[#App.missingEvents + 1] = event end
end

driver:SetScript("OnEvent", function(_, event, ...)
    local first = ...
    if event == "ADDON_LOADED" then
        if first == addonName then App:Initialize() end
        if App.db then MT.TryAttach() end
        return
    end
    if event == "PLAYER_LOGIN" then
        App:Initialize()
        NS.Profiles.Login()
        G.ResumeUnanswered(App.db)
        NS.Characters.Update()
        H.AttachTooltips()
        MT.Refresh()
        NS.Setup.Schedule()
        App:ModulesChanged()
        App:WakeTick()
        return
    end
    if not App.db then return end
    if event == "PLAYER_ENTERING_WORLD" then
        H.CheckAll()
    elseif event == "PLAYER_REGEN_ENABLED" then
        H.CombatChanged(false)
        MT.CombatEnded()
        NS.Profiles.CombatEnded()
        NS.SettingsUI.Refresh()
    elseif event == "PLAYER_REGEN_DISABLED" then
        H.CombatChanged(true)
        NS.SettingsUI.Refresh()
    elseif event == "CVAR_UPDATE" or event == "UPDATE_MACROS" then
        NS.SettingsUI.Refresh()
    elseif event == "PLAYER_LEVEL_UP" then
        MT.LevelChanged(first)
        H.Event(event, ...)
    else
        H.Event(event, ...)
    end
end)

-- The per-frame script exists only while something is running. An idle addon has none.
local attachTimer = 0
local function tick(_, dt)
    if not App.db then return end
    G.Tick(App.db, dt)
    NS.GraphicsConfirm.Update()
    H.Tick(dt)
    -- The world map can load late. Keep looking, as Community does, until the pin exists.
    if not MT.pin then
        attachTimer = attachTimer + dt
        if attachTimer >= 5 then attachTimer = 0; MT.TryAttach() end
    end
    if not G.deadline and not H.Busy() and MT.pin then driver:SetScript("OnUpdate", nil) end
end
function App:WakeTick() driver:SetScript("OnUpdate", tick) end
App:WakeTick()

SLASH_ZENIALUTILITY1 = "/zutil"
SLASH_ZENIALUTILITY2 = "/zenialutility"
SlashCmdList.ZENIALUTILITY = function(command)
    if not App.db then return end
    command = (command or ""):match("^%s*(.-)%s*$"):lower()
    local lootCommand = command:match("^loot%s+(%a+)$")
    if lootCommand == "history" then NS.LootRollHistory.Show()
    elseif lootCommand == "test" then
        local Demo = NS.LootRollDemo
        if Demo.Running() then Demo.Stop() else Demo.Start() end
    elseif lootCommand == "debug" then
        A.Print("loot roll: " .. NS.LootRoll.Status())
        for _, line in ipairs(NS.LootRoll.Dump()) do A.Print(line) end
    elseif command == "quest" then NS.QuestItems.Slash()
    elseif command == "ml" then NS.MasterLootWindow.Show()
    elseif command == "config" then NS.Setup.Open()
    elseif NS.SettingsUI.Titles[command] then NS.SettingsUI.Open(command)
    else NS.SettingsUI.Toggle() end
end

SLASH_ZENIALUTILITYWAY1 = "/zway"
SlashCmdList.ZENIALUTILITYWAY = function(text) if App.db then MT.Waypoint(text) end end

_G.ZenialAddonPanels = _G.ZenialAddonPanels or {}
_G.ZenialAddonPanels.ZenialUtility = {apiVersion = 1, CreatePanel = function(parent)
    local view = NS.SettingsUI.Create(parent, true)
    return view.frame, function() view:Refresh() end
end}
