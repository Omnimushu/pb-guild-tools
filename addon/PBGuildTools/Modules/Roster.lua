-- Roster: the guild member list for Discord's /roster, /activity and /whois.
--
-- Only officers' addons send it (everyone sending the same list would just
-- multiply traffic). Changes go out as RM (new/changed members) and RX
-- (members who left); once a day a full list (RF) lets the bot drop anything
-- it missed. Entries: "Name^Rank^RankIndex^Level^CLASS^DaysSinceOnline".
-- Saved under PBGuildToolsDB.roster[guildName][name] = entry.
local _, ns = ...

local MIN_INTERVAL = 60            -- seconds between roster scans
local REQUEST_EVERY = 300          -- ask the server for a fresh roster every 5 min
local FULL_EVERY = 24 * 3600

local lastScan = -MIN_INTERVAL
local scanPending = false

local function IsOfficer()
    if C_GuildInfo and C_GuildInfo.CanViewOfficerNote then
        local ok = ns.Try(C_GuildInfo.CanViewOfficerNote)
        if ok ~= nil then return ok end
    end
    if CanViewOfficerNote then
        local ok = ns.Try(CanViewOfficerNote)
        if ok ~= nil then return ok end
    end
    local _, _, rankIndex = GetGuildInfo("player")
    return rankIndex ~= nil and rankIndex <= 1
end

local function RequestRoster()
    if C_GuildInfo and C_GuildInfo.GuildRoster then
        ns.Try(C_GuildInfo.GuildRoster)
    elseif GuildRoster then
        ns.Try(GuildRoster)
    end
end

local function DaysSinceOnline(i, online)
    if online then return 0 end
    local years, months, days = ns.Try(GetGuildRosterLastOnline, i)
    if not years then return 0 end
    return (years or 0) * 365 + (months or 0) * 30 + (days or 0)
end

-- { [name] = entry } for the whole guild.
local function ReadRoster()
    local list = {}
    local n = ns.Try(GetNumGuildMembers) or 0
    for i = 1, n do
        local name, rank, rankIndex, level, _, _, _, _, online, _, class = ns.Try(GetGuildRosterInfo, i)
        name = ns.NormalizeName(name)
        if name then
            list[name] = ns.Pack(name, rank, rankIndex, level, class, DaysSinceOnline(i, online))
        end
    end
    return list, n
end

local function Scan()
    scanPending = false
    if not IsInGuild() or not ns.db.settings.shareRoster or not IsOfficer() then return end
    local guild = GetGuildInfo("player")
    if not guild then return end
    local current, count = ReadRoster()
    if count == 0 then return end      -- roster not loaded yet

    ns.db.roster = ns.db.roster or {}
    local saved = ns.db.roster[guild]
    ns.db.roster[guild] = current
    ns.db.rosterFullAt = ns.db.rosterFullAt or {}

    if not saved or time() - (ns.db.rosterFullAt[guild] or 0) > FULL_EVERY then
        ns.db.rosterFullAt[guild] = time()
        local entries = {}
        for _, entry in pairs(current) do entries[#entries + 1] = entry end
        table.sort(entries)
        ns.EmitChunks("RF", nil, entries)
        return
    end

    local changed, gone = {}, {}
    for name, entry in pairs(current) do
        if saved[name] ~= entry then changed[#changed + 1] = entry end
    end
    for name in pairs(saved) do
        if not current[name] then gone[#gone + 1] = ns.Pack(name) end
    end
    if #changed > 0 then table.sort(changed) ns.EmitChunks("RM", nil, changed) end
    if #gone > 0 then table.sort(gone) ns.EmitChunks("RX", nil, gone) end
end

ns.On("GUILD_ROSTER_UPDATE", function()
    if scanPending then return end
    scanPending = true
    local wait = math.max(5, MIN_INTERVAL - (GetTime() - lastScan))
    C_Timer.After(wait, function()
        lastScan = GetTime()
        Scan()
    end)
end)

local started = false
ns.On("PLAYER_ENTERING_WORLD", function()
    if started then return end
    started = true
    C_Timer.After(10, RequestRoster)
    if C_Timer.NewTicker then
        C_Timer.NewTicker(REQUEST_EVERY, function()
            if IsInGuild() and ns.db.settings.shareRoster and IsOfficer() then RequestRoster() end
        end)
    end
end)

ns.Command("roster", "send | on | off - share the guild roster with Discord (officers)", function(arg)
    arg = (arg or ""):lower()
    if arg == "on" or arg == "off" then
        ns.db.settings.shareRoster = (arg == "on")
        ns.Print("roster sharing", arg)
    elseif arg == "send" then
        local guild = GetGuildInfo("player")
        if ns.db.rosterFullAt and guild then ns.db.rosterFullAt[guild] = 0 end
        RequestRoster()
        lastScan = -MIN_INTERVAL
        Scan()
        ns.Print(IsOfficer() and "full roster queued for Discord." or "only officers can share the roster.")
    else
        ns.Print("roster sharing:", ns.db.settings.shareRoster and "on" or "off",
            "| officer:", IsOfficer() and "yes" or "no")
    end
end)
