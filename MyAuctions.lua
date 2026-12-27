-- MyAuctions: while the AH's Auctions tab is open, two lines under the AH window add up your auctions:
--   On the way: what your sold auctions bring (after the AH cut), money that's coming by mail.
--   Still up:   what everything still listed is worth at its buyout, and after the cut if it all sells.
--
-- On WoW Forever an owned auction's buyoutAmount (the Buyout column) is already the whole auction's price, not per
-- item, so nothing is multiplied by the quantity. Sold rows count at what they sold for; bid-only auctions at their bid.
local _, ns = ...
local log = ns.Logger("MyAuctions")
local L = ns.L

local LINE_GAP = 14

local driver, wayText, upText

local function IsSold(a) return a.status == (Enum and Enum.AuctionStatus and Enum.AuctionStatus.Sold or 1) end

-- Two lines left under the window: beside the addon buttons if they fit, else below them.
local function Place()
    local width = math.max(wayText:IsShown() and wayText:GetStringWidth() or 0, upText:IsShown() and upText:GetStringWidth() or 0)
    local fits = width + (AHButtonRow and AHButtonRow.Width() or 0) + 16 <= AuctionHouseFrame:GetWidth()
    local y = fits and -6 or -30
    local first, second = wayText, upText
    if not wayText:IsShown() then first, second = upText, wayText end
    first:ClearAllPoints()
    first:SetPoint("TOPLEFT", AuctionHouseFrame, "BOTTOMLEFT", 6, y)
    second:ClearAllPoints()
    second:SetPoint("TOPLEFT", AuctionHouseFrame, "BOTTOMLEFT", 6, y - LINE_GAP)
end

local function Update()
    if not (wayText and C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetOwnedAuctionInfo) then return end
    local up, upValue, upBidOnly, sold, soldValue = 0, 0, 0, 0, 0
    for i = 1, C_AuctionHouse.GetNumOwnedAuctions() do
        local a = C_AuctionHouse.GetOwnedAuctionInfo(i)
        if a then
            local value = a.buyoutAmount or a.bidAmount or 0
            if IsSold(a) then
                sold, soldValue = sold + 1, soldValue + value
            else
                up, upValue = up + 1, upValue + value
                if not a.buyoutAmount then upBidOnly = upBidOnly + 1 end
            end
            if i == 1 then
                log.debug("Owned auction 1: item %s, quantity %s, buyout %s, bid %s, %s", tostring(a.itemKey and a.itemKey.itemID),
                    tostring(a.quantity), tostring(a.buyoutAmount), tostring(a.bidAmount), IsSold(a) and "sold" or "up")
            end
        end
    end
    if sold > 0 then
        wayText:SetText((L["On the way: |cffffffff%s|r  |cff888888(%d sold for %s, after the AH cut)|r"])
            :format(ns.Money(ns.AfterCut(soldValue)), sold, ns.Money(soldValue)))
    end
    wayText:SetShown(sold > 0)
    if up > 0 then
        local text = (up == 1 and L["Still up: |cffffffff%s|r  |cff888888(%d auction, %s after the AH cut if it sells)|r"]
            or L["Still up: |cffffffff%s|r  |cff888888(%d auctions, %s after the AH cut if all sell)|r"]):format(ns.Money(upValue), up, ns.Money(ns.AfterCut(upValue)))
        if upBidOnly > 0 then text = text .. (L["  |cff888888%d bid only, counted at the bid|r"]):format(upBidOnly) end
        upText:SetText(text)
    end
    upText:SetShown(up > 0)
    Place()
    log.debug("Auctions: %d up worth %d (%d bid only), %d sold worth %d", up, upValue, upBidOnly, sold, soldValue)
end

local function Setup(retry)
    if driver then return end
    local frame = AuctionHouseFrame and AuctionHouseFrame.AuctionsFrame
    if not frame then
        -- Blizzard_AuctionHouseUI loads when the AH first opens, maybe after this handler ran.
        if retry then log.warn("AuctionHouseFrame.AuctionsFrame not found: no auction totals under the AH")
        else ns.After(0.5, "MyAuctionsSetup", function() Setup(true) end) end
        return
    end
    -- A child of the Auctions tab: its lines only show while that tab is open.
    driver = CreateFrame("Frame", nil, frame)
    driver:SetSize(1, 1)
    driver:SetPoint("TOPLEFT")
    wayText = driver:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    wayText:SetJustifyH("LEFT")
    upText = driver:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    upText:SetJustifyH("LEFT")
    wayText:Hide()
    upText:Hide()
    driver:SetScript("OnShow", function()
        log.debug("Auctions tab shown")
        ns.SafeCall("AuctionsTotal", Update)
    end)
    driver:RegisterEvent("OWNED_AUCTIONS_UPDATED")
    driver:SetScript("OnEvent", function() ns.SafeCall("AuctionsTotal", Update) end)
    log.info("Auction totals ready")
end

ns.On("AUCTION_HOUSE_SHOW", function() ns.SafeCall("MyAuctionsSetup", Setup, false) end)
