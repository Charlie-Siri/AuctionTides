-- Core: namespace, saved variables, event dispatch, shared helpers, slash commands.
local addonName, ns = ...
local L = ns.L

ns.name = addonName
local log = ns.Logger("Core")

local DB_DEFAULTS = {
    version = 1,
    realms = {},        -- [realm-faction] = { series = { [itemID] = encoded samples }, scans = { {t, kind, items}, ... } }
    tracked = {},       -- [itemID] = { craft = time(), reagent = time() }: last time any character's recipes used it
    watch = {},         -- [itemID] = true: added by hand with /tides watch
    vendorPrices = {},  -- [itemID] = lowest price for one at a vendor with unlimited stock (Vendor.lua)
    ignore = {},        -- [itemID] = true: never recorded or shown
    herbBased = {},     -- [itemID] = true: crafts that use herbs, directly or through another craft (MarketShift.lua)
    fullRequested = 0,  -- time() of the last full AH scan seen (ours or another addon's): 15 min server throttle
    settings = {
        scanOnOpen = "ask",    -- when the AH opens: "ask" (prompt: full / quick / not now), "auto" (scan right away), "off"
        autoScan = true,       -- auto mode: quick scan of tracked items if the newest scan is over 45 minutes old
        autoFull = true,       -- auto mode: full scan if it's off cooldown and no other addon started one
        retentionDays = 120,   -- samples older than this are dropped
        ignoreOldHerbPrices = true, -- leave out herb-based items' prices from before the herb change of 18 Dec 2026
        buyThreshold = 0.07,   -- "buy now" when the price is at least this far below typical
        sellThreshold = 0.07,  -- "sell now" when at least this far above typical
        includeUnlearned = false, -- also track crafts of recipes the character hasn't learned yet
        tooltip = true,
        depositTip = true,     -- a line on item tooltips with the AH deposit (12h / 24h / 48h)
        ahPrice = true,        -- Auctions tab: the Bid column shows the AH's cheapest price for each of your auctions
        autoOpen = false,      -- open the window on the Now tab when the AH opens (and close it with the AH); else the button under the AH
        progressChat = "milestones",
        tab = "now",
        detailView = "chart",  -- item detail: "chart" (price, trend) or "pattern" (day x time heatmap)
        allChars = false,      -- lists show every tracked item, not just this character's
        sellReminder = true,   -- at the AH, say in chat when something in your bags or bank is worth selling now
        window = {},
        collapsed = {},        -- [tab:section] = true: list sections folded away (click a section header)
        sorts = {},            -- [tab] = { key = "col1".."col4", dir = "asc" | "desc" }: column sort inside each section
    },
}

local CHAR_DEFAULTS = {
    professions = {},   -- [professionName] = { scanned = time(), recipes = { [recipeID] = {...} } }
    -- bank = { at = time(), items = { [itemID] = count } }: tradable items seen at the last bank visit
}

local function ApplyDefaults(target, defaults)
    for k, v in pairs(defaults) do
        if target[k] == nil then
            if type(v) == "table" then
                target[k] = {}
                ApplyDefaults(target[k], v)
            else
                target[k] = v
            end
        elseif type(v) == "table" and type(target[k]) == "table" then
            ApplyDefaults(target[k], v)
        end
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local eventFrame = CreateFrame("Frame")
local handlers = {}
-- Events too frequent to log each time (their handlers log what matters).
local QUIET_EVENTS = {
    GET_ITEM_INFO_RECEIVED = true,
    COMMODITY_SEARCH_RESULTS_UPDATED = true,
    ITEM_SEARCH_RESULTS_UPDATED = true,
    AUCTION_HOUSE_BROWSE_RESULTS_UPDATED = true,
    AUCTION_HOUSE_BROWSE_RESULTS_ADDED = true,
    REPLICATE_ITEM_LIST_UPDATE = true,
    TRADE_SKILL_LIST_UPDATE = true,
}

-- Register a handler. Unknown events (API differences between clients) are logged and skipped instead of erroring.
function ns.On(event, fn)
    if not handlers[event] then
        local ok, err = pcall(eventFrame.RegisterEvent, eventFrame, event)
        if not ok then
            log.warn("Event %s not available on this client, handler skipped: %s", event, err)
            return false
        end
        handlers[event] = {}
    end
    table.insert(handlers[event], fn)
    return true
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
    local list = handlers[event]
    if not list then return end
    if not QUIET_EVENTS[event] then
        log.debug("Event %s (%s, %s)", event, tostring((...)), tostring((select(2, ...))))
    end
    for i = 1, #list do
        ns.SafeCall("Event:" .. event, list[i], event, ...)
    end
end)

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------
local function StripColors(text)
    return (text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))
end

-- Chat message for the user; also recorded in the log.
function ns.Print(msg, ...)
    if select("#", ...) > 0 then msg = msg:format(...) end
    print("|cff4fc3f7Auction Tides|r: " .. msg)
    log.info("Chat: %s", StripColors(msg))
end

local timers = {}
-- Run fn once after `delay` seconds of quiet; repeated calls restart the wait.
function ns.Debounce(key, delay, fn)
    if timers[key] then timers[key]:Cancel() end
    timers[key] = C_Timer.NewTimer(delay, function()
        timers[key] = nil
        ns.SafeCall("Debounce:" .. key, fn)
    end)
end

-- C_Timer.After with errors logged.
function ns.After(delay, label, fn)
    C_Timer.After(delay, function() ns.SafeCall(label, fn) end)
end

local GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local GetItemInfoInstant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
local RequestItem = C_Item and C_Item.RequestLoadItemDataByID
local requested = {}

local function Request(itemID)
    if not requested[itemID] then
        requested[itemID] = true
        log.debug("Item %d not cached, requesting item data", itemID)
    end
    if RequestItem then RequestItem(itemID) end
end

function ns.ItemName(itemID)
    local name = GetItemInfo(itemID)
    if not name then Request(itemID) end
    return name
end

-- Colored item link (or a placeholder while loading).
function ns.ItemLink(itemID)
    local name, link = GetItemInfo(itemID)
    if not name then
        Request(itemID)
        return L["|cff888888item "] .. itemID .. "|r"
    end
    return link or name
end

function ns.ItemIcon(itemID)
    if C_Item and C_Item.GetItemIconByID then return C_Item.GetItemIconByID(itemID) end
    return select(5, GetItemInfoInstant(itemID))
end

function ns.ItemStack(itemID)
    local stack = select(8, GetItemInfo(itemID))
    return stack or 1
end

-- classID, subclassID without waiting for the item cache.
function ns.ItemClass(itemID)
    if not GetItemInfoInstant then return nil end
    local _, _, _, _, _, classID, subclassID = GetItemInfoInstant(itemID)
    return classID, subclassID
end

function ns.ItemLabel(itemID)
    local name = GetItemInfo(itemID)
    return name and ("%d (%s)"):format(itemID, name) or tostring(itemID)
end

function ns.Money(copper)
    if copper == nil then return "|cff888888?|r" end
    local negative = copper < 0
    copper = math.floor(math.abs(copper) + 0.5)
    local text
    if GetMoneyString then
        text = GetMoneyString(copper, true)
    else
        text = ("%dg %ds %dc"):format(math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100)
    end
    if negative then text = "|cffff5050-" .. text .. "|r" end
    return text
end

-- "+12%" colored: for buying, negative is good (green); for selling, positive is good.
function ns.Pct(value, goodWhenNegative)
    if value == nil then return "|cff888888-|r" end
    local text = ("%+.0f%%"):format(value * 100)
    if math.abs(value) < 0.005 then return text end
    local good = (value < 0) == (goodWhenNegative and true or false)
    return (good and "|cff40ff40" or "|cffff6060") .. text .. "|r"
end

function ns.CountKeys(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

-- Simple internal message bus: ns.Listen("DATA", fn); ns.Fire("DATA")
local listeners = {}
function ns.Listen(message, fn)
    listeners[message] = listeners[message] or {}
    table.insert(listeners[message], fn)
end
function ns.Fire(message, ...)
    for _, fn in ipairs(listeners[message] or {}) do ns.SafeCall("Message:" .. message, fn, ...) end
end

-- AH data differs per realm and faction.
function ns.RealmKey()
    return ("%s-%s"):format(GetRealmName() or "?", UnitFactionGroup("player") or "?")
end

function ns.Realm()
    local key = ns.RealmKey()
    local realm = ns.db.realms[key]
    if not realm then
        realm = { series = {}, scans = {} }
        ns.db.realms[key] = realm
        log.info("New realm/faction data set: %s", key)
    end
    return realm
end

---------------------------------------------------------------------------
-- Init
---------------------------------------------------------------------------
local function AddonVersion()
    local getMeta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
    return getMeta and getMeta(addonName, "Version") or "?"
end

ns.On("ADDON_LOADED", function(_, loaded)
    if loaded ~= addonName then return end
    ns.InitLog()
    AuctionTidesDB = AuctionTidesDB or {}
    AuctionTidesCharDB = AuctionTidesCharDB or {}
    -- 0.5.0: scans on opening the AH ask first. Someone who had turned both auto scans off keeps them off.
    local old = AuctionTidesDB.settings
    if old and old.scanOnOpen == nil and old.autoScan == false and old.autoFull == false then old.scanOnOpen = L["off"] end
    -- 0.8.0: the window no longer opens with the AH (a button under it does that); turned off once for everyone.
    if old and not AuctionTidesDB.autoOpenOff then old.autoOpen = false end
    AuctionTidesDB.autoOpenOff = true
    ApplyDefaults(AuctionTidesDB, DB_DEFAULTS)
    ApplyDefaults(AuctionTidesCharDB, CHAR_DEFAULTS)
    ns.db = AuctionTidesDB
    ns.char = AuctionTidesCharDB

    local version, build, _, interface = GetBuildInfo()
    log.info("==================== session start ====================")
    log.info("AuctionTides %s | client %s build %s interface %s | character %s",
        AddonVersion(), tostring(version), tostring(build), tostring(interface), tostring(UnitName("player")))
    local s = ns.db.settings
    log.info("Settings: scanOnOpen=%s autoScan=%s autoFull=%s retention=%sd buy=%.2f sell=%.2f unlearned=%s tooltip=%s tab=%s allChars=%s",
        tostring(s.scanOnOpen), tostring(s.autoScan), tostring(s.autoFull), tostring(s.retentionDays), s.buyThreshold, s.sellThreshold,
        tostring(s.includeUnlearned), tostring(s.tooltip), tostring(s.tab), tostring(s.allChars))
end)

ns.On("PLAYER_LOGIN", function()
    local realm = ns.Realm()
    local recipes = 0
    for _, prof in pairs(ns.char.professions) do recipes = recipes + ns.CountKeys(prof.recipes) end
    local last = realm.scans[#realm.scans]
    log.info("Loaded data for %s: %d items with history, %d scans recorded (last %s), %d tracked items, %d recipes in %d professions",
        ns.RealmKey(), ns.CountKeys(realm.series), #realm.scans,
        last and date("%Y-%m-%d %H:%M", last[1]) or "never", ns.CountKeys(ns.db.tracked), recipes,
        ns.CountKeys(ns.char.professions))
    ns.Fire("LOGIN")
end)

-- Item data arrives asynchronously; refresh once a burst of loads settles.
ns.On("GET_ITEM_INFO_RECEIVED", function()
    ns.Debounce("itemInfo", 0.3, function() ns.Fire("ITEMS") end)
end)

---------------------------------------------------------------------------
-- Debug: which APIs this client has
---------------------------------------------------------------------------
local API_CHECKS = {
    "C_TradeSkillUI.GetAllRecipeIDs", "C_TradeSkillUI.GetRecipeInfo", "C_TradeSkillUI.GetRecipeSchematic",
    "C_TradeSkillUI.GetBaseProfessionInfo", "C_TradeSkillUI.IsTradeSkillReady",
    "C_AuctionHouse.ReplicateItems", "C_AuctionHouse.GetNumReplicateItems", "C_AuctionHouse.GetReplicateItemInfo",
    "C_AuctionHouse.MakeItemKey", "C_AuctionHouse.IsThrottledMessageSystemReady",
    "C_AuctionHouse.SearchForItemKeys", "C_AuctionHouse.GetBrowseResults", "C_AuctionHouse.HasFullBrowseResults",
    "C_AuctionHouse.RequestMoreBrowseResults",
    "C_Item.GetItemInfo|GetItemInfo", "C_Item.GetItemInfoInstant|GetItemInfoInstant", "C_Item.RequestLoadItemDataByID",
    "GetMoneyString", "TooltipDataProcessor.AddTooltipPostCall|GameTooltip.HookScript",
}

local function Resolve(path)
    local value = _G
    for part in path:gmatch("[^%.]+") do
        if type(value) ~= "table" then return nil end
        value = value[part]
    end
    return value
end

function ns.PrintDebug()
    local version, build, _, interface = GetBuildInfo()
    ns.Print(L["Client %s (build %s), interface %s."], tostring(version), tostring(build), tostring(interface))
    local missing = {}
    for _, check in ipairs(API_CHECKS) do
        local found = false
        for path in check:gmatch("[^|]+") do
            if type(Resolve(path)) == "function" then found = true break end
        end
        if not found then missing[#missing + 1] = check end
    end
    if #missing == 0 then
        ns.Print(L["All %d APIs used by the addon are present."], #API_CHECKS)
    else
        ns.Print(L["Missing APIs: %s"], table.concat(missing, ", "))
    end
    ns.PrintStats()
    local lines, level = ns.LogStats()
    ns.Print(L["Log: %d lines, level %s. /reload saves it to disk."], lines, level)
end

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
local function Toggle(key, label, value)
    local s = ns.db.settings
    if value == "on" then s[key] = true elseif value == "off" then s[key] = false else s[key] = not s[key] end
    ns.Print("%s: %s.", label, s[key] and L["on"] or L["off"])
    ns.Fire("SETTINGS")
end

local function ItemFromArgs(rest)
    local id = tonumber(rest:match("item:(%d+)") or rest:match("^(%d+)$"))
    return id
end

local PROGRESS_NAMES = { milestones = L["every 10%"], all = L["every item"], off = L["off"] }

SLASH_AUCTIONTIDES1 = "/tides"
SLASH_AUCTIONTIDES2 = "/auctiontides"
SlashCmdList.AUCTIONTIDES = function(input)
    local raw = strtrim(input or "")
    local cmd, rest = raw:match("^(%S*)%s*(.-)$")
    cmd = (cmd or ""):lower()
    log.info("Slash command: /tides %s", raw)
    if cmd == "log" then
        ns.LogCommand(rest:lower())
    elseif cmd == "" then
        ns.ToggleWindow()
    elseif cmd == "now" or cmd == "reagents" or cmd == "crafts" then
        ns.ShowTab(cmd)
    elseif cmd == "scan" then
        ns.StartQuickScan(true)
    elseif cmd == "auctions" or cmd == "mine" then
        ns.StartAuctionsScan(true)
    elseif cmd == "full" then
        ns.StartFullScan(true)
    elseif cmd == "best" then
        ns.PrintBest()
    elseif cmd == "item" then
        local id = ItemFromArgs(rest)
        if id then ns.PrintItem(id) else ns.Print(L["Usage: /tides item <item link or ID>"]) end
    elseif cmd == "watch" or cmd == "unwatch" or cmd == "ignore" or cmd == "unignore" then
        local id = ItemFromArgs(rest)
        if not id then return ns.Print(L["Usage: /tides %s <item link or ID>"], cmd) end
        local list = (cmd == "watch" or cmd == "unwatch") and ns.db.watch or ns.db.ignore
        list[id] = (cmd == "watch" or cmd == "ignore") or nil
        ns.Print(({ watch = L["%s is now watched."], unwatch = L["%s is no longer watched."],
            ignore = L["%s is now ignored."], unignore = L["%s is no longer ignored."] })[cmd], ns.ItemLink(id))
        ns.InvalidateWatch()
        ns.Fire("DATA")
    elseif cmd == "onopen" then
        local mode = rest:lower()
        if mode == "ask" or mode == "auto" or mode == "off" then
            ns.db.settings.scanOnOpen = mode
            log.info("scanOnOpen set to %s", mode)
        end
        ns.Print(L["When the AH opens: %s. Change: /tides onopen ask|auto|off."], ({
            ask = L["ask whether to scan"], auto = L["scan right away"], off = L["don't scan"] })[ns.db.settings.scanOnOpen] or "?")
    elseif cmd == "autoscan" then
        Toggle("autoScan", L["Auto mode: quick scan when the AH opens"], rest:lower())
    elseif cmd == "autofull" then
        Toggle("autoFull", L["Auto mode: full scan when the AH opens (if off cooldown)"], rest:lower())
    elseif cmd == "unlearned" then
        Toggle("includeUnlearned", L["Track crafts of unlearned recipes"], rest:lower())
        ns.InvalidateWatch()
        ns.Fire("DATA")
    elseif cmd == "tooltip" then
        Toggle("tooltip", L["Tooltip timing lines"], rest:lower())
    elseif cmd == "ahprice" then
        Toggle("ahPrice", L["AH price in the Auctions tab's Bid column"], rest:lower())
    elseif cmd == "deposit" or cmd == "deposits" then
        if rest ~= "" then Toggle("depositTip", L["Deposit line on tooltips"], rest:lower()) else ns.PrintDeposits() end
    elseif cmd == "autoopen" then
        Toggle("autoOpen", L["Open the window with the AH"], rest:lower())
    elseif cmd == "sellreminder" or cmd == "remind" then
        Toggle("sellReminder", L["At the AH, say what you have that's worth selling now"], rest:lower())
    elseif cmd == "sell" then
        ns.PrintSell()
    elseif cmd == "threshold" then
        local buy, sell = rest:match("^(%d+)%s*(%d*)$")
        local s = ns.db.settings
        if tonumber(buy) then
            s.buyThreshold = tonumber(buy) / 100
            s.sellThreshold = (tonumber(sell) or tonumber(buy)) / 100
            ns.Fire("DATA")
        end
        ns.Print(L["Buy when %d%% below typical, sell when %d%% above. Change: /tides threshold <buy%%> [sell%%]."],
            math.floor(s.buyThreshold * 100 + 0.5), math.floor(s.sellThreshold * 100 + 0.5))
    elseif cmd == "retention" then
        local days = tonumber(rest)
        if days and days >= 14 then
            ns.db.settings.retentionDays = math.floor(days)
            ns.Print(L["Keeping %d days of history."], ns.db.settings.retentionDays)
        else
            ns.Print(L["Keeping %d days of history. Change: /tides retention <days, at least 14>."], ns.db.settings.retentionDays)
        end
    elseif cmd == "progress" then
        local mode = rest:lower()
        if mode == "milestones" or mode == "all" or mode == "off" then
            ns.db.settings.progressChat = mode
            ns.Print(L["Chat progress: %s."], PROGRESS_NAMES[mode])
        else
            ns.Print(L["Chat progress is %s. Use /tides progress milestones|all|off (the on-screen bar always shows)."],
                PROGRESS_NAMES[ns.db.settings.progressChat] or "?")
        end
    elseif cmd == "shift" then
        local mode = rest:lower()
        if mode == "on" or mode == "off" then ns.SetShift(mode == "on") end
        ns.PrintShift()
    elseif cmd == "stats" then
        ns.PrintStats()
    elseif cmd == "debug" then
        ns.PrintDebug()
    elseif cmd == "reset" then
        if rest:lower() ~= "confirm" then
            return ns.Print(L["This deletes all price history for %s. Type /tides reset confirm."], ns.RealmKey())
        end
        ns.ResetHistory()
        ns.Print(L["Price history for %s deleted."], ns.RealmKey())
        ns.Fire("DATA")
    elseif cmd == "forget" then
        wipe(ns.char.professions)
        ns.InvalidateWatch()
        ns.Print(L["Recipe data for this character cleared. Open your profession windows to read them again."])
        ns.Fire("DATA")
    else
        ns.Print(L["Commands:"])
        print(L["  /tides - open or close the window (/tides now | reagents | crafts opens a tab)"])
        print(L["  /tides best - what to buy and sell right now, in chat"])
        print(L["  /tides sell - what in your bags and bank to sell now, or when"])
        print(L["  /tides item <link> - an item's best times to buy and sell"])
        print(L["  /tides scan - quick scan of tracked items (AH open, no cooldown)"])
        print(L["  /tides auctions - live search of each item you have up: who undercuts you (AH open)"])
        print(L["  /tides full - full AH scan (AH open, once per 15 min)"])
        print(L["  /tides watch|unwatch <link> - track any item by hand; /tides ignore|unignore <link>"])
        print(L["  /tides onopen ask|auto|off - when the AH opens: ask whether to scan (default), scan right away, or not"])
        print(L["  /tides autoscan | autofull [on|off] - which scans auto mode runs"])
        print(L["  /tides unlearned [on|off] - also track crafts of recipes you haven't learned"])
        print(L["  /tides threshold <buy%> [sell%] - how far from typical counts as a deal (default 7)"])
        print(L["  /tides retention <days> - how much history to keep (default 120)"])
        print(L["  /tides shift [on|off] - ignore herb-based items' prices from before the herb change of 18 Dec (default on)"])
        print(L["  /tides autoopen [on|off] - open the window with the AH"])
        print(L["  /tides remind [on|off] - at the AH, say in chat what you have that's worth selling now"])
        print("  /tides tooltip [on|off], /tides progress <milestones|all|off>")
        print(L["  /tides deposit [on|off] - the AH deposit line on tooltips, and the rates it uses"])
        print(L["  /tides ahprice [on|off] - the Auctions tab's Bid column shows the AH price of your auctions (undercut or not)"])
        print("  /tides stats, /tides debug, /tides reset confirm, /tides forget")
        print("  /tides log [n], /tides log level <debug|info|warn|error>, /tides log echo [on|off], /tides log clear")
    end
end
