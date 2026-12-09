-- Loot and DKP: officers award loot in game, everyone can check DKP.
--
-- LOOT  w=<winner name>, c=<DKP cost>, i=<item id>, n=<item name>
--       Only officer ranks may award (0 up to the rank the Guild Master sets
--       with /pbgt officerrank, default 0-1). Each award is a DKP ledger entry
--       shared with the guild (GuildSync.lua) and sent to the bot for Discord.
-- DKP standings: ns.Incoming("dkp") = { { name, dkp }, ... }.
-- Awards are also kept in PBGuildToolsDB.loot (last 100) for /pbgt loot.
local _, ns = ...

local KEEP = 100

local function LootRank()
    return tonumber(ns.Incoming("lootRank")) or 1
end

local function MyRankIndex()
    if not IsInGuild or not ns.Try(IsInGuild) then return nil end
    local _, _, rankIndex = ns.Try(GetGuildInfo, "player")
    return rankIndex
end

-- Officers who may award loot may also change DKP (DkpWindow.lua).
ns.LootRank = LootRank
function ns.CanChangeDkp()
    local rank = MyRankIndex()
    return rank ~= nil and rank <= LootRank()
end

-- Why this character can't award loot or change DKP.
function ns.NotOfficerText(what)
    if not MyRankIndex() then return "You need to be in a guild to " .. what .. "." end
    return "Only guild officers can " .. what .. "."
end

-- "Kali Hirashi 30 [link]" -> "Kali Hirashi", 30, itemID, itemName
local function ParseAward(arg)
    local name, cost, rest = (arg or ""):match("^%s*(.-)%s+(%d+)%s*(.-)%s*$")
    if not name or name == "" then return end
    local itemID = tonumber(rest:match("item:(%d+)"))
    local itemName = rest:match("%[(.-)%]")
    if not itemName and rest ~= "" and not rest:find("|", 1, true) then itemName = rest end
    if itemName and not itemID and GetItemInfo then
        local _, link = ns.Try(GetItemInfo, itemName)
        itemID = link and tonumber(link:match("item:(%d+)"))
    end
    return ns.NormalizeName(name), tonumber(cost), itemID, itemName
end

ns.Command("award", "<name> <DKP cost> [item] - officers: give loot (shift-click the item)", function(arg)
    local name, cost, itemID, itemName = ParseAward(arg)
    if not name then
        ns.Print("usage: " .. ns.SLASH[1] .. " award <character name> <DKP cost> [shift-click item]")
        return
    end
    local rank = MyRankIndex()
    if not rank or rank > LootRank() then
        ns.Print(ns.NotOfficerText("award loot"), "(The Guild Master sets officer ranks: " .. ns.SLASH[1] .. " officerrank.)")
        return
    end
    if cost ~= 0 then ns.Feed.AddDkp(-cost, { name }, itemName or "loot") end
    ns.Emit("LOOT", { w = name, c = cost, i = itemID, n = itemName })
    ns.db.loot = ns.db.loot or {}
    table.insert(ns.db.loot, 1, { w = name, c = cost, i = itemID, n = itemName, at = time() })
    while #ns.db.loot > KEEP do table.remove(ns.db.loot) end
    ns.Print(string.format("awarded %s to %s for %d DKP.", itemName or "loot", name, cost))
end)

ns.Command("loot", "- loot you've awarded recently", function()
    local list = ns.db.loot or {}
    if #list == 0 then
        ns.Print("no loot awarded from this account yet.")
        return
    end
    for i = 1, math.min(10, #list) do
        local l = list[i]
        print(string.format("  %s %s -> %s (%d DKP)", date("%d %b %H:%M", l.at), l.n or "loot", l.w, l.c or 0))
    end
end)

local function MyNames()
    local mine = {}
    for key in pairs(ns.db.chars or {}) do
        mine[(key:gsub("%-[^%-]*$", ""))] = true
    end
    mine[ns.PlayerName()] = true
    return mine
end

-- "/pbgt dkp" opens the window (DkpWindow.lua); "/pbgt dkp list|<name>" prints.
function ns.PrintDkp(arg)
    local list = ns.Incoming("dkp")
    if type(list) ~= "table" or #list == 0 then
        ns.Print("no DKP yet. Officers give it in " .. ns.SLASH[1] .. " -> DKP; it's shared with every guild member's addon.")
        return
    end
    arg = (arg or ""):lower()
    local mine = MyNames()
    if arg ~= "" then
        for i, r in ipairs(list) do
            if tostring(r.name):lower():find(arg, 1, true) then
                print(string.format("  %d. %s - %d", i, r.name, r.dkp or 0))
            end
        end
        return
    end
    ns.Print("DKP standings:")
    for i, r in ipairs(list) do
        if i <= 10 or mine[r.name] then
            print(string.format("  %s%d. %s - %d|r", mine[r.name] and "|cff33ff33" or "|cffffffff", i, r.name, r.dkp or 0))
        end
    end
end

-- The Guild Master picks which ranks are officers (0 up to this rank index).
ns.Command("officerrank", "[rank number] - Guild Master: ranks 0 to this one are officers (DKP, loot, events)", function(arg)
    local n = tonumber(arg)
    if not n then
        ns.Print(string.format("officer ranks are 0-%d (0 = Guild Master). Guild Master: %s officerrank <number>.",
            LootRank(), ns.SLASH[1]))
        return
    end
    if MyRankIndex() ~= 0 then ns.Print("only the Guild Master can change this.") return end
    n = math.max(0, math.min(9, math.floor(n)))
    ns.Feed.SetLootRank(n)
    ns.Emit("LR", { r = n }, "lr")
    ns.Print(string.format("guild ranks 0-%d are officers now.", n))
end)
