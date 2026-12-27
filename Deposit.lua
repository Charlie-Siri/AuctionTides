-- Deposit: what putting an item up on the AH costs up front (the AH keeps it if the item doesn't sell), shown on item
-- tooltips anywhere, so you know before you get there.
--
-- The client only works deposits out at the AH (C_AuctionHouse.CalculateCommodityDeposit / CalculateItemDeposit), so
-- each visit checks the items in your bags: their exact deposits are kept, and they teach the rate per duration
-- (deposit / vendor price; retail's is 15%, 30% and 60% for 12, 24 and 48 hours). Any other item is estimated from
-- its vendor price at that rate, and the tooltip says "about".
local _, ns = ...
local log = ns.Logger("Deposit")
local L = ns.L

local DURATIONS = { "12h", "24h", "48h" }   -- index = the AH's duration argument
local DEFAULT_RATES = { 0.15, 0.30, 0.60 }
local RATE_MIN_SELL = 1000                  -- rates come from items worth 10s+ at a vendor (rounding and minimums skew cheap ones)
local KEEP_ITEMS = 1000
local BIND_ON_PICKUP, BIND_QUEST = 1, 4

local GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local ahOpen = false
local warnedNoAnswer = false

local function DB()
    local d = ns.db.deposit
    if type(d) ~= "table" then d = {}; ns.db.deposit = d end
    if type(d.items) ~= "table" then d.items = {} end
    return d
end

local function SellPrice(itemID)
    local sell = select(11, GetItemInfo(itemID))
    return type(sell) == "number" and sell or nil
end

local function Median(list)
    if #list == 0 then return nil end
    table.sort(list)
    local mid = math.floor((#list + 1) / 2)
    return #list % 2 == 1 and list[mid] or (list[mid] + list[mid + 1]) / 2
end

-- The rate per duration (learned at the AH, else retail's) and whether it was learned.
function ns.DepositRates()
    local d = ns.db and ns.db.deposit
    if d and d.rates then return d.rates, true end
    return DEFAULT_RATES, false
end

-- What posting `quantity` of an item costs, per duration { 12h, 24h, 48h }, and whether that's exact (seen at the AH)
-- or estimated from the vendor price. nil when there's nothing to go on.
function ns.Deposits(itemID, quantity)
    quantity = math.max(1, quantity or 1)
    local d = ns.db and ns.db.deposit
    local known = d and d.items and d.items[itemID]
    if known then
        if quantity == 1 and known[1] then return { known[1], known[2], known[3] }, true end
        if known.n == quantity and known.s then return { known.s[1], known.s[2], known.s[3] }, true end
    end
    local sell = SellPrice(itemID)
    if sell and sell > 0 then
        local rates = ns.DepositRates()
        local floor = d and d.floor or {}
        local out = {}
        for i = 1, #DURATIONS do
            out[i] = math.floor(sell * quantity * rates[i])
            if floor[i] then out[i] = math.max(out[i], floor[i]) end
        end
        return out, false
    end
    if known and known[1] then   -- no vendor price: the exact one-item deposit times the count
        return { known[1] * quantity, known[2] and known[2] * quantity, known[3] and known[3] * quantity }, false
    end
    return nil
end

---------------------------------------------------------------------------
-- Learning at the AH
---------------------------------------------------------------------------
local function Ask(itemID, location, commodity, duration, quantity)
    local ok, v
    if commodity then
        ok, v = pcall(C_AuctionHouse.CalculateCommodityDeposit, itemID, duration, quantity)
    else
        ok, v = pcall(C_AuctionHouse.CalculateItemDeposit, location, duration, quantity)
    end
    if not ok then log.debug("Deposit for item %d (%s) failed: %s", itemID, commodity and "commodity" or "item", tostring(v)) end
    return ok and type(v) == "number" and v or nil
end

local function Prune(items)
    local list = {}
    for id, rec in pairs(items) do list[#list + 1] = { id = id, at = rec.at or 0 } end
    if #list <= KEEP_ITEMS then return end
    table.sort(list, function(a, b) return a.at < b.at end)
    for i = 1, #list - KEEP_ITEMS do items[list[i].id] = nil end
end

-- Every item in your bags that can go on the AH: its exact deposit, one and the whole stack, for each duration.
function ns.LearnDeposits(why)
    if not (ahOpen and C_AuctionHouse and C_AuctionHouse.CalculateCommodityDeposit and C_AuctionHouse.CalculateItemDeposit
        and ItemLocation and C_Container and C_Container.GetContainerItemInfo) then return end
    local d = DB()
    local seen, checked, unanswered, uncached = {}, 0, 0, 0
    local points, lows = { {}, {}, {} }, { {}, {}, {} }   -- per duration: { dep, value = vendor price x count }; one-item deposits
    local lastBag = (NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4)
    for bag = 0, lastBag do
        for slot = 1, (C_Container.GetContainerNumSlots(bag) or 0) do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local id = info and info.itemID
            if id and not seen[id] and not info.isBound then
                seen[id] = true
                local location = ItemLocation:CreateFromBagAndSlot(bag, slot)
                local status = C_AuctionHouse.GetItemCommodityStatus and C_AuctionHouse.GetItemCommodityStatus(location)
                local commodity = Enum and Enum.ItemCommodityStatus and status == Enum.ItemCommodityStatus.Commodity
                local unit = {}
                for i = 1, #DURATIONS do unit[i] = Ask(id, location, commodity, i, 1) end
                if unit[1] then
                    checked = checked + 1
                    local rec = { unit[1], unit[2], unit[3], at = time() }
                    local count = info.stackCount or 1
                    if count > 1 then
                        rec.n, rec.s = count, {}
                        for i = 1, #DURATIONS do rec.s[i] = Ask(id, location, commodity, i, count) end
                    end
                    d.items[id] = rec
                    local sell = SellPrice(id)
                    if not sell then
                        uncached = uncached + 1
                        if C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
                    end
                    for i = 1, #DURATIONS do
                        if sell and unit[i] then
                            table.insert(lows[i], { dep = unit[i], sell = sell })
                            table.insert(points[i], { dep = unit[i], value = sell })
                        end
                        if sell and rec.s and rec.s[i] then table.insert(points[i], { dep = rec.s[i], value = sell * count }) end
                    end
                    log.debug("Deposit %s (%s, sells for %s): %s / %s / %s%s", ns.ItemLabel(id), commodity and "commodity" or "item",
                        tostring(sell), tostring(unit[1]), tostring(unit[2]), tostring(unit[3]),
                        rec.n and (" | stack of %d: %s / %s / %s"):format(rec.n, tostring(rec.s[1]), tostring(rec.s[2]), tostring(rec.s[3])) or "")
                else
                    unanswered = unanswered + 1
                end
            end
        end
    end
    Prune(d.items)
    if checked == 0 then
        if unanswered > 0 and not warnedNoAnswer then
            warnedNoAnswer = true
            log.warn("The client gave no deposit for any of %d bag items (%s): tooltips keep estimating", unanswered, why)
        end
        return
    end

    -- A minimum deposit: two or more items with different vendor prices that all cost the same lowest amount.
    d.floor = d.floor or {}
    for i = 1, #DURATIONS do
        local low, prices, n = nil, {}, 0
        for _, l in ipairs(lows[i]) do if not low or l.dep < low then low = l.dep end end
        for _, l in ipairs(lows[i]) do
            if l.dep == low and not prices[l.sell] then prices[l.sell] = true; n = n + 1 end
        end
        local floor = n >= 2 and low or nil
        if floor ~= d.floor[i] then log.info("Deposit minimum for %s: %s", DURATIONS[i], floor and (floor .. " copper") or "none seen") end
        d.floor[i] = floor
    end
    -- The rate per duration: the median share of the vendor price, over single items and whole stacks worth 10s+ at a
    -- vendor, leaving out deposits held up by the minimum.
    local old = d.rates
    local rates, used, learned = {}, 0, false
    for i = 1, #DURATIONS do
        local samples = {}
        for _, p in ipairs(points[i]) do
            if p.value >= RATE_MIN_SELL and p.dep ~= d.floor[i] then samples[#samples + 1] = p.dep / p.value end
        end
        rates[i] = Median(samples)
        if rates[i] then learned = true; used = math.max(used, #samples) end
        rates[i] = rates[i] or (old and old[i]) or DEFAULT_RATES[i]
    end
    if learned then
        d.rates, d.ratesAt = rates, time()
        local changed = not old
        for i = 1, #DURATIONS do changed = changed or math.abs((old and old[i] or 0) - rates[i]) > 0.0005 end
        if changed then
            log.info("Deposit rates from up to %d items and stacks: 12h %.1f%%, 24h %.1f%%, 48h %.1f%% of the vendor price", used,
                rates[1] * 100, rates[2] * 100, rates[3] * 100)
        end
    end
    log.info("Deposits checked for %d bag items (%s)%s", checked, why, unanswered > 0 and (", %d without an answer"):format(unanswered) or "")
    -- Items the client hadn't loaded give no vendor price to learn the rate from: once more when they're in.
    if uncached > 0 and why ~= "items loaded" then
        log.debug("%d bag items not loaded yet: checking again in 2 s", uncached)
        ns.Debounce("LearnDeposits", 2, function() ns.LearnDeposits("items loaded") end)
    end
end

ns.On("AUCTION_HOUSE_SHOW", function()
    ahOpen = true
    ns.After(1, "LearnDeposits", function() ns.LearnDeposits("AH opened") end)
end)
ns.On("AUCTION_HOUSE_CLOSED", function() ahOpen = false end)
ns.On("BAG_UPDATE_DELAYED", function()
    if ahOpen then ns.Debounce("LearnDeposits", 2, function() ns.LearnDeposits("bags changed") end) end
end)

---------------------------------------------------------------------------
-- Tooltip
---------------------------------------------------------------------------
local function Line(deps)
    local parts = {}
    for i, label in ipairs(DURATIONS) do
        if deps[i] then parts[#parts + 1] = label .. " " .. ns.Money(deps[i]) end
    end
    return table.concat(parts, "  ·  ")
end

-- How many are in the bag slot the tooltip shows (1 for links, the AH, merchants...).
local function StackOf(tooltip)
    local info = tooltip.GetPrimaryTooltipInfo and tooltip:GetPrimaryTooltipInfo()
    local args = info and info.getterArgs
    if info and info.getterName == "GetBagItem" and args and C_Container and C_Container.GetContainerItemInfo then
        local slot = C_Container.GetContainerItemInfo(args[1], args[2])
        if slot then return slot.stackCount or 1, slot.isBound end
    end
    return 1, false
end

-- An item the client hasn't loaded yet (a chat link): ask for it, and fill the tooltip again when it arrives.
local waiting = {}   -- [itemID] = tooltip
local function WaitFor(tooltip, itemID)
    if waiting[itemID] then return end
    waiting[itemID] = tooltip
    log.debug("Deposit line: item %d not loaded yet, asking for it", itemID)
    if C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(itemID) end
end
ns.On("GET_ITEM_INFO_RECEIVED", function(_, itemID)
    local tooltip = itemID and waiting[itemID]
    if not tooltip then return end
    waiting[itemID] = nil
    local info = tooltip:IsShown() and tooltip.GetPrimaryTooltipInfo and tooltip:GetPrimaryTooltipInfo()
    local data = info and info.tooltipData
    if data and data.id == itemID and tooltip.RefreshData then tooltip:RefreshData() end
end)

local function AddLine(tooltip, itemID)
    if not (ns.db and ns.db.settings.depositTip and itemID) then return end
    if not GetItemInfo(itemID) then WaitFor(tooltip, itemID); return end
    local bind = select(14, GetItemInfo(itemID))
    if bind == BIND_ON_PICKUP or bind == BIND_QUEST then return end
    local count, bound = StackOf(tooltip)
    if bound then return end
    local one, exact = ns.Deposits(itemID, 1)
    if not one then return end
    tooltip:AddLine((L["|cff4fc3f7Auction Tides|r deposit  %s"]):format(Line(one)) .. (exact and "" or L["  |cff888888(about)|r"]), 0.85, 0.85, 0.85)
    if count > 1 then
        local stack, stackExact = ns.Deposits(itemID, count)
        if stack then
            tooltip:AddLine((L["  Stack of %d:  %s"]):format(count, Line(stack)) .. (stackExact and "" or L["  |cff888888(about)|r"]), 0.85, 0.85, 0.85)
        end
    end
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
        if tooltip == GameTooltip or tooltip == ItemRefTooltip then ns.SafeCall("DepositTooltip", AddLine, tooltip, data and data.id) end
    end)
else
    log.warn("No tooltip data hook on this client: no deposit line on tooltips")
end

-- /tides deposit: the rates in use.
function ns.PrintDeposits()
    local rates, learned = ns.DepositRates()
    local d = ns.db.deposit or {}
    ns.Print(L["Deposit line on tooltips: %s."], ns.db.settings.depositTip and L["on"] or L["off"])
    ns.Print(L["Rates %s: 12h %.1f%%, 24h %.1f%%, 48h %.1f%% of the vendor price%s."],
        learned and (L["learned at the AH on %s"]):format(ns.DayText(d.ratesAt or time(), L["%d %b"] .. " %H:%M")) or L["assumed (visit the AH to learn them)"],
        rates[1] * 100, rates[2] * 100, rates[3] * 100,
        (d.floor and d.floor[1]) and (L[", at least %s"]):format(ns.Money(d.floor[1])) or "")
end
