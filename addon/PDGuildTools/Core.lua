-- PD Guild Tools core: shared namespace, saved data, events and the /pdgt slash command.
local ADDON_NAME, ns = ...

ns.NAME = "PD Guild Tools"          -- display name; rename the addon here (and the folder/TOC)
ns.SLASH = { "/pdgt" }
ns.VERSION = "1.0.2"
ns.SCHEMA = 1                  -- bump when the saved data layout changes

local PREFIX = "|cff33ccff" .. ns.NAME .. "|r: "
function ns.Print(...)
    print(PREFIX .. strjoin(" ", tostringall(...)))
end

-- Safe call: Forever is a modern client running Vanilla content, so some APIs
-- may be missing or behave differently. Never let one of them break the addon.
local function PassResults(ok, ...)
    if ok then return ... end
end
function ns.Try(fn, ...)
    if type(fn) ~= "function" then return nil end
    return PassResults(pcall(fn, ...))
end

ns.IsForever = (WOW_PROJECT_ID == 18)

-- Forever characters have surnames: there UnitFullName("player") returns
-- (firstName, surname) instead of (name, realm).
function ns.UnitNameFull(unit)
    local first, second = UnitFullName(unit)
    first = first or UnitName(unit)
    if not first then return nil end
    if ns.IsForever and second and second ~= "" then
        return first .. " " .. second
    end
    return first
end

function ns.PlayerName()
    return ns.UnitNameFull("player") or "?"
end

-- Forever has no realms; characters are grouped by ruleset instead
-- (same naming as Bagnon: "PvE", "PvP", "Hardcore", with an "RP-" prefix).
function ns.RealmName()
    if ns.IsForever and C_GameRules and C_GameRules.IsGameRuleActive and Enum and Enum.GameRule then
        local function active(rule)
            return rule and ns.Try(C_GameRules.IsGameRuleActive, rule)
        end
        local rules = Enum.GameRule
        local mode = active(rules.HardcoreRuleset) and "Hardcore"
            or active(rules.PvPRuleset) and "PvP" or "PvE"
        return (active(rules.RPRuleset) and "RP-" or "") .. mode
    end
    return (GetNormalizedRealmName and GetNormalizedRealmName()) or GetRealmName() or "?"
end

-- List messages: entries are "a^b^c" joined by "~" in field d. Values must not
-- contain ^ or ~ (or the separators Encode strips), so clean them first.
function ns.Pack(...)
    local parts = {}
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        parts[i] = tostring(v == nil and "" or v):gsub("[%^~]", " ")
    end
    return table.concat(parts, "^")
end

-- Send a list in as many messages as it needs ("part=1/3", ...). The bot puts
-- the parts back together. budget: max characters of entries per message.
function ns.EmitChunks(kind, fields, entries, budget)
    budget = budget or 150
    local chunks, cur, len = {}, {}, 0
    for _, e in ipairs(entries) do
        if #e > budget then e = e:sub(1, budget) end
        if len + #e + 1 > budget and #cur > 0 then
            chunks[#chunks + 1] = cur
            cur, len = {}, 0
        end
        cur[#cur + 1] = e
        len = len + #e + 1
    end
    if #cur > 0 or #chunks == 0 then chunks[#chunks + 1] = cur end
    for i, list in ipairs(chunks) do
        local f = {}
        for k, v in pairs(fields or {}) do f[k] = v end
        f.d = table.concat(list, "~")
        f.part = i .. "/" .. #chunks
        ns.Emit(kind, f)
    end
end

-- Names from the guild roster or addon messages. Forever has no realms, and
-- some APIs return "First-Surname"; we always use "First Surname".
function ns.NormalizeName(name)
    if not name then return nil end
    if Ambiguate then name = Ambiguate(name, "none") or name end
    if ns.IsForever and not name:find(" ") then
        name = name:gsub("%-", " ", 1)
    end
    return name
end

-- Guild data shared between addons (GuildSync.lua): events, DKP, MOTD, officer rank.
-- ns.Incoming("events") etc.; nil when there's none.
function ns.Incoming(key)
    local feed = ns.Feed and ns.Feed.Data()
    if not key then return feed end
    return feed and feed[key]
end

-- When the shared guild data last changed (0 if never).
function ns.IncomingAt()
    local t = ns.Feed and ns.Feed.Data()
    return type(t) == "table" and type(t.app) == "table" and tonumber(t.app.seen) or 0
end

-- Random id shared by every character on this WoW account (PDGuildToolsDB is
-- account-wide). Lets the bot link all alts after one /pdgt link.
function ns.AccountId()
    if not ns.db.accountId then
        local chars, out = "abcdefghijkmnpqrstuvwxyz23456789", {}
        for i = 1, 16 do
            local n = math.random(1, #chars)
            out[i] = chars:sub(n, n)
        end
        ns.db.accountId = table.concat(out)
    end
    return ns.db.accountId
end

-- "Name Surname-Realm", the key used for every character in the saved data.
function ns.CharKey()
    return ns.PlayerName() .. "-" .. ns.RealmName():gsub("%s", "")
end

---------------------------------------------------------------------------
-- Saved data
---------------------------------------------------------------------------
local ACCOUNT_DEFAULTS = {
    schema = ns.SCHEMA,
    chars = {},                -- [charKey] = snapshot written by modules
    settings = {
        shareQuests = true,    -- quest log available to the Discord bot (/lfg, /quest)
        liveEnabled = true,    -- send changes to Discord as they happen
        guildChat = false,     -- ...through guild chat (visible to members without the addon; off)
        discordStream = true,  -- ...through the guild's Guild Discord channel, if it has one
        kosInBattlegrounds = false, -- KoS alerts, marks and kills inside battlegrounds/arenas
        kosSound = true,       -- sound with KoS alerts
        kosRaidMark = true,    -- skull raid marker on KoS players I target (not in raids)
        dockWindow = true,     -- main window opens beside the game's own windows (character, spellbook...)
        recruit = false,       -- every 30 min, offer to post the recruitment message in General
        shareRoster = true,    -- officers: guild roster for /roster, /activity
        shareProfessions = true,
        shareInventory = true, -- bags and bank for /find
        shareLoot = true,      -- my rare+ items in the Guild Loot log
        lootAlerts = true,     -- chat line when a guildmate gets an epic
        sharePvp = true,       -- PvP rank, kills, deaths and nemesis in the PvP section
        blacklistAlerts = true,  -- warn when a blacklisted player joins my group or the guild
        blacklistHoppers = true, -- officers: blacklist players who leave soon after joining
    },
}

local CHAR_DEFAULTS = {}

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
-- Events: modules call ns.On("EVENT", handler); handlers get (event, ...)
---------------------------------------------------------------------------
local frame = CreateFrame("Frame")
local handlers = {}
local unknownEvents = {}   -- events this client doesn't have (Forever lacks some)

-- Registers fn for event. Returns false (and does nothing) if this client
-- doesn't know the event, so modules can list events from several game
-- versions safely.
function ns.On(event, fn)
    if unknownEvents[event] then return false end
    if not handlers[event] then
        local ok = pcall(frame.RegisterEvent, frame, event)
        if not ok then
            unknownEvents[event] = true
            return false
        end
        handlers[event] = {}
    end
    table.insert(handlers[event], fn)
    return true
end

---------------------------------------------------------------------------
-- Send everything again. Normally the addon only sends changes; when the
-- bot's data was lost (new database, server data deleted) a member types
-- /pdgt guildsync resend and every module sends its full data.
---------------------------------------------------------------------------
local resenders = {}
function ns.OnResendAll(fn) resenders[#resenders + 1] = fn end
function ns.ResendAll()
    for _, fn in ipairs(resenders) do
        local ok, err = pcall(fn)
        if not ok and geterrorhandler then geterrorhandler()(err) end   -- report, keep going
    end
end

---------------------------------------------------------------------------
-- Logo. Addons can't download pictures, so a guild's own logo has to ship in
-- Media/ (two files: <name>64.tga and <name>256.tga) and be listed here.
-- Everyone else (other guilds, no guild) gets the PD Guild Tools robot.
---------------------------------------------------------------------------
local MEDIA = "Interface\\AddOns\\PDGuildTools\\Media\\"
local GUILD_LOGOS = {
    ["Purple Dawn"] = "purpledawn",
}
local logoWatchers = {}
local lastLogo

function ns.Logo(size)
    local g = IsInGuild() and GetGuildInfo("player") or nil
    return MEDIA .. (GUILD_LOGOS[g or ""] or "logo") .. (size or 64)
end

-- Calls fn(path) now, and again whenever the logo changes (joining or leaving a guild).
function ns.WatchLogo(size, fn)
    table.insert(logoWatchers, { size = size, fn = fn })
    fn(ns.Logo(size))
end

local function RefreshLogos()
    local now = ns.Logo(64)
    if now == lastLogo then return end
    lastLogo = now
    for _, w in ipairs(logoWatchers) do pcall(w.fn, ns.Logo(w.size)) end
end
for _, e in ipairs({ "PLAYER_ENTERING_WORLD", "PLAYER_GUILD_UPDATE", "GUILD_ROSTER_UPDATE" }) do
    ns.On(e, RefreshLogos)
end

function ns.UnknownEvents()
    local list = {}
    for e in pairs(unknownEvents) do list[#list + 1] = e end
    table.sort(list)
    return list
end

frame:SetScript("OnEvent", function(_, event, ...)
    local list = handlers[event]
    if not list then return end
    for _, fn in ipairs(list) do
        local ok, err = pcall(fn, event, ...)
        if not ok then
            ns.Print("|cffff5555error in " .. event .. ":|r", err)
        end
    end
end)

frame:RegisterEvent("ADDON_LOADED")
local loadedHandlers = {}
function ns.OnReady(fn) table.insert(loadedHandlers, fn) end

-- Before 1.0.2 the addon was "PB Guild Tools" (folder PBGuildTools). If that one is
-- still installed it loads first (OptionalDeps): take over its saved data once,
-- then switch it off so the two don't run side by side.
local OLD_NAME = "PBGuildTools"
local function DeepCopy(t)
    if type(t) ~= "table" then return t end
    local out = {}
    for k, v in pairs(t) do out[k] = DeepCopy(v) end
    return out
end
local function TakeOverOldAddon()
    local loaded = (C_AddOns and C_AddOns.IsAddOnLoaded or IsAddOnLoaded)
    if not (loaded and ns.Try(loaded, OLD_NAME)) then return end
    local copied = false
    if type(PDGuildToolsDB) ~= "table" and type(_G.PBGuildToolsDB) == "table" then
        PDGuildToolsDB = DeepCopy(_G.PBGuildToolsDB)
        copied = true
    end
    if type(PDGuildToolsCharDB) ~= "table" and type(_G.PBGuildToolsCharDB) == "table" then
        PDGuildToolsCharDB = DeepCopy(_G.PBGuildToolsCharDB)
    end
    local disable = (C_AddOns and C_AddOns.DisableAddOn) or DisableAddOn
    ns.Try(disable, OLD_NAME)
    C_Timer.After(6, function()
        ns.Print((copied and "your PB Guild Tools data has moved over. " or "")
            .. "The old PB Guild Tools is now switched off: type |cffffd100/reload|r to finish. "
            .. "You can delete its folder (Interface\\AddOns\\PBGuildTools) afterwards.")
    end)
end

frame:HookScript("OnEvent", function(_, event, name)
    if event ~= "ADDON_LOADED" or name ~= ADDON_NAME then return end
    TakeOverOldAddon()
    PDGuildToolsDB = PDGuildToolsDB or {}
    PDGuildToolsCharDB = PDGuildToolsCharDB or {}
    ApplyDefaults(PDGuildToolsDB, ACCOUNT_DEFAULTS)
    ApplyDefaults(PDGuildToolsCharDB, CHAR_DEFAULTS)
    ns.db = PDGuildToolsDB
    -- 0.1.0 test builds turned guild-chat sending on by default; turn it off once.
    if not PDGuildToolsDB.guildChatDefaultOff then
        PDGuildToolsDB.guildChatDefaultOff = true
        PDGuildToolsDB.settings.guildChat = false
    end
    -- Settings of the old desktop app (gone in 1.0).
    for _, old in ipairs({ "relay", "forceApp", "pixelEnabled", "liveTarget" }) do
        PDGuildToolsDB.settings[old] = nil
    end
    ns.cdb = PDGuildToolsCharDB
    -- v0.1.0 saved Forever characters as "First-Surname"; drop that entry.
    local first, second = UnitFullName("player")
    if ns.IsForever and first and second then
        PDGuildToolsDB.chars[first .. "-" .. second] = nil
    end
    for _, fn in ipairs(loadedHandlers) do
        local ok, err = pcall(fn)
        if not ok then ns.Print("|cffff5555startup error:|r", err) end
    end
end)

---------------------------------------------------------------------------
-- Slash commands: modules register subcommands with ns.Command(name, help, fn)
---------------------------------------------------------------------------
local commands, order = {}, {}

function ns.Command(name, help, fn)
    commands[name] = { help = help, fn = fn }
    table.insert(order, name)
end

-- { { name, help }, ... } in the order modules registered them.
function ns.CommandList()
    local list = {}
    for _, name in ipairs(order) do list[#list + 1] = { name = name, help = commands[name].help } end
    return list
end

local function PrintHelp()
    ns.Print("v" .. ns.VERSION .. " commands:")
    for _, name in ipairs(order) do
        print("  |cffffd100" .. ns.SLASH[1] .. " " .. name .. "|r - " .. commands[name].help)
    end
end

-- The commands window (MinimapButton.lua); chat if it isn't available.
local function ShowHelp(arg)
    if (arg or ""):lower() ~= "chat" and ns.ShowCommandsWindow and ns.Try(ns.ShowCommandsWindow) == true then
        return
    end
    PrintHelp()
end

for i, cmd in ipairs(ns.SLASH) do
    _G["SLASH_PDGUILDTOOLS" .. i] = cmd
end
SlashCmdList.PDGUILDTOOLS = function(msg)
    local name, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    name = (name or ""):lower()
    local c = commands[name]
    if c then c.fn(rest) else ShowHelp(name == "help" and rest or "") end
end

ns.Command("debug", "show game events this client doesn't have (for bug reports)", function()
    local missing = ns.UnknownEvents()
    ns.Print("v" .. ns.VERSION, "| events not on this client:", #missing > 0 and table.concat(missing, ", ") or "none")
end)

ns.Command("share","quests on|off - share your quest log with the guild's Discord", function(arg)
    local what, value = (arg or ""):lower():match("^(%S*)%s*(%S*)$")
    if what == "quests" and (value == "on" or value == "off") then
        ns.db.settings.shareQuests = (value == "on")
    end
    ns.Print("sharing quests with Discord:", ns.db.settings.shareQuests and "on" or "off")
end)
