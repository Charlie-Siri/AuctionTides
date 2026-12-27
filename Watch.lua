-- Watch: which items get recorded and how they're grouped.
--   craft:   made by a recipe (this character's, or any character's with "all characters" on)
--   reagent: gathered/farmed trade goods (herbs, ore, leather, cloth, meat, elemental, enchanting)
--            plus every reagent your recipes use
local _, ns = ...
local log = ns.Logger("Watch")

local TRADE_GOODS = 7
-- Trade Goods subclasses that are farmed or gathered.
local GATHERED = {
    [5] = "Cloth", [6] = "Leather", [7] = "Metal & Stone", [8] = "Meat & Fish", [9] = "Herbs",
    [10] = "Elemental", [12] = "Enchanting",
}

local recordCache = {}     -- [itemID] = true/false
local mine = nil           -- this character's { crafts = {[id]=prof}, reagents = {[id]=true}, byOutput = {[id]={recipes}} }

function ns.InvalidateWatch()
    wipe(recordCache)
    mine = nil
    log.debug("Watch caches cleared")
end

local function Mine()
    if mine then return mine end
    mine = { crafts = {}, reagents = {}, byOutput = {} }
    local includeUnlearned = ns.db.settings.includeUnlearned
    for profName, prof in pairs(ns.char.professions) do
        for recipeID, recipe in pairs(prof.recipes) do
            if recipe.learned or includeUnlearned then
                mine.crafts[recipe.output] = profName
                local list = mine.byOutput[recipe.output] or {}
                mine.byOutput[recipe.output] = list
                list[#list + 1] = { id = recipeID, recipe = recipe, prof = profName }
                for _, slot in ipairs(recipe.reagents) do
                    for _, id in ipairs(slot.ids) do mine.reagents[id] = true end
                end
            end
        end
    end
    return mine
end

-- Gathered group name ("Herbs", ...) or nil.
function ns.GatheredGroup(itemID)
    local classID, subclassID = ns.ItemClass(itemID)
    if classID == TRADE_GOODS then return GATHERED[subclassID] end
    return nil
end

-- Should a scan record this item's price?
function ns.ShouldRecord(itemID)
    if ns.IsOwned and ns.IsOwned(itemID) and not ns.db.ignore[itemID] then return true end   -- yours: worth knowing its price
    if ns.IsListed and ns.IsListed(itemID) and not ns.db.ignore[itemID] then return true end -- on the AH: are you undercut?
    local cached = recordCache[itemID]
    if cached ~= nil then return cached end
    local db = ns.db
    local yes = not db.ignore[itemID] and (db.tracked[itemID] ~= nil or db.watch[itemID] ~= nil
        or ns.GatheredGroup(itemID) ~= nil)
    recordCache[itemID] = yes and true or false
    return yes
end

-- "craft" or "reagent", and the group shown in lists ("Alchemy", "Herbs", ...).
function ns.Category(itemID)
    local m = Mine()
    if m.crafts[itemID] then return "craft", m.crafts[itemID] end
    local gathered = ns.GatheredGroup(itemID)
    if gathered then return "reagent", gathered end
    local t = ns.db.tracked[itemID]
    if m.reagents[itemID] or (t and t.reagent) then return "reagent", "Other reagents" end
    if t and t.craft then return "craft", "Other characters" end
    local classID = ns.ItemClass(itemID)
    if classID == TRADE_GOODS then return "reagent", "Other reagents" end
    return "craft", "Watched"
end

-- This character's recipes that make the item.
function ns.RecipesFor(itemID) return Mine().byOutput[itemID] end
function ns.IsMyReagent(itemID) return Mine().reagents[itemID] == true end

-- Everything the quick scan should price: tracked, watched, and gathered items seen in earlier scans.
function ns.ScanList()
    local seen, list = {}, {}
    local function add(id)
        if not seen[id] and not ns.db.ignore[id] then
            seen[id] = true
            list[#list + 1] = id
        end
    end
    for id in pairs(ns.db.tracked) do add(id) end
    for id in pairs(ns.db.watch) do add(id) end
    for id in pairs(ns.Realm().listed or {}) do add(id) end   -- your auctions (AHPrice): their price decides if you're undercut
    for id in pairs(ns.Realm().series) do add(id) end
    table.sort(list)
    return list
end

-- Items shown on a tab: "reagent" or "craft". This character's only, unless "all characters" is on.
function ns.ListItems(category)
    local m, all = Mine(), ns.db.settings.allChars
    local seen, list = {}, {}
    local function consider(id)
        if seen[id] or ns.db.ignore[id] then return end
        seen[id] = true
        local cat = ns.Category(id)
        if cat ~= category then return end
        local relevant = all or ns.db.watch[id] or m.crafts[id] or m.reagents[id] or ns.GatheredGroup(id)
        if relevant then list[#list + 1] = id end
    end
    for id in pairs(m.crafts) do consider(id) end
    for id in pairs(m.reagents) do consider(id) end
    for id in pairs(ns.db.watch) do consider(id) end
    for id in pairs(ns.Realm().series) do consider(id) end
    if all then for id in pairs(ns.db.tracked) do consider(id) end end
    return list
end
