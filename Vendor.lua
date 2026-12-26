local _, ns = ...
local log = ns.Logger("Vendor")

local function ScanMerchant()
    local prices, changed = ns.db.vendorPrices, 0
    local count = GetMerchantNumItems() or 0
    for i = 1, count do
        local itemID = GetMerchantItemID(i)
        local info = itemID and C_MerchantFrame.GetItemInfo(i)
        -- numAvailable is -1 for unlimited stock. Limited stock can't be counted on for a craft's cost.
        if info and info.price and info.price > 0 and not info.hasExtendedCost and (info.numAvailable or -1) < 0 then
            local unit = info.price / math.max(info.stackCount or 1, 1)
            if not prices[itemID] or unit < prices[itemID] then
                log.debug("Vendor price of %s: %.2fc each", ns.ItemLabel(itemID), unit)
                prices[itemID] = unit
                changed = changed + 1
            end
        end
    end
    log.info("Vendor scan: %d items, %d new or lower prices, %d known", count, changed, ns.CountKeys(prices))
    if changed > 0 then ns.Fire("DATA") end
end

-- What a vendor with unlimited stock asks for one, or nil if you haven't visited one that sells it.
function ns.VendorBuyPrice(itemID)
    local own = ns.db.vendorPrices[itemID]
    -- Optional: also use what VendorPrinter recorded, if it happens to be installed.
    local vp = _G.VendorPrinterDB
    local theirs = type(vp) == "table" and type(vp.vendorUnlimited) == "table" and vp.vendorUnlimited[itemID] or nil
    if own and theirs then return math.min(own, theirs) end
    return own or theirs
end

ns.On("MERCHANT_SHOW", function() ns.Debounce("merchant", 0.2, ScanMerchant) end)
ns.On("MERCHANT_UPDATE", function() ns.Debounce("merchant", 0.2, ScanMerchant) end)
