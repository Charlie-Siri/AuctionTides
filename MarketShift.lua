-- MarketShift: prices from before a game change that moved the market for good are left out of every analysis.
--
-- Hotfix of 17 Dec 2026 (posted 17:04 PT = 18 Dec 01:04 UTC): herbs per node doubled, plus bonus Black Lotus. Herbs and
-- what's made from them settled at about half their price within ~12 hours; cloth, ore and the rest didn't move.
-- Only herb-based items are cut, and the old samples stay in the saved history (/tides shift off shows them again).
local _, ns = ...
local log = ns.Logger("MarketShift")
local L = ns.L

local SHIFT_HOUR = 499334   -- 18 Dec 2026 14:00 UTC, as time() / 3600
ns.SHIFT_TEXT = L["Prices from before 18 Dec aren't used: that hotfix doubled herbs per node"]

local TRADE_GOODS, HERB = 7, 9
local CONSUMABLE = 0
local BREWS = { [1] = true, [2] = true, [3] = true }   -- Potion, Elixir, Flask

local function IsHerbOrBrew(itemID)
    local classID, subclassID = ns.ItemClass(itemID)
    return (classID == TRADE_GOODS and subclassID == HERB) or (classID == CONSUMABLE and BREWS[subclassID] == true)
end

local function HerbBased(itemID) return ns.db.herbBased[itemID] or IsHerbOrBrew(itemID) end

-- Saved account-wide, because another character may not know the recipe that ties an item (a dye, a tea) to herbs.
function ns.RefreshHerbBased()
    local set, added, again = ns.db.herbBased, 0, true
    while again do   -- crafts used in other crafts: repeat until nothing new turns up
        again = false
        for _, prof in pairs(ns.char.professions) do
            for _, recipe in pairs(prof.recipes) do
                if not HerbBased(recipe.output) then
                    for _, slot in ipairs(recipe.reagents) do
                        for _, id in ipairs(slot.ids) do
                            if HerbBased(id) then set[recipe.output] = true end
                        end
                    end
                    if set[recipe.output] then added, again = added + 1, true end
                end
            end
        end
    end
    if added > 0 then
        log.info("%d more crafts use herbs: their prices from before the herb change are ignored", added)
        ns.ForgetViews()
    end
end

-- First hour whose samples count for this item, or nil if all do.
function ns.ShiftHour(itemID)
    if ns.db.settings.ignoreOldHerbPrices and HerbBased(itemID) then return SHIFT_HOUR end
end

function ns.SetShift(on)
    ns.db.settings.ignoreOldHerbPrices = on
    log.info("ignoreOldHerbPrices set to %s", tostring(on))
    ns.ForgetViews()
    ns.Fire("DATA")
end

function ns.PrintShift()
    local items, samples = 0, 0
    for id in pairs(ns.Realm().series) do
        local n = ns.IgnoredSamples(id)
        if n > 0 then items, samples = items + 1, samples + n end
    end
    if ns.db.settings.ignoreOldHerbPrices then
        ns.Print(L["%s. %d old samples of %d herb-based items are ignored, not deleted. Undo: /tides shift off."],
            ns.SHIFT_TEXT, samples, items)
    else
        ns.Print(L["Herb-based items use all their prices, also from before the herb change of 18 Dec. Ignore those: /tides shift on."])
    end
end

ns.Listen("LOGIN", ns.RefreshHerbBased)
