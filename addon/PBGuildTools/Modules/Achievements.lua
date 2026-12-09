-- Guild achievements: boss kills by guild groups, and the guild's first kill
-- of each boss. Members in the group report the kill (one of them, the
-- others stand down); everyone keeps the log; offline members catch up at login.
--
-- Guild addon channel, prefix GLAch:
--   K    <encounter> <at> <guildmates> <group size> <zone> <boss> <names ~-joined>   a kill
--   REQ  <id> <since>      catch-up request (since = 0: also send every first kill)
--   ANS  <id>              I'm answering <id>
-- Saved in PBGuildToolsDB.kills[guild] = { {e, at, g, n, z, b, names}, ... } (oldest first).
local _, ns = ...

local PREFIX = "GLAch"
local SendAddon = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
local RegisterPrefix = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
ns.Try(RegisterPrefix, PREFIX)

local SAME_KILL = 600            -- reports of one boss this close together are the same kill
local GUILD_RUN = 0.8            -- share of the group from the guild for a "guild run"
local MIN_GUILDMATES = 2         -- solo kills (with no guildmates) aren't guild achievements
local KEEP = 400
local CATCHUP_MAX = 40
local NAMES_MAX = 140            -- characters of names in a message

local Ach = {}
ns.Achievements = Ach

---------------------------------------------------------------------------
-- Data
---------------------------------------------------------------------------
local function Guild() return IsInGuild() and GetGuildInfo("player") or nil end

local function Store()
    local g = Guild()
    if not g then return nil end
    ns.db.kills = ns.db.kills or {}
    ns.db.kills[g] = ns.db.kills[g] or {}
    return ns.db.kills[g]
end

local function SameKill(a, b)
    return (a.e == b.e or a.b == b.b) and math.abs(a.at - b.at) < SAME_KILL
end

-- Add a kill (merging reports of the same kill). Returns the entry if new.
function Ach.Add(k)
    local list = Store()
    if not list or not k.b or k.b == "" or not k.at then return nil end
    for _, old in ipairs(list) do
        if SameKill(old, k) then
            if (k.g or 0) > (old.g or 0) then old.g, old.names = k.g, k.names end
            return nil
        end
    end
    local pos = #list + 1
    while pos > 1 and list[pos - 1].at > k.at do pos = pos - 1 end
    table.insert(list, pos, k)
    while #list > KEEP do table.remove(list, 1) end
    return k
end

function Ach.IsGuildRun(k) return (k.n or 0) > 0 and (k.g or 0) / k.n >= GUILD_RUN end

-- One row per boss: { b, z, e, first = kill, last = kill, count, guildRuns }
function Ach.Bosses()
    local by, order = {}, {}
    for _, k in ipairs(Store() or {}) do
        local key = k.b
        local r = by[key]
        if not r then
            r = { b = k.b, z = k.z, e = k.e, first = k, last = k, count = 0, guildRuns = 0 }
            by[key] = r
            order[#order + 1] = r
        end
        r.count = r.count + 1
        if Ach.IsGuildRun(k) then r.guildRuns = r.guildRuns + 1 end
        if k.at < r.first.at then r.first = k end
        if k.at > r.last.at then r.last = k end
    end
    table.sort(order, function(a, b) return a.first.at > b.first.at end)
    return order
end

---------------------------------------------------------------------------
-- Spotting kills
---------------------------------------------------------------------------
local function GroupGuildmates()
    local names, size = {}, 0
    local raid = IsInRaid and IsInRaid()
    local n = GetNumGroupMembers and GetNumGroupMembers() or 0
    if n == 0 then return names, 1 end
    for i = 1, n do
        local unit = raid and ("raid" .. i) or (i == 1 and "player" or ("party" .. (i - 1)))
        if UnitExists(unit) then
            size = size + 1
            if unit == "player" or UnitIsUnit(unit, "player") or (UnitIsInMyGuild and UnitIsInMyGuild(unit)) then
                names[#names + 1] = ns.UnitNameFull(unit)
            end
        end
    end
    return names, math.max(size, 1)
end

local function Send(...)
    if not IsInGuild() then return end
    ns.Try(SendAddon, PREFIX, table.concat({ ... }, "\t"), "GUILD")
end

local function JoinNames(names)
    local out, len = {}, 0
    for _, n in ipairs(names) do
        if len + #n + 1 > NAMES_MAX then break end
        out[#out + 1] = n
        len = len + #n + 1
    end
    return table.concat(out, "~")
end

local function SendKill(k)
    Send("K", k.e or 0, k.at, k.g or 0, k.n or 0, (k.z or ""):gsub("\t", " "), (k.b:gsub("\t", " ")), k.names or "")
end

local reported = {}               -- kills heard from others while we waited to report ours

local function Announce(k, wasFirst)
    if not wasFirst then return end
    ns.Print(string.format("|cffffd100Guild first!|r %s killed for the first time (%s).", k.b, k.z ~= "" and k.z or "?"))
end

function Ach.OnKill(encounterID, bossName)
    if not bossName or bossName == "" or not IsInGuild() then return end
    local names, size = GroupGuildmates()
    if #names < MIN_GUILDMATES then return end
    local zone = (GetInstanceInfo and select(1, GetInstanceInfo())) or GetRealZoneText() or ""
    local k = { e = tonumber(encounterID) or 0, at = time(), g = #names, n = size, z = zone, b = bossName,
                names = JoinNames(names) }
    local first = true
    for _, old in ipairs(Store() or {}) do if old.b == k.b then first = false break end end
    if not Ach.Add(k) then return end                 -- BOSS_KILL after ENCOUNTER_END
    Announce(k, first)
    if ns.UI then ns.UI.Refresh("achieve") end
    -- One report per kill: wait a moment; if a groupmate reports first, stay quiet.
    C_Timer.After(math.random() * 4, function()
        for _, r in ipairs(reported) do if SameKill(r, k) then return end end
        SendKill(k)
    end)
end

ns.On("ENCOUNTER_END", function(_, encounterID, name, _, _, success)
    if success == 1 or success == true then Ach.OnKill(encounterID, name) end
end)
ns.On("BOSS_KILL", function(_, encounterID, name) Ach.OnKill(encounterID, name) end)

---------------------------------------------------------------------------
-- Guild channel
---------------------------------------------------------------------------
local answering = {}

local function Answer(id, since)
    local list = Store() or {}
    local out, have = {}, {}
    if since == 0 then
        for _, b in ipairs(Ach.Bosses()) do out[#out + 1] = b.first; have[b.first] = true end
    end
    local recent = {}
    for i = #list, 1, -1 do
        if list[i].at <= since or #recent >= CATCHUP_MAX then break end
        if not have[list[i]] then table.insert(recent, 1, list[i]) end
    end
    for _, k in ipairs(recent) do out[#out + 1] = k end
    if #out == 0 then return end
    Send("ANS", id)
    for i, k in ipairs(out) do C_Timer.After(i * 0.3, function() SendKill(k) end) end
end

ns.On("CHAT_MSG_ADDON", function(_, prefix, text, channel, sender)
    if prefix ~= PREFIX or channel ~= "GUILD" or type(text) ~= "string" then return end
    local from = ns.NormalizeName(Ambiguate and Ambiguate(sender, "none") or sender)
    if from == ns.PlayerName() then return end
    local f = { strsplit("\t", text) }
    if f[1] == "K" then
        local k = { e = tonumber(f[2]) or 0, at = tonumber(f[3]) or 0, g = tonumber(f[4]) or 0, n = tonumber(f[5]) or 0,
                    z = f[6] or "", b = f[7], names = f[8] or "" }
        if not k.b or k.b == "" or k.at > time() + 300 then return end
        reported[#reported + 1] = k
        if #reported > 20 then table.remove(reported, 1) end
        local first = true
        for _, old in ipairs(Store() or {}) do if old.b == k.b then first = false break end end
        if Ach.Add(k) then
            if k.at > time() - 600 then Announce(k, first) end
            Ach.RefreshSoon()
        end
    elseif f[1] == "REQ" then
        local id, since = f[2], tonumber(f[3]) or 0
        if not id or answering[id] then return end
        answering[id] = { since = since }
        C_Timer.After(1 + math.random() * 6, function()
            local a = answering[id]
            if a and not a.done then a.done = true Answer(id, a.since) end
        end)
    elseif f[1] == "ANS" then
        local a = answering[f[2] or ""]
        if a then a.done = true else answering[f[2] or ""] = { done = true } end
    end
end)

function Ach.RefreshSoon()
    if Ach.queued then return end
    Ach.queued = true
    C_Timer.After(1, function()
        Ach.queued = false
        if ns.UI then ns.UI.Refresh("achieve") end
    end)
end

local asked = false
ns.On("PLAYER_ENTERING_WORLD", function()
    if asked then return end
    asked = true
    C_Timer.After(21, function()
        local list = Store()
        if not list then return end
        Send("REQ", string.format("%06x", math.random(0, 0xffffff)), list[#list] and list[#list].at or 0)
    end)
end)

---------------------------------------------------------------------------
-- The section
---------------------------------------------------------------------------
local selected

ns.UI.AddTab("achieve", "Achievements", 37, function(p)
    local UI = ns.UI
    p.summary = UI.Label(p, "", "GameFontNormal")
    p.summary:SetPoint("TOPLEFT", 18, -10)
    p.summary:SetWidth(UI.CW - 40)
    UI.Columns(p, { { "Boss", 18 }, { "Where", 190 }, { "Guild first", 330 }, { "Kills", 450 }, { "Last", 495 } }, -34)
    p.list = UI.List(p, {
        rows = 16, rowHeight = 20, top = -50,
        build = function(row)
            row.boss = UI.Label(row, "", "GameFontHighlightSmall"); row.boss:SetPoint("LEFT", 4, 0)
            row.boss:SetWidth(170)
            row.zone = UI.Label(row, "", "GameFontDisableSmall"); row.zone:SetPoint("LEFT", 176, 0)
            row.zone:SetWidth(135)
            row.first = UI.Label(row, "", "GameFontHighlightSmall"); row.first:SetPoint("LEFT", 316, 0)
            row.kills = UI.Label(row, "", "GameFontHighlightSmall"); row.kills:SetPoint("LEFT", 436, 0)
            row.last = UI.Label(row, "", "GameFontDisableSmall"); row.last:SetPoint("LEFT", 481, 0)
            row:SetScript("OnClick", function(self)
                if self.item then selected = self.item.b; UI.Refresh("achieve") end
            end)
        end,
        update = function(row, r)
            row.boss:SetText((r.guildRuns > 0 and "|TInterface\\GroupFrame\\UI-Group-LeaderIcon:12|t " or "") .. r.b)
            row.zone:SetText(r.z or "")
            row.first:SetText(date("%d %b %Y", r.first.at))
            row.kills:SetText(tostring(r.count))
            row.last:SetText(ns.GuildLoot and ns.GuildLoot.Ago(r.last.at) or date("%d %b", r.last.at))
        end,
    })
    p.detail = UI.Label(p, "", "GameFontHighlightSmall")
    p.detail:SetPoint("TOPLEFT", 18, -380)
    p.detail:SetWidth(UI.CW - 40)
    p.detail:SetJustifyV("TOP")
    p.info = UI.Label(p, "", "GameFontDisableSmall")
    p.info:SetPoint("BOTTOMLEFT", 18, 10)
    p.info:SetWidth(UI.CW - 40)
end, function(p)
    local bosses = Ach.Bosses()
    p.list:SetItems(bosses)
    local kills, runs = 0, 0
    for _, b in ipairs(bosses) do kills = kills + b.count; runs = runs + b.guildRuns end
    p.summary:SetText(#bosses == 0 and "No boss kills yet" or
        string.format("%d bosses down  |cff808080·|r  %d kills  |cff808080·|r  %d guild runs", #bosses, kills, runs))
    local sel
    for _, b in ipairs(bosses) do if b.b == selected then sel = b end end
    sel = sel or bosses[1]
    if sel then
        local f = sel.first
        local who = (f.names or ""):gsub("~", ", ")
        p.detail:SetText(string.format("|cffffd100%s|r - guild first on %s, %d of %d in the group from the guild%s.%s",
            sel.b, date("%A %d %B %Y, %H:%M", f.at), f.g or 0, f.n or 0, Ach.IsGuildRun(f) and " (guild run)" or "",
            who ~= "" and ("\nThere: " .. who) or ""))
    else
        p.detail:SetText("")
    end
    p.info:SetText(#bosses == 0 and ("Dungeon and raid bosses killed by groups with guildmates show here (from members running "
        .. ns.NAME .. ").") or "Crown = killed by a guild run (80% or more of the group from the guild). Click a boss for its first kill.")
end, nil, "Interface\\Icons\\INV_Misc_Head_Dragon_Black")

ns.Command("firsts", "- the guild's first boss kills", function()
    local bosses = Ach.Bosses()
    if #bosses == 0 then ns.Print("no boss kills logged yet.") return end
    ns.Print("guild first kills:")
    for i = 1, math.min(#bosses, 15) do
        local b = bosses[i]
        print(string.format("   %s (%s) - %s, %d kill(s)", b.b, b.z or "?", date("%d %b %Y", b.first.at), b.count))
    end
end)
