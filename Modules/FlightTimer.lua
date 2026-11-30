local _, NS = ...
local F = {}
NS.FlightTimer = F
local A, T, tr = NS.Adapter, NS.Theme, NS.Text

-- Bar with the remaining time of a flight-master flight. The client reports no flight time, so
-- the time comes from the measured duration of this route when there is one, otherwise from the
-- route length in FlightData.lua divided by the flight speed. Every finished flight stores its
-- measured duration for the next time. Nothing runs while the option is off or no flight is on.
--
-- Assumption, not verified in the client: Classic flight paths run at about 30 yards per second
-- along the way points (a third-party fit to measured Classic flights; the plain taxi speed of
-- the game data is 32). Measured times replace it after the first flight of each route.
local SPEED = 30.4
local WIDTH, HEIGHT = 300, 22
local KEY = 10000 -- route key: start node ID * KEY + destination node ID, the scheme of FlightData
local CLICK_WINDOW = 5 -- seconds between choosing a destination and the takeoff event
local MAX_RESUME = 3600 -- a saved flight older than this is not resumed after a reload
local MIN_MEASURE = 3 -- shorter flights are no flights
local TOLERANCE = {.5, 1.6} -- a measurement outside this share of the expected time is discarded

local function db() return NS.App.db end
local function on() return db().flightTimer == true end

local function now() return _G.GetTime and _G.GetTime() or 0 end
local function epoch() return _G.GetServerTime and _G.GetServerTime() or 0 end
local function onTaxi() return A.Call(_G.UnitOnTaxi, "player") == true end

----------------------------------------------------------------------
-- Route: node IDs and length, from the taxi map the client has open.
----------------------------------------------------------------------
local function nodeIDs()
    local api = _G.C_TaxiMap
    local mapID = A.Call(_G.GetTaxiMapID)
    local nodes = api and mapID and A.Call(api.GetAllTaxiNodes, mapID)
    local ids = {}
    if type(nodes) == "table" then
        for _, node in ipairs(nodes) do
            if type(node) == "table" and type(node.slotIndex) == "number" and type(node.nodeID) == "number"
                and A.Public(node.slotIndex) and A.Public(node.nodeID) then
                ids[node.slotIndex] = node.nodeID
            end
        end
    end
    return ids
end

-- The booked route to a slot: start and destination node ID (nil when the client does not tell),
-- the destination name as the client shows it, and the length in yards (nil when any direct path
-- is missing from the data). A route with several stops is the sum of its direct paths.
function F.Route(slot)
    local hops = A.Call(_G.GetNumRoutes, slot)
    if type(hops) ~= "number" or hops < 1 then return nil end
    local ids = nodeIDs()
    local lengths = NS.FlightData and NS.FlightData.lengths or {}
    local name = A.Call(_G.TaxiNodeName, slot)
    local route = {name = type(name) == "string" and name ~= "" and name or nil}
    route.from = ids[A.Call(_G.TaxiGetNodeSlot, slot, 1, true)]
    route.to = ids[slot]
    local yards = 0
    for hop = 1, hops do
        local first = ids[A.Call(_G.TaxiGetNodeSlot, slot, hop, true)]
        local second = ids[A.Call(_G.TaxiGetNodeSlot, slot, hop, false)]
        local length = first and second and lengths[first * KEY + second]
        if not length then yards = nil; break end
        yards = yards + length
    end
    route.yards = yards
    if route.from and route.to then route.key = route.from * KEY + route.to end
    return route
end

-- Seconds a route takes: the measured time first, then the calculated one, else nil.
function F.Duration(route)
    local measured = route.key and db().flightTimes[route.key]
    if type(measured) == "number" and measured > 0 then return measured, "measured" end
    if route.yards and route.yards > 0 then return route.yards / SPEED, "calculated" end
    return nil
end

----------------------------------------------------------------------
-- Bar
----------------------------------------------------------------------
local function place()
    local bar, saved = F.bar, db().flightPosition
    bar:ClearAllPoints()
    if type(saved.x) == "number" and type(saved.y) == "number" then
        bar:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", saved.x, saved.y)
    else
        bar:SetPoint("TOP", UIParent, "TOP", 0, -180)
    end
end

local function createBar()
    if F.bar then return F.bar end
    local bar = CreateFrame("Frame", "ZenialUtilityFlightTimer", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    bar:SetSize(WIDTH, HEIGHT)
    bar:SetFrameStrata("MEDIUM")
    bar:SetClampedToScreen(true)
    bar:SetMovable(true)
    bar:RegisterForDrag("LeftButton")
    bar:SetScript("OnDragStart", function(self) if F.moving then self:StartMoving() end end)
    bar:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        db().flightPosition = {x = self:GetLeft(), y = self:GetTop()}
        place()
    end)
    T.Panel(bar, "inset")
    bar.fill = bar:CreateTexture(nil, "ARTWORK")
    T.Tint(bar.fill, "SetColorTexture", "goldDim", .75)
    bar.fill:SetPoint("TOPLEFT", bar, "TOPLEFT", 3, -3)
    bar.fill:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 3, 3)
    bar.fill:SetWidth(1)
    bar.name = T.Text(bar, "", "GameFontHighlightSmall", "text")
    bar.name:SetPoint("LEFT", 8, 0)
    bar.name:SetWidth(WIDTH - 70)
    bar.name:SetWordWrap(false)
    bar.time = T.Text(bar, "", "GameFontHighlightSmall", "gold")
    bar.time:SetPoint("RIGHT", -8, 0)
    bar.time:SetJustifyH("RIGHT")
    bar:Hide()
    F.bar = bar
    place()
    return bar
end

local function clock(seconds)
    seconds = math.max(0, math.floor(seconds + .5))
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

local function title(name)
    if name then return string.format(tr("Flug nach %s", "Flight to %s"), name) end
    return tr("Flug", "Flight")
end

-- Draws the bar for a flight at an elapsed time. Without a duration only the destination shows.
local function render(flight, elapsed)
    local bar = F.bar
    bar.name:SetText(title(flight.name))
    if flight.duration then
        local share = math.min(1, elapsed / flight.duration)
        bar.fill:SetWidth(math.max(1, (WIDTH - 6) * share))
        bar.time:SetText(clock(flight.duration - elapsed))
    else
        bar.fill:SetWidth(1)
        bar.time:SetText("")
    end
end

----------------------------------------------------------------------
-- Flight: start, tick, end
----------------------------------------------------------------------
local function tick(self, step)
    local flight = F.flight
    if not flight then self:SetScript("OnUpdate", nil); return end
    flight.wait = (flight.wait or 0) + step
    if flight.wait < .2 then return end
    flight.wait = 0
    local elapsed = now() - flight.began
    -- The landing event is the exact end; this only catches a missed one.
    if elapsed > 2 and not onTaxi() then F.End(); return end
    render(flight, elapsed)
end

local function begin(flight, elapsed)
    createBar()
    F.flight = flight
    flight.began = now() - elapsed
    flight.wait = 0
    render(flight, elapsed)
    F.bar:Show()
    F.bar:SetScale(db().flightScale)
    F.bar:SetScript("OnUpdate", tick)
end

function F.Start(route)
    if F.flight or not route then return end
    local duration = F.Duration(route)
    local flight = {name = route.name, key = route.key, duration = duration, yards = route.yards}
    db().flightActive = {start = epoch(), name = route.name, key = route.key, duration = duration}
    begin(flight, 0)
end

-- Keeps the measured time of a finished flight for the next one on the same route.
local function measure(flight, elapsed)
    if not flight.key or flight.preview or elapsed < MIN_MEASURE then return end
    local expected = F.Duration({key = flight.key, yards = flight.yards})
    if expected and (elapsed < expected * TOLERANCE[1] or elapsed > expected * TOLERANCE[2]) then return end
    db().flightTimes[flight.key] = math.floor(elapsed + .5)
end

function F.End()
    local flight = F.flight
    if not flight then return end
    F.flight = nil
    measure(flight, now() - flight.began)
    db().flightActive = {}
    if F.bar then
        F.bar:SetScript("OnUpdate", nil)
        if not F.moving then F.bar:Hide() end
    end
end

-- A flight that is still on after a reload: the saved takeoff time tells how far it is.
function F.Resume()
    local saved = db().flightActive
    if F.flight or type(saved.start) ~= "number" then return end
    local age = epoch() - saved.start
    if not onTaxi() or age < 0 or age > MAX_RESUME then db().flightActive = {}; return end
    begin({name = saved.name, key = saved.key, duration = saved.duration, resumed = true}, age)
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
local pending

-- Called after the game took the chosen destination, while the taxi map is still open.
function F.TakeTaxiNode(slot)
    if not on() then return end
    local route = F.Route(slot)
    pending = route and {route = route, clicked = now()} or nil
end

function F.ControlLost()
    -- A destination chosen long ago must not start a flight at some other loss of control.
    if pending and now() - pending.clicked < CLICK_WINDOW then F.Start(pending.route) end
    pending = nil
end

function F.ControlGained()
    if F.flight and not onTaxi() then F.End() end
end

local listener = A.Listener({
    PLAYER_CONTROL_LOST = F.ControlLost,
    PLAYER_CONTROL_GAINED = F.ControlGained,
    PLAYER_ENTERING_WORLD = function() F.Resume() end,
})

local function hookTakeoff()
    if F.hooked or type(_G.TakeTaxiNode) ~= "function" or not _G.hooksecurefunc then return end
    F.hooked = true
    _G.hooksecurefunc("TakeTaxiNode", function(slot) F.TakeTaxiNode(slot) end)
end

----------------------------------------------------------------------
-- Moving and settings
----------------------------------------------------------------------
function F.SetMoving(active)
    createBar()
    F.moving = active == true
    if F.moving then
        if not F.flight then
            F.bar.name:SetText(tr("Flug-Anzeige: ziehen zum Verschieben", "Flight timer: drag to move"))
            F.bar.time:SetText("")
            F.bar.fill:SetWidth(WIDTH * .4)
        end
        F.bar:SetScale(db().flightScale)
        F.bar:EnableMouse(true)
        F.bar:Show()
    else
        F.bar:EnableMouse(false)
        if not F.flight then F.bar:Hide() end
    end
end

function F.ResetPosition()
    db().flightPosition = {}
    if F.bar then place() end
end

function F.SettingsChanged()
    listener:Set(on())
    if on() then
        hookTakeoff()
        if F.bar then F.bar:SetScale(db().flightScale) end
        return
    end
    pending = nil
    -- Switched off in flight: the bar goes without storing a time for a flight nobody watched.
    if F.flight then F.flight.key = nil; F.End() end
    db().flightActive = {}
    if F.moving then F.SetMoving(false) end
end
