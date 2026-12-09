-- Professions: skill levels and known recipes for Discord's /crafter.
--
-- PS  full list of this character's professions: "Name^Rank^Max~..."
--     (sent when it changes)
-- PR  recipes newly seen in a profession window: p=<profession>, "id^Name~..."
--     (the first time a window opens, that's all of them)
-- Recipe ids are spell ids where the game gives one; otherwise the product's
-- item id + 10,000,000 so the two never clash.
-- Saved under PBGuildToolsDB.chars[charKey].professions / .recipes[profession][id].
local _, ns = ...

local ITEM_OFFSET = 10000000
local KNOWN = {
    Alchemy = true, Blacksmithing = true, Enchanting = true, Engineering = true, Herbalism = true,
    Leatherworking = true, Mining = true, Skinning = true, Tailoring = true, Jewelcrafting = true,
    Inscription = true, Cooking = true, ["First Aid"] = true, Fishing = true, Lockpicking = true,
}

local function Char() return ns.db.chars[ns.CharKey()] end

---------------------------------------------------------------------------
-- Skill levels
---------------------------------------------------------------------------
local function ReadSkills()
    local list = {}
    if GetNumSkillLines and GetSkillLineInfo then
        local header
        local profHeaders = { [TRADE_SKILLS or "Professions"] = true, [SECONDARY_SKILLS or "Secondary Skills"] = true,
                              Professions = true, ["Secondary Skills"] = true }
        for i = 1, (ns.Try(GetNumSkillLines) or 0) do
            local name, isHeader, _, rank, _, _, maxRank = ns.Try(GetSkillLineInfo, i)
            if isHeader then
                header = name
            elseif name and (KNOWN[name] or (header and profHeaders[header])) then
                list[#list + 1] = { name = name, rank = rank or 0, max = maxRank or 0 }
            end
        end
    elseif GetProfessions and GetProfessionInfo then
        for _, index in pairs({ ns.Try(GetProfessions) }) do
            if index then
                local name, _, rank, maxRank = ns.Try(GetProfessionInfo, index)
                if name then list[#list + 1] = { name = name, rank = rank or 0, max = maxRank or 0 } end
            end
        end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return list
end

local function SendSkills()
    local c = Char()
    if not c or not ns.db.settings.shareProfessions then return end
    local entries = {}
    for _, p in ipairs(ReadSkills()) do entries[#entries + 1] = ns.Pack(p.name, p.rank, p.max) end
    local text = table.concat(entries, "~")
    if text == c.professionsSent then return end     -- nothing changed
    c.professions = text
    c.professionsSent = text
    ns.EmitChunks("PS", nil, entries)
end

local skillsPending = false
local function ScheduleSkills()
    if skillsPending then return end
    skillsPending = true
    C_Timer.After(10, function()
        skillsPending = false
        SendSkills()
    end)
end

---------------------------------------------------------------------------
-- Recipes
---------------------------------------------------------------------------
local function IdFromLinks(recipeLink, itemLink)
    local id = recipeLink and (recipeLink:match("enchant:(%d+)") or recipeLink:match("spell:(%d+)"))
    if id then return tonumber(id) end
    id = itemLink and itemLink:match("item:(%d+)")
    if id then return tonumber(id) + ITEM_OFFSET end
    id = itemLink and (itemLink:match("enchant:(%d+)") or itemLink:match("spell:(%d+)"))
    return id and tonumber(id)
end

-- Returns profession name and { [id] = name } for the open trade skill window.
local function ReadTradeSkill()
    if C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs and C_TradeSkillUI.GetRecipeInfo then
        local info = C_TradeSkillUI.GetBaseProfessionInfo and ns.Try(C_TradeSkillUI.GetBaseProfessionInfo)
        local prof = info and (info.professionName or info.parentProfessionName)
        if not prof and C_TradeSkillUI.GetTradeSkillLine then prof = ns.Try(C_TradeSkillUI.GetTradeSkillLine) end
        local recipes = {}
        for _, id in ipairs(ns.Try(C_TradeSkillUI.GetAllRecipeIDs) or {}) do
            local r = ns.Try(C_TradeSkillUI.GetRecipeInfo, id)
            if r and r.learned ~= false and r.name then recipes[id] = r.name end
        end
        if prof and next(recipes) then return prof, recipes end
    end
    if GetTradeSkillLine and GetNumTradeSkills and GetTradeSkillInfo then
        local prof = ns.Try(GetTradeSkillLine)
        local recipes = {}
        -- Read only. Changing the window from addon code (the "Have
        -- Materials" filter, expanding headers) makes the game redraw its
        -- own frames inside our code, which taints them; the Professions
        -- book then errors ("secret number value ... tainted by PB Guild Tools").
        -- Hidden recipes are picked up the next time they're shown.
        local hidden = false
        local makeableBox = _G.TradeSkillFrameAvailableFilterCheckButton
        if makeableBox and makeableBox.GetChecked and makeableBox:GetChecked() then hidden = true end
        for i = 1, (ns.Try(GetNumTradeSkills) or 0) do
            local name, kind, _, expanded = ns.Try(GetTradeSkillInfo, i)
            if (kind == "header" or kind == "subheader") and expanded == false then hidden = true end
            if name and kind ~= "header" and kind ~= "subheader" then
                local id = IdFromLinks(GetTradeSkillRecipeLink and ns.Try(GetTradeSkillRecipeLink, i),
                    GetTradeSkillItemLink and ns.Try(GetTradeSkillItemLink, i))
                if id then recipes[id] = name end
            end
        end
        if prof and prof ~= "UNKNOWN" then return prof, recipes, hidden end
    end
end

-- "/pbgt professions scan" with a profession window open: what the game reports.
local function Diagnose()
    local function has(f) return f and "yes" or "no" end
    ns.Print("profession window diagnostics:")
    print("  C_TradeSkillUI:", has(C_TradeSkillUI),
        "GetAllRecipeIDs:", has(C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs),
        "classic GetNumTradeSkills:", has(GetNumTradeSkills), "GetCraftInfo:", has(GetCraftInfo))
    if C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs then
        local ids = ns.Try(C_TradeSkillUI.GetAllRecipeIDs) or {}
        local info = C_TradeSkillUI.GetBaseProfessionInfo and ns.Try(C_TradeSkillUI.GetBaseProfessionInfo)
        print("  modern: profession", info and (info.professionName or "?") or "?", "| recipe ids:", #ids)
        for n = 1, math.min(3, #ids) do
            local r = ns.Try(C_TradeSkillUI.GetRecipeInfo, ids[n])
            print("   ", ids[n], r and r.name or "?", "learned:", r and tostring(r.learned) or "?")
        end
    end
    if GetNumTradeSkills then
        local box = _G.TradeSkillFrameAvailableFilterCheckButton
        print("  classic: profession", tostring(ns.Try(GetTradeSkillLine)), "| rows:", tostring(ns.Try(GetNumTradeSkills)),
            "| have-materials filter:", box and box.GetChecked and tostring(box:GetChecked()) or "?")
        for i = 1, math.min(4, ns.Try(GetNumTradeSkills) or 0) do
            local name, kind, _, expanded = ns.Try(GetTradeSkillInfo, i)
            local link = GetTradeSkillRecipeLink and ns.Try(GetTradeSkillRecipeLink, i)
                or GetTradeSkillItemLink and ns.Try(GetTradeSkillItemLink, i)
            print("   ", i, tostring(name), tostring(kind), "expanded:", tostring(expanded),
                "link:", link and link:gsub("|", "||") or "none")
        end
    end
    local prof, recipes = ReadTradeSkill()
    local n = 0
    for _ in pairs(recipes or {}) do n = n + 1 end
    print("  PB Guild Tools reads:", tostring(prof), "with", n, "recipes")
end

-- Vanilla's separate "craft" window (Enchanting, Beast Training).
local function ReadCraft()
    if not (GetNumCrafts and GetCraftInfo) then return end
    local prof = GetCraftDisplaySkillLine and ns.Try(GetCraftDisplaySkillLine)
    if not prof and GetCraftName then prof = ns.Try(GetCraftName) end
    local recipes = {}
    for i = 1, (ns.Try(GetNumCrafts) or 0) do
        local name, _, kind = ns.Try(GetCraftInfo, i)
        if name and kind ~= "header" then
            local id = IdFromLinks(GetCraftRecipeLink and ns.Try(GetCraftRecipeLink, i),
                GetCraftItemLink and ns.Try(GetCraftItemLink, i))
            if id then recipes[id] = name end
        end
    end
    return prof, recipes
end

local function SendRecipes(prof, recipes)
    local c = Char()
    if not c or not prof or not recipes or not ns.db.settings.shareProfessions then return end
    c.recipes = c.recipes or {}
    local known = c.recipes[prof] or {}
    c.recipes[prof] = known
    local new = {}
    for id, name in pairs(recipes) do
        if not known[id] then
            known[id] = name
            new[#new + 1] = ns.Pack(id, name)
        end
    end
    if #new == 0 then return end
    table.sort(new)
    ns.EmitChunks("PR", { p = prof }, new)
end

local function Debounced(fn)
    local pending = false
    return function()
        if pending then return end
        pending = true
        C_Timer.After(2, function()
            pending = false
            fn()
        end)
    end
end

local hintShown = {}
local scanTrade = Debounced(function()
    local prof, recipes, hidden = ReadTradeSkill()
    SendRecipes(prof, recipes)
    if hidden and prof and not hintShown[prof] then
        hintShown[prof] = true
        ns.Print(string.format("some %s recipes are hidden (\"Have Materials\" ticked or a section collapsed). "
            .. "Untick it / expand the sections once so Discord can see them all.", prof))
    end
end)
local scanCraft = Debounced(function() SendRecipes(ReadCraft()) end)

ns.On("TRADE_SKILL_SHOW", scanTrade)
ns.On("TRADE_SKILL_UPDATE", scanTrade)
ns.On("TRADE_SKILL_LIST_UPDATE", scanTrade)
ns.On("CRAFT_SHOW", scanCraft)
ns.On("CRAFT_UPDATE", scanCraft)
ns.On("SKILL_LINES_CHANGED", ScheduleSkills)
ns.On("PLAYER_ENTERING_WORLD", function() C_Timer.After(12, SendSkills) end)

-- The bot's data started empty: skills and every known recipe again.
ns.OnResendAll(function()
    local c = Char()
    if not c or not ns.db.settings.shareProfessions then return end
    c.professionsSent = nil
    SendSkills()
    for prof, known in pairs(c.recipes or {}) do
        local all = {}
        for id, name in pairs(known) do all[#all + 1] = ns.Pack(id, name) end
        if #all > 0 then
            table.sort(all)
            ns.EmitChunks("PR", { p = prof }, all)
        end
    end
end)

ns.Command("professions", "show what PB Guild Tools shares about your professions (scan: diagnostics)", function(arg)
    if (arg or ""):lower() == "scan" then
        Diagnose()
        scanTrade()
        return
    end
    local c = Char()
    local skills = ReadSkills()
    if #skills == 0 then
        ns.Print("no professions found.")
        return
    end
    for _, p in ipairs(skills) do
        local n = 0
        for _ in pairs(c and c.recipes and c.recipes[p.name] or {}) do n = n + 1 end
        print(string.format("  %s %d/%d — %d recipes known%s", p.name, p.rank, p.max, n,
            n == 0 and " (open the profession window once to share them)" or ""))
    end
end)
