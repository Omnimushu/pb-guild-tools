-- MOTD: the message of the day set in Discord with /motd set.
--
-- Arrives through the live feed: ns.Incoming("motd") = { text, at, by }. A new one is shown
-- once at login; /pbgt motd shows it any time, and officers who can edit the
-- in-game guild MOTD can copy it there with /pbgt motd apply.
local _, ns = ...

local function Motd()
    local m = ns.Incoming("motd")
    if type(m) == "table" and type(m.text) == "string" and m.text ~= "" then return m end
end

local function ShowMotd(m)
    ns.Print("|cffffd100Discord message of the day:|r " .. m.text
        .. (m.by and m.by ~= "" and ("  |cff999999- " .. m.by .. "|r") or ""))
end

-- Show the MOTD if it's one we haven't seen (at login, and when a new one arrives).
function ns.CheckMotd()
    local m = Motd()
    if not m or (tonumber(m.at) or 0) <= (ns.db.motdSeenAt or 0) then return end
    ns.db.motdSeenAt = tonumber(m.at) or 0
    ShowMotd(m)
    if RaidNotice_AddMessage and RaidWarningFrame and ChatTypeInfo and ChatTypeInfo.RAID_WARNING then
        ns.Try(RaidNotice_AddMessage, RaidWarningFrame, m.text, ChatTypeInfo.RAID_WARNING)
    end
end

local shown = false
ns.On("PLAYER_ENTERING_WORLD", function()
    if shown then return end
    shown = true
    C_Timer.After(6, ns.CheckMotd)
end)

local function CanEdit()
    return CanEditMOTD and ns.Try(CanEditMOTD) or false
end

local function SetGuildMotd(text)
    if C_GuildInfo and C_GuildInfo.SetMOTD then
        return ns.Try(C_GuildInfo.SetMOTD, text) ~= false
    elseif GuildSetMOTD then
        ns.Try(GuildSetMOTD, text)
        return true
    end
    return false
end

ns.Command("motd", "[apply] - Discord's message of the day (apply: officers copy it to the guild MOTD)", function(arg)
    local m = Motd()
    if not m then
        ns.Print("no message of the day from Discord.")
        return
    end
    ShowMotd(m)
    if (arg or ""):lower() == "apply" then
        if not CanEdit() then
            ns.Print("you can't edit the guild message of the day.")
        elseif SetGuildMotd(m.text:sub(1, 255)) then
            ns.Print("guild message of the day updated.")
        else
            ns.Print("couldn't set the guild message of the day on this client.")
        end
    end
end)
