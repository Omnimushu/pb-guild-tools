-- PvP: honor rank, honorable kills, deaths to enemy players and each
-- member's nemesis (the enemy who killed them most), shared with the guild.
--
-- My own numbers are in PBGuildToolsCharDB.pvp = { deaths, killers = {[name] = n}, kills, victims = {[name] = n} }.
-- Guild addon channel, prefix GLPvP:
--   ST  <character> <rank name> <rank #> <lifetime HKs> <week HKs> <week honor> <deaths> <nemesis> <nemesis kills> <kills>
--   REQ                    just logged in: send yours
-- Saved in PBGuildToolsDB.pvp[guild][character] = { rank, rankNum, hk, weekHk, weekHonor, deaths, nemesis, nemesisN, kills, at }.
local _, ns = ...

local PREFIX = "GLPvP"
local SendAddon = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
local RegisterPrefix = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
ns.Try(RegisterPrefix, PREFIX)

local KILLER_WINDOW = 8          -- an enemy player who hit me this soon before I died killed me
local SEND_GAP = 60
local TYPE_PLAYER = COMBATLOG_OBJECT_TYPE_PLAYER or 0x400
local HOSTILE = COMBATLOG_OBJECT_REACTION_HOSTILE or 0x40
local SKULL = "|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_8:14|t"

local PvP = {}
ns.PvP = PvP

local band = (bit and bit.band) or function(a, b)
    local r, p = 0, 1
    while a > 0 and b > 0 do
        if a % 2 == 1 and b % 2 == 1 then r = r + p end
        a, b, p = math.floor(a / 2), math.floor(b / 2), p * 2
    end
    return r
end

---------------------------------------------------------------------------
-- My numbers
---------------------------------------------------------------------------
local function Mine()
    ns.cdb.pvp = ns.cdb.pvp or { deaths = 0, killers = {}, kills = 0, victims = {} }
    return ns.cdb.pvp
end

local function Top(t)
    local best, n = nil, 0
    for name, c in pairs(t or {}) do
        if c > n or (c == n and best and name < best) then best, n = name, c end
    end
    return best, n
end

-- { rank, rankNum, hk, weekHk, weekHonor, todayHk, deaths, nemesis, nemesisN, kills, victim, victimN }
function PvP.MyStats()
    local s = {}
    local rankIndex = ns.Try(UnitPVPRank, "player") or 0
    local rankName, rankNum = ns.Try(GetPVPRankInfo, rankIndex, "player")
    s.rank, s.rankNum = (rankNum or 0) > 0 and rankName or "", rankNum or 0
    s.hk = ns.Try(GetPVPLifetimeStats) or 0
    local weekHk, weekHonor = ns.Try(GetPVPThisWeekStats)
    s.weekHk, s.weekHonor = weekHk or 0, weekHonor or 0
    s.todayHk = ns.Try(GetPVPSessionStats) or 0
    local m = Mine()
    s.deaths, s.kills = m.deaths, m.kills
    s.nemesis, s.nemesisN = Top(m.killers)
    s.victim, s.victimN = Top(m.victims)
    return s
end

---------------------------------------------------------------------------
-- Deaths and kills from the combat log
---------------------------------------------------------------------------
local lastHit                     -- { name, at }

local function OnCombatLog()
    local _, sub, _, srcGUID, srcName, srcFlags, _, dstGUID, dstName, dstFlags = CombatLogGetCurrentEventInfo()
    local me = UnitGUID("player")
    if dstGUID == me and srcName and type(srcFlags) == "number"
        and band(srcFlags, TYPE_PLAYER) > 0 and band(srcFlags, HOSTILE) > 0
        and (sub == "SWING_DAMAGE" or (type(sub) == "string" and sub:find("_DAMAGE$"))) then
        lastHit = { name = ns.NormalizeName(srcName), at = GetTime() }
    elseif sub == "PARTY_KILL" and srcGUID == me and dstName and type(dstFlags) == "number"
        and band(dstFlags, TYPE_PLAYER) > 0 and band(dstFlags, HOSTILE) > 0 then
        local m, victim = Mine(), ns.NormalizeName(dstName)
        m.kills = m.kills + 1
        m.victims[victim] = (m.victims[victim] or 0) + 1
        PvP.Changed()
    end
end
if CombatLogGetCurrentEventInfo then
    ns.On("COMBAT_LOG_EVENT_UNFILTERED", function() pcall(OnCombatLog) end)
end

ns.On("PLAYER_DEAD", function()
    if not lastHit or GetTime() - lastHit.at > KILLER_WINDOW then return end
    local m, killer = Mine(), lastHit.name
    lastHit = nil
    local before = Top(m.killers)
    m.deaths = m.deaths + 1
    m.killers[killer] = (m.killers[killer] or 0) + 1
    local nemesis, n = Top(m.killers)
    if nemesis == killer and n >= 3 and (before ~= killer or n == 3) then
        ns.Print(string.format("%s %s is your new nemesis (%d kills on you). Add them to KoS with %s kos add %s",
            SKULL, killer, n, ns.SLASH[1], killer))
    end
    PvP.Changed()
end)

---------------------------------------------------------------------------
-- Sharing
---------------------------------------------------------------------------
local function Guild() return IsInGuild() and GetGuildInfo("player") or nil end

local function Store()
    local g = Guild()
    if not g then return nil end
    ns.db.pvp = ns.db.pvp or {}
    ns.db.pvp[g] = ns.db.pvp[g] or {}
    return ns.db.pvp[g]
end

local function Send(...)
    if not IsInGuild() then return end
    ns.Try(SendAddon, PREFIX, table.concat({ ... }, "\t"), "GUILD")
end

local function Record(s)
    return { rank = s.rank, rankNum = s.rankNum, hk = s.hk, weekHk = s.weekHk, weekHonor = s.weekHonor,
             deaths = s.deaths, nemesis = s.nemesis, nemesisN = s.nemesisN, kills = s.kills, at = time() }
end

local lastSent = -SEND_GAP
local function SendMine()
    local s = PvP.MyStats()
    local store = Store()
    if store then store[ns.PlayerName()] = Record(s) end
    if not ns.db.settings.sharePvp then return end
    lastSent = GetTime()
    Send("ST", ns.PlayerName(), s.rank, s.rankNum, s.hk, s.weekHk, s.weekHonor, s.deaths, s.nemesis or "",
        s.nemesisN or 0, s.kills)
end

function PvP.Changed()
    if ns.UI then ns.UI.Refresh("pvp") end
    if PvP.queued then return end
    PvP.queued = true
    C_Timer.After(math.max(2, SEND_GAP - (GetTime() - lastSent)), function()
        PvP.queued = false
        SendMine()
    end)
end

ns.On("PLAYER_PVP_KILLS_CHANGED", function() PvP.Changed() end)
ns.On("PLAYER_PVP_RANK_CHANGED", function() PvP.Changed() end)

local answering = false
ns.On("CHAT_MSG_ADDON", function(_, prefix, text, channel, sender)
    if prefix ~= PREFIX or channel ~= "GUILD" or type(text) ~= "string" then return end
    local from = ns.NormalizeName(Ambiguate and Ambiguate(sender, "none") or sender)
    if from == ns.PlayerName() then return end
    local f = { strsplit("\t", text) }
    if f[1] == "ST" and f[2] and f[2] ~= "" then
        local store = Store()
        if not store then return end
        store[f[2]] = { rank = f[3] or "", rankNum = tonumber(f[4]) or 0, hk = tonumber(f[5]) or 0,
                        weekHk = tonumber(f[6]) or 0, weekHonor = tonumber(f[7]) or 0, deaths = tonumber(f[8]) or 0,
                        nemesis = f[9] ~= "" and f[9] or nil, nemesisN = tonumber(f[10]) or 0,
                        kills = tonumber(f[11]) or 0, at = time() }
        if not PvP.refreshQueued then
            PvP.refreshQueued = true
            C_Timer.After(1, function() PvP.refreshQueued = false if ns.UI then ns.UI.Refresh("pvp") end end)
        end
    elseif f[1] == "REQ" and not answering then
        answering = true
        C_Timer.After(1 + math.random() * 8, function() answering = false SendMine() end)
    end
end)

local started = false
ns.On("PLAYER_ENTERING_WORLD", function()
    if started then return end
    started = true
    C_Timer.After(24, function()
        Send("REQ")
        SendMine()
    end)
end)

---------------------------------------------------------------------------
-- The section
---------------------------------------------------------------------------
local function RankIcon(num)
    if not num or num <= 0 then return "" end
    return string.format("|TInterface\\PvPRankBadges\\PvPRank%02d:14|t ", num)
end
PvP.RankIcon = RankIcon

local function Num(n)
    local s = tostring(math.floor(n or 0))
    return (s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
end

function PvP.Rows()
    local roster = {}
    if ns.Members then for _, m in ipairs(ns.Members.ReadAll()) do roster[m.name] = m end end
    local rows = {}
    for name, r in pairs(Store() or {}) do
        if roster[name] or not next(roster) then
            local m = roster[name]
            rows[#rows + 1] = { name = name, class = m and m.class, online = m and m.online, full = m and m.full or name,
                                rank = r.rank, rankNum = r.rankNum or 0, hk = r.hk or 0, weekHk = r.weekHk or 0,
                                deaths = r.deaths or 0, nemesis = r.nemesis, nemesisN = r.nemesisN or 0, kills = r.kills or 0 }
        end
    end
    table.sort(rows, function(a, b)
        if a.rankNum ~= b.rankNum then return a.rankNum > b.rankNum end
        if a.hk ~= b.hk then return a.hk > b.hk end
        return a.name < b.name
    end)
    return rows
end

ns.UI.AddTab("pvp", "PvP", 45, function(p)
    local UI = ns.UI
    p.me = UI.Label(p, "", "GameFontHighlight")
    p.me:SetPoint("TOPLEFT", 18, -8)
    p.me:SetWidth(UI.CW - 170)
    p.me:SetJustifyV("TOP")
    p.kosNemesis = UI.Button(p, "Nemesis to KoS", 130)
    p.kosNemesis:SetPoint("TOPRIGHT", -14, -8)
    p.kosNemesis:SetScript("OnClick", function()
        local s = PvP.MyStats()
        if s.nemesis and ns.Kos then ns.Kos.ShowAdd(s.nemesis) end
    end)
    UI.Columns(p, { { "Member", 18 }, { "Rank", 170 }, { "HKs", 300 }, { "Week", 350 }, { "Deaths", 400 }, { "Nemesis", 450 } }, -78)
    p.list = UI.List(p, {
        rows = 19, rowHeight = 20, top = -94,
        build = function(row)
            row.name = UI.Label(row, "", "GameFontHighlightSmall"); row.name:SetPoint("LEFT", 4, 0)
            row.name:SetWidth(150)
            row.rank = UI.Label(row, "", "GameFontHighlightSmall"); row.rank:SetPoint("LEFT", 156, 0)
            row.rank:SetWidth(128)
            row.hk = UI.Label(row, "", "GameFontHighlightSmall"); row.hk:SetPoint("LEFT", 286, 0)
            row.week = UI.Label(row, "", "GameFontHighlightSmall"); row.week:SetPoint("LEFT", 336, 0)
            row.deaths = UI.Label(row, "", "GameFontHighlightSmall"); row.deaths:SetPoint("LEFT", 386, 0)
            row.nemesis = UI.Label(row, "", "GameFontHighlightSmall"); row.nemesis:SetPoint("LEFT", 436, 0)
            row.nemesis:SetWidth(110)
            row:RegisterForClicks("RightButtonUp")
            row:SetScript("OnClick", function(self)
                local r = self.item
                if not r then return end
                local items = { { title = r.name } }
                items[#items + 1] = { text = "Whisper", fn = function()
                    if ChatFrame_SendTell then ChatFrame_SendTell(r.full)
                    elseif ChatFrameUtil and ChatFrameUtil.SendTell then ChatFrameUtil.SendTell(r.full) end
                end }
                if r.nemesis and ns.Kos then
                    items[#items + 1] = { text = "Add their nemesis to KoS", fn = function() ns.Kos.ShowAdd(r.nemesis) end }
                end
                UI.Menu(self, items)
            end)
        end,
        update = function(row, r)
            row.name:SetText(r.name)
            if r.online ~= false then row.name:SetTextColor(UI.ClassColor(r.class)) else row.name:SetTextColor(0.55, 0.55, 0.55) end
            row.rank:SetText(r.rankNum > 0 and (RankIcon(r.rankNum) .. r.rank) or "|cff808080-|r")
            row.hk:SetText(Num(r.hk))
            row.week:SetText(Num(r.weekHk))
            row.deaths:SetText(Num(r.deaths))
            row.nemesis:SetText(r.nemesis and (SKULL .. " " .. r.nemesis .. " |cff808080(" .. r.nemesisN .. ")|r") or "")
        end,
    })
    p.info = UI.Label(p, "", "GameFontDisableSmall")
    p.info:SetPoint("BOTTOMLEFT", 18, 10)
    p.info:SetWidth(UI.CW - 40)
end, function(p)
    local s = PvP.MyStats()
    local store = Store()
    if store then store[ns.PlayerName()] = Record(s) end
    p.me:SetText(string.format(
        "%s%s\nHonorable kills: |cffffffff%s|r lifetime, |cffffffff%s|r today, |cffffffff%s|r this week (%s honor)\n"
        .. "Deaths to enemy players: |cffffffff%s|r   Killing blows: |cffffffff%s|r\n%s",
        RankIcon(s.rankNum), s.rankNum > 0 and s.rank or "No PvP rank", Num(s.hk), Num(s.todayHk), Num(s.weekHk),
        Num(s.weekHonor), Num(s.deaths), Num(s.kills),
        s.nemesis and string.format("Nemesis: %s |cffff5555%s|r (%d kills on you)%s", SKULL, s.nemesis, s.nemesisN,
            s.victim and string.format("   Favourite victim: %s (%d)", s.victim, s.victimN) or "")
            or "No nemesis yet."))
    p.kosNemesis:SetShown(s.nemesis ~= nil and ns.Kos ~= nil and ns.Kos.Get(s.nemesis) == nil)
    local rows = PvP.Rows()
    p.list:SetItems(rows)
    p.info:SetText("Guildmates' numbers come from their " .. ns.NAME .. ". Deaths count kills by enemy players. "
        .. "Right-click someone to whisper them or KoS their nemesis.")
end, nil, "Interface\\Icons\\INV_BannerPVP_02")

ns.Command("pvp", "- your PvP rank, kills, deaths and nemesis", function()
    local s = PvP.MyStats()
    ns.Print(string.format("%s - %s HKs lifetime, %s this week, %s deaths to players%s.",
        s.rankNum > 0 and s.rank or "no rank", Num(s.hk), Num(s.weekHk), Num(s.deaths),
        s.nemesis and (", nemesis " .. s.nemesis .. " (" .. s.nemesisN .. ")") or ""))
end)
