-- Purchases: what you bought on the Auction House, at what price, so tooltips can say "you last bought at X" and the
-- Now tab can say when to sell it again.
--
-- The AH has two ways to buy, and both are watched by hooking the C_AuctionHouse calls (so purchases made through
-- other addons count too, e.g. VendorPrinter's bulk buy):
--   * commodities (stackable goods): StartCommoditiesPurchase(itemID, qty) -> COMMODITY_PRICE_UPDATED(unit, total)
--     -> ConfirmCommoditiesPurchase -> COMMODITY_PURCHASE_SUCCEEDED (or _FAILED)
--   * items: PlaceBid(auctionID, buyout) on a result of the last item search -> AUCTION_HOUSE_PURCHASE_COMPLETED(auctionID)
-- Stored per realm and faction: realm.buys[itemID] = { { time, unit price, quantity, character }, ... } (newest last,
-- the last 10 per item).
local _, ns = ...
local log = ns.Logger("Purchases")

local KEEP = 10
local HOLD_DAYS = 14          -- purchases this recent, still in your bags, are listed under "Bought"

local commodity = nil         -- { itemID, qty, unit, total, at }
local bids = {}               -- [auctionID] = { itemID, qty, total, at }
local itemKeys = {}           -- item search keys seen lately (to find what a PlaceBid bought)
local told = {}               -- [itemID] = GetTime() of the last "best time to sell" chat line

local function Me() return UnitName("player") or "?" end

local function Buys()
    local realm = ns.Realm()
    realm.buys = realm.buys or {}
    return realm.buys
end

-- All recorded purchases of an item (oldest first), or nil.
function ns.PurchasesOf(itemID) return Buys()[itemID] end

-- The newest purchase of an item, optionally by this character only.
function ns.LastPurchase(itemID, mineOnly)
    local list = Buys()[itemID]
    if not list then return nil end
    for i = #list, 1, -1 do
        local b = list[i]
        if not mineOnly or b[4] == Me() then return { time = b[1], unit = b[2], qty = b[3], char = b[4] } end
    end
end

local function Record(itemID, unit, qty, how)
    if not itemID or not unit or unit <= 0 then
        log.warn("Purchase not recorded (%s): item %s, unit price %s", how, tostring(itemID), tostring(unit))
        return
    end
    local buys = Buys()
    local list = buys[itemID] or {}
    buys[itemID] = list
    list[#list + 1] = { time(), math.floor(unit + 0.5), qty or 1, Me() }
    while #list > KEEP do table.remove(list, 1) end
    log.info("Purchase recorded (%s): %dx %s at %s each", how, qty or 1, ns.ItemLabel(itemID), ns.Money(unit))
    -- Tell the player right away when to come back and sell (once a minute per item: bulk buys come in batches).
    local a = ns.Advice(itemID)
    local plan = a and ns.BuySellPlan(a)
    if plan and GetTime() - (told[itemID] or -math.huge) >= 60 then
        told[itemID] = GetTime()
        local net = ns.AfterCut(plan.price)
        ns.Print("Bought %dx %s at %s. Best time to sell: %s (%s), around %s: %s each after the AH cut.", qty or 1,
            ns.ItemLink(itemID), ns.Money(unit), ns.CellLabel(plan.cell, true), ns.InText(plan.hours), ns.Money(plan.price),
            ns.Money(net - unit))
    end
    ns.Fire("PURCHASES")
end

local function Hook(name, fn)
    if C_AuctionHouse and C_AuctionHouse[name] then
        hooksecurefunc(C_AuctionHouse, name, function(...) ns.SafeCall("Hook:" .. name, fn, ...) end)
    else
        log.warn("C_AuctionHouse.%s missing: purchases made that way aren't recorded", name)
    end
end

-- Commodities
Hook("StartCommoditiesPurchase", function(itemID, qty)
    commodity = { itemID = itemID, qty = qty, at = GetTime() }
    log.debug("Commodity purchase started: %dx %s", qty or 0, ns.ItemLabel(itemID))
end)
ns.On("COMMODITY_PRICE_UPDATED", function(_, unit, total)
    if commodity then commodity.unit, commodity.total = unit, total end
end)
Hook("ConfirmCommoditiesPurchase", function(itemID, qty)
    if commodity and commodity.itemID == itemID then
        commodity.qty, commodity.confirmed = qty or commodity.qty, true
    else
        commodity = { itemID = itemID, qty = qty, confirmed = true, at = GetTime() }
    end
end)
ns.On("COMMODITY_PURCHASE_SUCCEEDED", function()
    local c = commodity
    commodity = nil
    if not c then log.warn("Commodity purchase succeeded but its start wasn't seen") return end
    local unit = c.total and c.qty and c.qty > 0 and c.total / c.qty or c.unit
    if not unit then   -- no price quote seen: the cheapest listing we know of
        local s = ns.Series(c.itemID)
        unit = s and #s.p > 0 and s.p[#s.p] > 0 and s.p[#s.p] or nil
    end
    Record(c.itemID, unit, c.qty, "commodity")
end)
ns.On("COMMODITY_PURCHASE_FAILED", function()
    if commodity then log.info("Commodity purchase failed: %s", ns.ItemLabel(commodity.itemID)) end
    commodity = nil
end)

-- Items (one auction at a time)
ns.On("ITEM_SEARCH_RESULTS_UPDATED", function(_, itemKey)
    if type(itemKey) ~= "table" or not itemKey.itemID then return end
    for i, k in ipairs(itemKeys) do if k.itemID == itemKey.itemID then table.remove(itemKeys, i) break end end
    table.insert(itemKeys, 1, itemKey)
    while #itemKeys > 5 do table.remove(itemKeys) end
end)
Hook("PlaceBid", function(auctionID, amount)
    for _, key in ipairs(itemKeys) do
        local n = C_AuctionHouse.GetNumItemSearchResults and C_AuctionHouse.GetNumItemSearchResults(key) or 0
        for i = 1, n do
            local info = C_AuctionHouse.GetItemSearchResultInfo(key, i)
            if info and info.auctionID == auctionID then
                local qty = info.quantity or 1
                if info.buyoutAmount and amount and amount >= info.buyoutAmount then
                    bids[auctionID] = { itemID = key.itemID, qty = qty, total = amount, at = GetTime() }
                else
                    log.info("Bid placed on %s (not a buyout): recorded only if it's won", ns.ItemLabel(key.itemID))
                end
                return
            end
        end
    end
    log.debug("PlaceBid on auction %s: not found in recent item searches", tostring(auctionID))
end)
ns.On("AUCTION_HOUSE_PURCHASE_COMPLETED", function(_, auctionID)
    local b = bids[auctionID]
    bids[auctionID] = nil
    if b then Record(b.itemID, b.total / math.max(b.qty, 1), b.qty, "buyout") end
end)

-- Items this character bought in the last two weeks and still has (bags and bank): candidates to sell again.
function ns.Holdings()
    local out, cutoff = {}, time() - HOLD_DAYS * 86400
    local count = (C_Item and C_Item.GetItemCount) or GetItemCount
    for itemID in pairs(Buys()) do
        local last = ns.LastPurchase(itemID, true)
        if last and last.time >= cutoff then
            local have = count and count(itemID, true) or 0
            if have > 0 then out[#out + 1] = { itemID = itemID, last = last, have = have } end
        end
    end
    return out
end

-- "You last bought" line for tooltips and the detail panel.
function ns.PurchaseText(itemID)
    local last = ns.LastPurchase(itemID)
    if not last then return nil end
    local who = last.char ~= Me() and (" by " .. last.char) or ""
    return ("You last bought %dx at %s each, %s%s"):format(last.qty, ns.Money(last.unit), date("%a %d %b", last.time), who)
end

ns.Listen("PURCHASES", function() if ns.Refresh then ns.Refresh() end end)
