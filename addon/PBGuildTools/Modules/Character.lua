-- Basic character snapshot (saved, and sent to Discord live as CH) so
-- Discord's /whois and /alts can show it.
local _, ns = ...

-- Forever reports 0 gold while logging in and out, so 0 only counts when it
-- comes from an actual money change (PLAYER_MONEY).
local function Snapshot(event)
    local key = ns.CharKey()
    local c = ns.db.chars[key] or {}
    ns.db.chars[key] = c

    local _, classFile = UnitClass("player")
    local _, raceFile = UnitRace("player")
    local guildName, guildRank, guildRankIndex = GetGuildInfo("player")

    c.name = ns.PlayerName()
    c.realm = ns.RealmName()
    c.class = classFile
    c.race = raceFile
    c.level = UnitLevel("player")
    c.faction = UnitFactionGroup("player")
    c.guild = guildName
    c.guildRank = guildRank
    c.guildRankIndex = guildRankIndex
    c.zone = GetRealZoneText()
    local money = GetMoney()
    if event == "PLAYER_MONEY" or (money and money > 0) or c.money == nil then c.money = money end
    c.lastSeen = time()
end
ns.SnapshotCharacter = Snapshot

-- Live: who this character is, so Discord can show class/level next to quests.
local function SendCharacter()
    Snapshot()
    local c = ns.db.chars[ns.CharKey()]
    ns.Emit("CH", {
        n = c.name, cl = c.class, r = c.race, l = c.level,
        g = c.guild, gr = c.guildRank, gri = c.guildRankIndex, z = c.zone,
        a = ns.AccountId(),
    }, "ch")
end

ns.On("PLAYER_ENTERING_WORLD", function()
    Snapshot()
    C_Timer.After(5, SendCharacter)
end)
ns.On("PLAYER_LEVEL_UP", function() C_Timer.After(1, SendCharacter) end)
ns.OnResendAll(SendCharacter)
-- Guild info arrives a moment after joining a guild: look again shortly after.
ns.On("PLAYER_GUILD_UPDATE", function(event)
    Snapshot(event)
    C_Timer.After(3, Snapshot)
end)
ns.On("ZONE_CHANGED_NEW_AREA", Snapshot)
ns.On("PLAYER_MONEY", Snapshot)
ns.On("PLAYER_LOGOUT", Snapshot)
