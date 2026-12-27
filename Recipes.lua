-- Recipes: reads the open profession window into per-character data, and registers the crafted items and
-- reagents in the account-wide tracked list (so an alt's crafts keep being recorded on any character).
local _, ns = ...
local log = ns.Logger("Recipes")
local L = ns.L

local BASIC = Enum and Enum.CraftingReagentType and Enum.CraftingReagentType.Basic

-- This scan reruns on every craft (TRADE_SKILL_LIST_UPDATE), so per-recipe lines are logged
-- only when something is new or changed, and skips only once per session.
local skipLogged = {}

local function CanScan()
    local T = C_TradeSkillUI
    if not (T and T.GetAllRecipeIDs and T.GetRecipeInfo and T.GetRecipeSchematic) then
        return false, "C_TradeSkillUI API missing"
    end
    -- Don't record someone else's profession (links, guild view, NPC crafting).
    if T.IsTradeSkillLinked and T.IsTradeSkillLinked() then return false, "linked profession (someone else's)" end
    if T.IsTradeSkillGuild and T.IsTradeSkillGuild() then return false, "guild profession view" end
    if T.IsNPCCrafting and T.IsNPCCrafting() then return false, "NPC crafting" end
    if T.IsTradeSkillReady and not T.IsTradeSkillReady() then return false, "profession data not ready yet" end
    return true
end

local function IsRequiredSlot(slot)
    if slot.required ~= nil then return slot.required end
    return BASIC == nil or slot.reagentType == BASIC
end

local function Skip(recipeID, name, reason)
    if not skipLogged[recipeID] then
        skipLogged[recipeID] = true
        log.debug("Recipe %d %q skipped: %s", recipeID, tostring(name), reason)
    end
    return nil
end

local function ReadRecipe(recipeID)
    local info = C_TradeSkillUI.GetRecipeInfo(recipeID)
    if not info then return Skip(recipeID, nil, "no recipe info") end
    if info.isRecraft then return Skip(recipeID, info.name, "recraft") end
    if info.isDummyRecipe then return Skip(recipeID, info.name, "dummy recipe") end

    local schematic = C_TradeSkillUI.GetRecipeSchematic(recipeID, false)
    if not schematic then return Skip(recipeID, info.name, "no schematic") end
    -- Enchants and other recipes without an item can't be sold on the AH.
    if not schematic.outputItemID then return Skip(recipeID, info.name, "no item output (enchant/other)") end

    local reagents = {}
    for _, slot in ipairs(schematic.reagentSlotSchematics or {}) do
        if IsRequiredSlot(slot) and (slot.quantityRequired or 0) > 0 then
            local ids = {}
            for _, reagent in ipairs(slot.reagents or {}) do
                if reagent.itemID then ids[#ids + 1] = reagent.itemID end
            end
            if #ids > 0 then reagents[#reagents + 1] = { ids = ids, qty = slot.quantityRequired } end
        end
    end

    local qmin = schematic.quantityMin or 1
    return {
        name = info.name,
        learned = info.learned and true or false,
        output = schematic.outputItemID,
        qmin = qmin,
        qmax = schematic.quantityMax or qmin,
        reagents = reagents,
    }
end

-- Record every craft and reagent of this character's recipes in the account-wide tracked list.
function ns.RegisterTracked()
    local now, crafts, reagents = time(), 0, 0
    local includeUnlearned = ns.db.settings.includeUnlearned
    for _, prof in pairs(ns.char.professions) do
        for _, recipe in pairs(prof.recipes) do
            if recipe.learned or includeUnlearned then
                local t = ns.db.tracked[recipe.output] or {}
                ns.db.tracked[recipe.output] = t
                t.craft = now
                crafts = crafts + 1
                for _, slot in ipairs(recipe.reagents) do
                    for _, id in ipairs(slot.ids) do
                        local r = ns.db.tracked[id] or {}
                        ns.db.tracked[id] = r
                        r.reagent = now
                        reagents = reagents + 1
                    end
                end
            end
        end
    end
    log.debug("Tracked list refreshed from %s's recipes: %d craft entries, %d reagent entries, %d tracked items total",
        tostring(UnitName("player")), crafts, reagents, ns.CountKeys(ns.db.tracked))
end

function ns.ScanRecipes()
    local ok, reason = CanScan()
    if not ok then
        log.debug("Recipe scan skipped: %s", reason)
        return
    end
    local profInfo = C_TradeSkillUI.GetBaseProfessionInfo and C_TradeSkillUI.GetBaseProfessionInfo()
    local profName = profInfo and profInfo.professionName
    if not profName or profName == "" then
        log.debug("Recipe scan skipped: no profession name (GetBaseProfessionInfo=%s)", tostring(profInfo))
        return
    end
    local ids = C_TradeSkillUI.GetAllRecipeIDs()
    if not ids or #ids == 0 then
        log.debug("Recipe scan skipped: %s has no recipe IDs yet", profName)
        return
    end

    -- Merge rather than replace: the window may only expose part of the list (filters).
    local prof = ns.char.professions[profName]
    if not prof then
        prof = { recipes = {} }
        ns.char.professions[profName] = prof
        log.info("New profession recorded: %s (skill %s/%s)", profName,
            tostring(profInfo.skillLevel), tostring(profInfo.maxSkillLevel))
    end
    local before, learnedBefore = 0, 0
    for _, recipe in pairs(prof.recipes) do
        before = before + 1
        if recipe.learned then learnedBefore = learnedBefore + 1 end
    end

    local read, added, newlyLearned = 0, 0, 0
    for _, recipeID in ipairs(ids) do
        local recipe = ReadRecipe(recipeID)
        if recipe then
            read = read + 1
            local old = prof.recipes[recipeID]
            if not old then
                added = added + 1
                log.debug("Recipe %d %q added: learned=%s output=%d x%d-%d, %d reagent slots", recipeID, recipe.name,
                    tostring(recipe.learned), recipe.output, recipe.qmin, recipe.qmax, #recipe.reagents)
            elseif recipe.learned and not old.learned then
                newlyLearned = newlyLearned + 1
                log.info("Recipe %d %q is now learned", recipeID, recipe.name)
            end
            prof.recipes[recipeID] = recipe
        end
    end
    prof.scanned = time()

    local count, learned = 0, 0
    for _, recipe in pairs(prof.recipes) do
        count = count + 1
        if recipe.learned then learned = learned + 1 end
    end
    local changed = count ~= before or learned ~= learnedBefore
    ns.Log(changed and "INFO" or "DEBUG", "Recipes",
        "Scan %s: %d recipe IDs, %d with item output, %d added, %d newly learned -> %d stored (%d learned)",
        profName, #ids, read, added, newlyLearned, count, learned)
    if changed then
        ns.RegisterTracked()
        ns.RefreshHerbBased()
        ns.InvalidateWatch()
        ns.Print(L["%s: %d recipes (%d learned). Their crafts and reagents are now tracked on the AH."], profName, count, learned)
        ns.Fire("DATA")
    end
end

local function QueueScan() ns.Debounce("recipes", 0.5, ns.ScanRecipes) end
ns.On("TRADE_SKILL_SHOW", QueueScan)
ns.On("TRADE_SKILL_LIST_UPDATE", QueueScan)
ns.On("TRADE_SKILL_DATA_SOURCE_CHANGED", QueueScan)
ns.Listen("LOGIN", function() ns.RegisterTracked() end)
