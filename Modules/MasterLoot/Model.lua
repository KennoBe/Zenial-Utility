local _, NS = ...
local M = {}
NS.MasterLootModel = M
local L = NS.Logic

-- Rules of the master looter's rounds, without any client call: /roll (1-100) is main spec, /roll 99 (1-99) is off
-- spec. Main spec stands above off spec, then the higher roll counts. Any other range is listed last and never wins.
M.MainHigh, M.OffHigh = 100, 99
-- Wins of one raid evening belong together: after this pause without an award the count starts again.
M.WinsExpire = 12 * 3600

local RANK = {main = 1, off = 2}

function M.Kind(row)
    if row.low ~= 1 then return nil end
    return row.high == M.MainHigh and "main" or row.high == M.OffHigh and "off" or nil
end

-- A player's first roll counts; a repeat is only counted. Returns the stored row and whether it was new.
function M.Add(rolls, row)
    local stored, fresh = L.AddRoll(rolls, row)
    if fresh then
        row.kind = M.Kind(row)
        table.sort(rolls, function(a, b)
            local rankA, rankB = RANK[a.kind] or 3, RANK[b.kind] or 3
            if rankA ~= rankB then return rankA < rankB end
            if a.roll ~= b.roll then return a.roll > b.roll end
            return a.sequence < b.sequence
        end)
    end
    return stored, fresh
end

-- The best rolls: one row, several on a tie, none without a valid roll. The list is sorted.
function M.Best(rolls)
    local best, first = {}, rolls[1]
    if not first or not first.kind then return best end
    for _, row in ipairs(rolls) do
        if row.kind ~= first.kind or row.roll ~= first.roll then break end
        best[#best + 1] = row
    end
    return best
end

function M.Find(rolls, name)
    for _, row in ipairs(rolls) do if row.name == name then return row end end
end

function M.BaseName(name) return type(name) == "string" and (name:gsub("%-.*$", "")) or nil end

-- The index of a player in the client's candidate list ({[index] = name}). The full name goes first; without the realm
-- it has to be unambiguous, because the wrong index would hand the item to somebody else.
function M.Candidate(candidates, name)
    local found
    for index, candidate in pairs(candidates) do
        if candidate == name then return index end
    end
    for index, candidate in pairs(candidates) do
        if M.BaseName(candidate) == M.BaseName(name) then
            if found then return nil end
            found = index
        end
    end
    return found
end

-- Main spec wins per player, kept per character: {wins = {[name] = count}, winsAt = server time of the last award}.
function M.Wins(store, now)
    if type(store.wins) ~= "table" or type(store.winsAt) ~= "number" or now - store.winsAt > M.WinsExpire then
        store.wins, store.winsAt = {}, now
    end
    return store.wins
end

function M.AddWin(store, name, now)
    local wins = M.Wins(store, now)
    wins[name] = (tonumber(wins[name]) or 0) + 1
    store.winsAt = now
end
