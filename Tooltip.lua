-- Tooltip: two lines on item tooltips with the item's usual price and best times to buy and sell.
local _, ns = ...
local log = ns.Logger("Tooltip")

local function AddLines(tooltip, itemID)
    if not (ns.db and ns.db.settings.tooltip and itemID) then return end
    local a = ns.Advice(itemID)
    if not a or not a.r.typical then
        local bought = ns.PurchaseText and ns.PurchaseText(itemID)
        if bought then tooltip:AddLine("|cff4fc3f7Auction Tides|r " .. bought, 0.5, 0.75, 1) end
        return
    end
    local head = ("Typical %s"):format(ns.Money(a.r.typical))
    if a.price then head = head .. ("  ·  now %s"):format(ns.Pct(a.dev, true)) end
    if a.action then head = head .. ("  |cffffffff%s|r"):format(a.action:upper()) end
    if a.short then head = head .. ("  (%s)"):format(a.short) end
    tooltip:AddLine("|cff4fc3f7Auction Tides|r " .. head, 1, 1, 1)
    local bought = ns.PurchaseText(itemID)
    if bought then
        local last = ns.LastPurchase(itemID)
        tooltip:AddLine("  " .. bought, 0.5, 0.75, 1)
        if a.price then
            tooltip:AddLine(("  Selling now: %s each after the AH cut"):format(ns.Money(ns.AfterCut(a.price) - last.unit)), 0.5, 0.75, 1)
        end
    end
    if a.buyCell then
        tooltip:AddLine(("  Cheapest %s %s  ·  priciest %s %s%s"):format(ns.CellLabel(a.buyCell), ns.Pct(a.buyPct, true),
            ns.CellLabel(a.sellCell), ns.Pct(a.sellPct, false), a.confidence == "low" and " |cff888888(early)|r" or ""), 0.8, 0.8, 0.8)
    end
end

local function SafeAdd(tooltip, itemID)
    ns.SafeCall("Tooltip", AddLines, tooltip, itemID)
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
        if tooltip == GameTooltip or tooltip == ItemRefTooltip then SafeAdd(tooltip, data and data.id) end
    end)
    log.info("Tooltip hook installed (TooltipDataProcessor)")
elseif GameTooltip and GameTooltip.HookScript then
    local function OnSetItem(tooltip)
        local _, link = tooltip:GetItem()
        local id = link and tonumber(link:match("item:(%d+)"))
        SafeAdd(tooltip, id)
    end
    GameTooltip:HookScript("OnTooltipSetItem", OnSetItem)
    if ItemRefTooltip then ItemRefTooltip:HookScript("OnTooltipSetItem", OnSetItem) end
    log.info("Tooltip hook installed (OnTooltipSetItem)")
else
    log.warn("No tooltip hook available on this client")
end
