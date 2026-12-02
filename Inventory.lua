-- Inventory: what this character has in its bags and bank that could go on the AH, and whether now is the time
-- to sell it.
--
-- Bags are read live (BAG_UPDATE_DELAYED). The bank can only be read while it's open, so each visit saves a
-- snapshot per character (AuctionTidesCharDB.bank); nothing in the bank changes without a visit anyway.
-- Soulbound items are skipped: they can't be sold on the AH. Items you own are also recorded by every full scan
-- (see ns.ShouldRecord), so they get a price history even if no recipe uses them.
local _, ns = ...
local log = ns.Logger("Inventory")

local BANK = (Enum and Enum.BagIndex and Enum.BagIndex.Bank) or BANK_CONTAINER or -1
local MIN_VALUE = 100          -- copper: stacks worth less than 1s on the AH (after the cut) aren't worth the trip
local LATER_GAIN = 0.03        -- a later slot must pay 3% more than now to say "wait"

local bags = nil               -- [itemID] = unbound count in the bags (nil = not read yet)
local bankOpen = false
local version = 0              -- bumps when bags or bank change

local function Container(bag, into)
    local slots = C_Container.GetContainerNumSlots(bag) or 0
    for slot = 1, slots do
        local info = C_Container.GetContainerItemInfo(bag, slot)
        if info and info.itemID and not info.isBound then
            into[info.itemID] = (into[info.itemID] or 0) + (info.stackCount or 1)
        end
    end
    return slots
end

local function LastBag() return NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4 end

local function ReadBags()
    local found = {}
    for bag = 0, LastBag() do Container(bag, found) end
    bags = found
    version = version + 1
end

local function ReadBank()
    local found = {}
    local slots = Container(BANK, found)
    local first = LastBag() + 1
    for bag = first, first + (NUM_BANKBAGSLOTS or 7) - 1 do slots = slots + Container(bag, found) end
    if slots == 0 then return log.debug("Bank open but no slots readable yet") end
    ns.char.bank = { at = time(), items = found }
    version = version + 1
    log.info("Bank read: %d slots, %d tradable kinds of item", slots, ns.CountKeys(found))
end

-- [itemID] = { bags = n, bank = n } for everything tradable this character has.
local owned, ownedVersion = nil, -1
function ns.Owned()
    if not bags then ReadBags() end
    if ownedVersion == version and owned then return owned end
    owned, ownedVersion = {}, version
    for id, n in pairs(bags) do owned[id] = { bags = n, bank = 0 } end
    local bank = ns.char.bank and ns.char.bank.items or {}
    for id, n in pairs(bank) do
        owned[id] = owned[id] or { bags = 0, bank = 0 }
        owned[id].bank = n
    end
    return owned
end

function ns.IsOwned(itemID) return ns.Owned()[itemID] ~= nil end
function ns.BankSeen() return ns.char.bank and ns.char.bank.at end

local function VendorPrice(itemID)
    local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    return select(11, getInfo(itemID)) or 0
end

---------------------------------------------------------------------------
-- Sell now, or when?
---------------------------------------------------------------------------
local cache, cacheKey = nil, nil

-- Returns { now = {...}, later = {...}, noData = n, vendor = n }. Each entry:
--   { itemID, a, have, bags, bank, price (each, now), net (each after the AH cut), total, why, color, tip lines,
--     plan (for later), last (your purchase, if recent) }
function ns.SellList()
    local own = ns.Owned()
    local key = ("%d:%d:%d:%d"):format(version, ns.dataVersion or 0, ns.settingsVersion or 0, ns.HourNow())
    if cache and cacheKey == key then return cache end
    local out = { now = {}, later = {}, noData = 0, vendor = 0 }
    for id, where in pairs(own) do
        if not ns.db.ignore[id] then
            local a = ns.Advice(id)
            local have = where.bags + where.bank
            if not (a and a.r.typical) then
                out.noData = out.noData + 1
            else
                local price = a.price or (a.unlisted and math.max(a.r.typical, a.expected or 0)) or nil
                local net = price and ns.AfterCut(price)
                local vendor = VendorPrice(id)
                local last = ns.LastPurchase and ns.LastPurchase(id, true)
                if last and last.time < time() - 14 * 86400 then last = nil end
                local e = { itemID = id, a = a, have = have, bags = where.bags, bank = where.bank, price = price, net = net,
                    last = last, tip = {} }
                if net and vendor >= net then
                    out.vendor = out.vendor + 1      -- the vendor pays more than the AH: not an AH sale
                elseif not price then
                    out.noData = out.noData + 1      -- history, but no price from the last few hours: scan first
                elseif net * have >= MIN_VALUE then
                    e.total = net * have
                    local plan = ns.SellPlan(a, 0)
                    local t = a.trend
                    local profit = not last or net > last.unit
                    -- Now: above usual / nobody selling / usually its best hour; the market falling (later only pays
                    -- less); or this is the best slot of the week.
                    if a.action == "sell" and a.signal ~= "rising" then
                        e.why, e.color = a.short or (a.unlisted and "no competition") or "above usual", "|cff40ff40"
                        e.tip[#e.tip + 1] = ("Sell now: %s."):format(a.reason)
                        if a.evidence then e.tip[#e.tip + 1] = a.evidence:gsub("^%l", string.upper) .. "." end
                    elseif a.action == "sell" then
                        e.why, e.color = a.short, "|cffffd040"
                        e.tip[#e.tip + 1] = ("Sell now: %s. %s."):format(a.reason, a.evidence:gsub("^%l", string.upper))
                    elseif t and t.state == "falling" and (a.dev or 0) > -0.05 then
                        e.why, e.color = ("falling %d%%/wk"):format(math.floor(-t.perWeek * 100 + 0.5)), "|cffff9040"
                        e.tip[#e.tip + 1] = ("Sell soon: the market is falling %d%% a week, so later will likely pay less."):format(
                            math.floor(-t.perWeek * 100 + 0.5))
                    elseif plan and (plan.hours == 0 or price >= plan.price * 0.98) then
                        e.why, e.color = "best this week", "|cff40ff40"
                        e.tip[#e.tip + 1] = "No time in the next week is expected to pay more than now."
                    end
                    if e.why and not profit then
                        -- Selling now would lose money on what you paid: wait for a slot that doesn't, if any.
                        e.tip[#e.tip + 1] = ("But you paid %s each: selling now loses %s each."):format(ns.Money(last.unit),
                            ns.Money(last.unit - net))
                        e.why = nil
                    end
                    if e.why then
                        out.now[#out.now + 1] = e
                    elseif plan and ns.AfterCut(plan.price) >= net * (1 + LATER_GAIN) and (profit or ns.AfterCut(plan.price) > last.unit) then
                        e.plan = plan
                        e.why = "sell " .. ns.CellLabel(plan.cell)
                        e.tip[#e.tip + 1] = ("Best time: %s, %s, around %s each (%s vs now): %s more for your %d after the AH cut."):format(
                            ns.CellLabel(plan.cell, true), ns.InText(plan.hours), ns.Money(plan.price),
                            ns.Pct(plan.price / price - 1, false), ns.Money((ns.AfterCut(plan.price) - net) * have), have)
                        out.later[#out.later + 1] = e
                    end
                end
            end
        end
    end
    table.sort(out.now, function(x, y) return x.total > y.total end)
    table.sort(out.later, function(x, y)
        if x.plan.hours ~= y.plan.hours then return x.plan.hours < y.plan.hours end
        return x.total > y.total
    end)
    cache, cacheKey = out, key
    return out
end

-- Chat: what to sell now, and when for the rest. quiet = say nothing when there's nothing to sell.
function ns.PrintSell(quiet)
    local list = ns.SellList()
    if #list.now == 0 and #list.later == 0 then
        if not quiet then ns.Print("Nothing in your bags or bank is worth selling on the AH right now%s.",
            list.noData > 0 and (" (%d items have no recent price: scan at the AH)"):format(list.noData) or "") end
        return
    end
    if #list.now > 0 then
        ns.Print("|cff40ff40Time to sell (yours):|r")
        for i = 1, math.min(8, #list.now) do
            local e = list.now[i]
            print(("  %s x%d at %s - %s, about %s after the AH cut"):format(ns.ItemLink(e.itemID), e.have, ns.Money(e.price), e.why,
                ns.Money(e.total)))
        end
    end
    if #list.later > 0 and not quiet then
        ns.Print("|cff80c0ffSell later (yours):|r")
        for i = 1, math.min(8, #list.later) do
            local e = list.later[i]
            print(("  %s x%d: %s (%s), around %s each"):format(ns.ItemLink(e.itemID), e.have, ns.CellLabel(e.plan.cell, true),
                ns.InText(e.plan.hours), ns.Money(e.plan.price)))
        end
    end
end

-- "20 (12 in the bank)"
function ns.HaveText(e)
    if e.bank > 0 and e.bags > 0 then return ("%d (%d in the bank)"):format(e.have, e.bank) end
    if e.bank > 0 then return ("%d, in the bank"):format(e.have) end
    return tostring(e.have)
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local function Changed()
    ns.Fire("INVENTORY")
    if ns.Refresh then ns.Refresh() end
end

ns.Listen("LOGIN", function() ReadBags() end)
ns.On("BAG_UPDATE_DELAYED", function()
    ns.Debounce("bags", 0.5, function()
        ReadBags()
        if bankOpen then ReadBank() end
        Changed()
    end)
end)
ns.On("BANKFRAME_OPENED", function()
    bankOpen = true
    ns.After(0.3, "BankRead", function() ReadBank(); Changed() end)
end)
ns.On("BANKFRAME_CLOSED", function() bankOpen = false end)
ns.On("PLAYERBANKSLOTS_CHANGED", function()
    if bankOpen then ns.Debounce("bank", 0.5, function() ReadBank(); Changed() end) end
end)

-- At the AH: one chat line when something you carry is worth selling now.
local toldThisVisit = false
ns.On("AUCTION_HOUSE_SHOW", function() toldThisVisit = false; ns.After(3, "SellReminder", ns.SellReminder) end)
ns.Listen("STATE", function()
    if not toldThisVisit and ns.ahOpen and not ns.IsScanning() then ns.After(1, "SellReminder", ns.SellReminder) end
end)
function ns.SellReminder()
    if toldThisVisit or not ns.db.settings.sellReminder then return end
    local list = ns.SellList().now
    if #list == 0 then return end
    toldThisVisit = true
    local names = {}
    for i = 1, math.min(4, #list) do names[i] = ("%s x%d"):format(ns.ItemLink(list[i].itemID), list[i].have) end
    ns.Print("Time to sell %d item%s you have: %s%s. See /tides now.", #list, #list == 1 and "" or "s",
        table.concat(names, ", "), #list > 4 and (" +" .. (#list - 4)) or "")
end
