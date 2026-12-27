-- Crafts: what each of your crafts cost you, per item made, so "Time to sell" can compare the AH price with what you
-- paid (Purchases.lua does the same for AH buys).
--
-- A craft is a UNIT_SPELLCAST_SUCCEEDED of the player whose spell is one of this character's recipes (a recipe ID is
-- its spell ID). At UNIT_SPELLCAST_START the reagents and the output in your bags are counted. Afterwards:
--   * reagents used: per slot, the reagent whose count dropped (else the first one you had enough of);
--   * each reagent's cost: what you paid for it (your last AH buy or craft of it), else its AH price now (or
--     typical), else a vendor's price (Vendor.lua). Gathered reagents count at what they'd sell for;
--   * items made: how many more of the output you have once the bags settle (recipes with a fixed yield: that).
-- Stored per realm and faction: realm.crafts[itemID] = { { time, unit cost, quantity, character, recipeID }, ... }
-- (newest last, the last 10 per item). ns.CostBasis combines buys and crafts into "what you paid" for a stack.
local _, ns = ...
local log = ns.Logger("Crafts")
local L = ns.L

local KEEP = 10
local SETTLE = 1.2       -- seconds after the cast for the crafted items to reach the bags

local casts = {}         -- [castGUID] = { recipe, recipeID, counts = { [itemID] = n }, output = n }
local byRecipe = nil     -- [recipeID] = recipe, from every profession of this character

local function Me() return UnitName("player") or "?" end

local function Crafts()
    local realm = ns.Realm()
    realm.crafts = realm.crafts or {}
    return realm.crafts
end

function ns.CraftsOf(itemID) return Crafts()[itemID] end

local function Recipe(spellID)
    if not byRecipe then
        byRecipe = {}
        for _, prof in pairs(ns.char.professions) do
            for id, recipe in pairs(prof.recipes) do byRecipe[id] = recipe end
        end
    end
    return byRecipe[spellID]
end
ns.Listen("DATA", function() byRecipe = nil end)

local function Count(itemID) return (C_Item and C_Item.GetItemCount or GetItemCount)(itemID, true) or 0 end

---------------------------------------------------------------------------
-- What you paid
---------------------------------------------------------------------------
-- Your newest buys and crafts of an item (this character's), newest first: { kind, time, unit, qty }.
local function Acquired(itemID)
    local out, me = {}, Me()
    for _, b in ipairs(ns.PurchasesOf(itemID) or {}) do
        if b[4] == me then out[#out + 1] = { kind = "bought", time = b[1], unit = b[2], qty = b[3] } end
    end
    for _, c in ipairs(Crafts()[itemID] or {}) do
        if c[4] == me then out[#out + 1] = { kind = "crafted", time = c[1], unit = c[2], qty = c[3] } end
    end
    table.sort(out, function(a, b) return a.time > b.time end)
    return out
end

-- What you paid for `have` of an item: the average of your newest buys and crafts until they cover that many.
-- Returns { unit, parts = { {kind, time, unit, qty}, ... }, covered } or nil if you never bought or crafted it.
function ns.CostBasis(itemID, have)
    local list = Acquired(itemID)
    if #list == 0 then return nil end
    have = math.max(have or 1, 1)
    local qty, total, parts = 0, 0, {}
    for _, a in ipairs(list) do
        local take = math.min(a.qty, have - qty)
        if take <= 0 then break end
        qty, total = qty + take, total + a.unit * take
        parts[#parts + 1] = a
    end
    return { unit = total / qty, parts = parts, covered = qty }
end

-- "bought 20 Mon 1 Dec, crafted 5 Tue 2 Dec"
function ns.CostBasisText(basis)
    local bits = {}
    for i, p in ipairs(basis.parts) do
        if i > 3 then bits[#bits + 1] = "..." break end
        bits[#bits + 1] = (p.kind == "bought" and L["bought %d at %s, %s"] or L["crafted %d at %s, %s"]):format(p.qty, ns.Money(p.unit), ns.DayText(p.time, L["%d %b"]))
    end
    return table.concat(bits, "; ")
end

-- One reagent's cost to you, and where it came from.
local function ReagentCost(itemID)
    local basis = ns.CostBasis(itemID, 1)
    if basis then return basis.unit, basis.parts[1].kind == "bought" and L["you paid"] or L["your craft"] end
    local now, _, src = ns.ReagentPrice(itemID)
    return now, src
end

---------------------------------------------------------------------------
-- Watching crafts
---------------------------------------------------------------------------
ns.On("UNIT_SPELLCAST_START", function(_, unit, castGUID, spellID)
    if unit ~= "player" or not castGUID then return end
    local recipe = Recipe(spellID)
    if not recipe then return end
    local counts = {}
    for _, slot in ipairs(recipe.reagents) do
        for _, id in ipairs(slot.ids) do counts[id] = Count(id) end
    end
    casts[castGUID] = { recipe = recipe, recipeID = spellID, counts = counts, output = Count(recipe.output) }
    log.debug("Craft started: %s", tostring(recipe.name))
end)

local function Forget(_, unit, castGUID)
    if unit == "player" and castGUID and casts[castGUID] then
        log.debug("Craft not finished: %s", tostring(casts[castGUID].recipe.name))
        casts[castGUID] = nil
    end
end
ns.On("UNIT_SPELLCAST_FAILED", Forget)
ns.On("UNIT_SPELLCAST_INTERRUPTED", Forget)

local function Record(c)
    local recipe = c.recipe
    local cost, complete, parts = 0, true, {}
    for _, slot in ipairs(recipe.reagents) do
        local used
        for _, id in ipairs(slot.ids) do
            if not used and Count(id) < (c.counts[id] or 0) then used = id end
        end
        if not used then
            for _, id in ipairs(slot.ids) do if not used and (c.counts[id] or 0) >= slot.qty then used = id end end
        end
        used = used or slot.ids[1]
        local unit, src = ReagentCost(used)
        if unit then
            cost = cost + unit * slot.qty
            parts[#parts + 1] = (L["%dx %s at %s (%s)"]):format(slot.qty, ns.ItemLabel(used), ns.Money(unit), src)
        else
            complete = false
            parts[#parts + 1] = (L["%dx %s (no price)"]):format(slot.qty, ns.ItemLabel(used))
        end
    end
    local made = Count(recipe.output) - c.output
    if recipe.qmin == recipe.qmax then
        made = recipe.qmin
    elseif made < recipe.qmin or made > recipe.qmax then
        made = (recipe.qmin + recipe.qmax) / 2
    end
    if not complete then
        log.info("Craft of %s not recorded: a reagent has no price (%s)", ns.ItemLabel(recipe.output), table.concat(parts, ", "))
        return
    end
    local unit = cost / math.max(made, 1)
    local crafts = Crafts()
    local list = crafts[recipe.output] or {}
    crafts[recipe.output] = list
    local last = list[#list]
    -- Repeated crafts of the same recipe at the same cost become one entry ("crafted 20"), not 20 entries.
    if last and last[4] == Me() and last[5] == c.recipeID and math.abs(last[2] - unit) < 1 and time() - last[1] < 600 then
        last[1], last[3] = time(), last[3] + made
    else
        list[#list + 1] = { time(), math.floor(unit + 0.5), made, Me(), c.recipeID }
        while #list > KEEP do table.remove(list, 1) end
    end
    log.info("Craft recorded: %s x%s at %s each (%s)", ns.ItemLabel(recipe.output), tostring(made), ns.Money(unit),
        table.concat(parts, ", "))
    ns.Fire("PURCHASES")
end

ns.On("UNIT_SPELLCAST_SUCCEEDED", function(_, unit, castGUID, spellID)
    if unit ~= "player" or not castGUID then return end
    local c = casts[castGUID]
    if not c then
        local recipe = Recipe(spellID)
        if not recipe then return end
        -- The start was missed (e.g. an instant craft): count from now; reagents are already gone.
        c = { recipe = recipe, recipeID = spellID, counts = {}, output = Count(recipe.output) }
    end
    casts[castGUID] = nil
    ns.After(SETTLE, "CraftSettle", function() Record(c) end)
end)
