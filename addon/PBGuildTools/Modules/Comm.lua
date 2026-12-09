-- Comm: live updates from the game to the guild's Discord.
--
-- When an officer ticks "Separate Discord chat from Guild chat" (Guild
-- Settings -> Discord), the guild gets a "Guild Discord" channel that Blizzard
-- copies to Discord within seconds. We post short tagged lines there:
--     [GL1]QA;f=Drakeo Hirashi-PvE;q=1234;s=17;t=The Defias Brotherhood
-- The bot reads them in Discord, then deletes them; here they're hidden from
-- the chat window. (Guild chat itself can be used instead with
-- /pbgt guildsync guildchat on, for guilds without the separate channel.)
--
-- Every message carries f=<character key> and s=<unique id> so the bot can
-- drop duplicates.
local _, ns = ...

ns.TAG = "[GL1]"

local MAX_LEN = 255 - #ns.TAG
local GCHAT_INTERVAL = 2.5        -- seconds between lines (stay well under chat throttling)
local MAX_QUEUE = 200

local session = time()            -- unique ids: "<login time>.<counter>"
local counter = 0

---------------------------------------------------------------------------
-- Encoding
---------------------------------------------------------------------------
-- "|" starts a WoW escape code (the server rejects stray ones), and ; = are
-- our separators.
local function Clean(v)
    v = tostring(v == nil and "" or v)
    v = v:gsub("|", "/"):gsub("[;=\r\n]", " ")
    return v
end

-- "KIND;k1=v1;k2=v2" with keys sorted, no tag. Fields with nil values are skipped.
function ns.Encode(kind, fields)
    local parts = { Clean(kind) }
    local keys = {}
    for k in pairs(fields or {}) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
        parts[#parts + 1] = Clean(k) .. "=" .. Clean(fields[k])
    end
    local msg = table.concat(parts, ";")
    if #msg > MAX_LEN then msg = msg:sub(1, MAX_LEN) end
    return msg
end

---------------------------------------------------------------------------
-- The Guild Discord channel
---------------------------------------------------------------------------
local SendChat = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
local discordStream             -- { club, stream, name } or false (none) or nil (not looked yet)

local function GuildClubId()
    if C_Club and C_Club.GetGuildClubId then
        local id = ns.Try(C_Club.GetGuildClubId)
        if id then return id end
    end
    local guildType = Enum and Enum.ClubType and Enum.ClubType.Guild or 2
    for _, club in ipairs(C_Club and ns.Try(C_Club.GetSubscribedClubs) or {}) do
        if club.clubType == guildType then return club.clubId end
    end
end

local lookedAt = 0
local LOOK_AGAIN = 5   -- seconds: "no channel" is only believed this long (after a /reload
                       -- the game loads the channels late and doesn't announce it)

function ns.DiscordStream()
    if discordStream == nil or (discordStream == false and GetTime() - lookedAt > LOOK_AGAIN) then
        discordStream = false
        lookedAt = GetTime()
        local club = IsInGuild() and C_Club and C_Club.GetStreams and GuildClubId()
        for _, st in ipairs(club and ns.Try(C_Club.GetStreams, club) or {}) do
            if type(st.name) == "string" and st.name:lower():find("discord", 1, true) then
                discordStream = { club = club, stream = st.streamId, name = st.name }
                break
            end
        end
    end
    return discordStream or nil
end

-- Returns true if sent.
local function SendToDiscord(text)
    local ds = ns.DiscordStream()
    if ds and ns.db.settings.discordStream then
        local ok, err = pcall(C_Club.SendMessage, ds.club, ds.stream, text)
        if ok then return true end
        ns.lastDiscordError = tostring(err)
    end
    if ns.db.settings.guildChat and IsInGuild() then
        ns.Try(SendChat, text, "GUILD")
        return true
    end
    return false
end

-- Can we send right now?
local function CanSend()
    if not IsInGuild() then return false end
    return (ns.db.settings.discordStream and ns.DiscordStream() ~= nil) or ns.db.settings.guildChat or false
end

---------------------------------------------------------------------------
-- Send queue.
--
-- The game only lets addons post to the Guild Discord channel straight from
-- a key press or click; a line sent from a timer or an event is silently
-- dropped (verified on Forever 2026-12-09). So updates wait here and go out
-- one at a time as the player plays: each key press lets the next line out,
-- at most one every GCHAT_INTERVAL seconds.
---------------------------------------------------------------------------
local queue = {}
local lastSent = 0

-- Call only from a key press, click or slash command.
local function SendNext()
    if #queue == 0 or GetTime() - lastSent < GCHAT_INTERVAL or not CanSend() then return end
    local item = table.remove(queue, 1)
    lastSent = GetTime()
    SendToDiscord(ns.TAG .. item.msg)
end
ns.SendQueuedLine = SendNext

local function Queue(msg, key)
    if not IsInGuild() then return end
    if key then
        for _, item in ipairs(queue) do
            if item.key == key then item.msg = msg return end
        end
    end
    if #queue >= MAX_QUEUE then table.remove(queue, 1) end
    queue[#queue + 1] = { key = key, msg = msg }
end

function ns.GuildChatQueueSize() return #queue end

-- Lines still waiting at logout or /reload are saved and go out next time.
-- (The lines carry their character's name, so another character can send them.)
ns.OnReady(function()
    local saved = type(ns.db.sendQueue) == "table" and ns.db.sendQueue or {}
    for _, item in ipairs(queue) do saved[#saved + 1] = item end
    while #saved > MAX_QUEUE do table.remove(saved, 1) end
    queue = saved
    ns.db.sendQueue = queue
    -- A new install has nothing that was lost (see below).
    if ns.db.resentAfterKeyFix == nil and next(ns.db.chars or {}) == nil then
        ns.db.resentAfterKeyFix = true
    end
end)

-- Before 1.0.1 every update sent from a timer was dropped by the game, but
-- marked as sent. Send everything once so the bot gets what it missed.
ns.On("PLAYER_ENTERING_WORLD", function()
    if ns.db.resentAfterKeyFix or not IsInGuild() then return end
    ns.db.resentAfterKeyFix = true
    C_Timer.After(15, ns.ResendAll)
end)

-- An invisible frame that sees every key press and passes it on to the game
-- untouched (propagating), so key presses can carry our lines out.
-- SetPropagateKeyboardInput can't be called in combat: the frame only takes
-- keyboard input once propagation is on, so it never swallows a key.
local keys = CreateFrame("Frame", nil, UIParent)
local listening = false
local function ListenToKeys()
    if listening then return true end
    if not (keys.SetPropagateKeyboardInput and keys.EnableKeyboard) then return true end
    if InCombatLockdown and InCombatLockdown() then return false end
    if not pcall(keys.SetPropagateKeyboardInput, keys, true) then return false end
    -- Blocked calls don't always raise an error: check before taking keys.
    if keys.GetPropagateKeyboardInput and not keys:GetPropagateKeyboardInput() then return false end
    keys:EnableKeyboard(true)
    keys:SetScript("OnKeyDown", function() SendNext() end)
    listening = true
    return true
end
if not ListenToKeys() then
    ns.On("PLAYER_REGEN_ENABLED", ListenToKeys)   -- loaded in combat: try again after it
end

-- Look for the channel again when the game loads or changes the guild's channels.
for _, ev in ipairs({ "CLUB_STREAMS_LOADED", "CLUB_STREAM_ADDED", "CLUB_STREAM_REMOVED",
                      "CLUB_STREAM_UPDATED", "PLAYER_GUILD_UPDATE", "INITIAL_CLUBS_LOADED" }) do
    ns.On(ev, function() discordStream = nil end)
end

-- Hide our lines in chat (everyone with the addon), including the ones other
-- members send.
-- /pbgt chatdebug: what the filter and the chat events actually see.
local chatSeen = {}
local function Describe(v)
    if issecretvalue and issecretvalue(v) then return "secret" end
    if type(v) ~= "string" then return type(v) end
    local ok, s = pcall(string.sub, v, 1, 12)
    return ok and ("\"" .. s:gsub("|", "/") .. "\"") or "unreadable"
end
local function Note(where, msg)
    chatSeen[where] = { n = (chatSeen[where] and chatSeen[where].n or 0) + 1, last = Describe(msg) }
end

local function HideTagged(_, event, msg)
    Note("filter " .. tostring(event), msg)
    if issecretvalue and issecretvalue(msg) then return false end   -- can't be read: leave it
    local ok, hit = pcall(string.find, msg, ns.TAG, 1, true)
    if ok and hit == 1 then return true end
end
for _, ev in ipairs({ "CHAT_MSG_GUILD_DISCORD", "CHAT_MSG_COMMUNITIES_CHANNEL", "CHAT_MSG_GUILD", "CHAT_MSG_CHANNEL",
                      "CHAT_MSG_SYSTEM" }) do
    ns.On(ev, function(_, a1) Note("event " .. ev, a1) end)
end
-- A club message: can its text be read?
ns.On("CLUB_MESSAGE_ADDED", function(_, club, stream, msgId)
    Note("event CLUB_MESSAGE_ADDED", club)
    if not (C_Club and C_Club.GetMessageInfo) then Note("GetMessageInfo", nil) return end
    local ok, info = pcall(C_Club.GetMessageInfo, club, stream, msgId)
    if not ok then Note("GetMessageInfo error", info) return end
    Note("GetMessageInfo content", type(info) == "table" and info.content or info)
end)

-- Capture every event for a few seconds around a test line, to find the one
-- the chat window shows Guild Discord lines with.
local NOISY = { COMBAT_LOG_EVENT_UNFILTERED = true, UPDATE_MOUSEOVER_UNIT = true, CURSOR_CHANGED = true,
                SPELL_UPDATE_COOLDOWN = true, ACTIONBAR_UPDATE_COOLDOWN = true, BAG_UPDATE_COOLDOWN = true,
                MODIFIER_STATE_CHANGED = true, GLOBAL_MOUSE_DOWN = true, GLOBAL_MOUSE_UP = true }
local capture = CreateFrame("Frame")
local captured
capture:SetScript("OnEvent", function(_, event, a1, a2)
    if not captured or NOISY[event] or event:find("^UNIT_") or event:find("^NAME_PLATE") then return end
    local e = captured[event] or { n = 0 }
    captured[event] = e
    e.n = e.n + 1
    if not e.a1 then e.a1, e.a2 = Describe(a1), Describe(a2) end
end)

ns.Command("chatdebug", "- find which events Guild Discord lines arrive through (sends a test line)", function()
    ns.Print("filter attached:", ns.hidingLines and "yes" or "no",
        "| secret values:", issecretvalue and "yes" or "no")
    local ds = ns.DiscordStream()
    if not ds then ns.Print("no Guild Discord channel found.") return end
    captured = {}
    pcall(capture.RegisterAllEvents, capture)
    local text = ns.TAG .. ns.Encode("TEST", { f = ns.CharKey(), s = "d" .. time(), at = time() })
    pcall(C_Club.SendMessage, ds.club, ds.stream, text)
    ns.Print("test line sent; listening for 4 seconds...")
    C_Timer.After(4, function()
        pcall(capture.UnregisterAllEvents, capture)
        local keys = {}
        for k in pairs(chatSeen) do keys[#keys + 1] = k end
        table.sort(keys)
        for _, k in ipairs(keys) do
            print(string.format("   %s: %d, last %s", k, chatSeen[k].n, chatSeen[k].last))
        end
        local names = {}
        for k in pairs(captured) do names[#names + 1] = k end
        table.sort(names)
        print("   events in those 4 seconds:")
        for _, k in ipairs(names) do
            local e = captured[k]
            print(string.format("     %s x%d (%s, %s)", k, e.n, e.a1, e.a2))
        end
        captured = nil
    end)
end)

-- Newer clients moved ChatFrame_AddMessageEventFilter into ChatFrameUtil.
local addFilter = ChatFrame_AddMessageEventFilter
    or (ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter)
ns.hidingLines = false
if addFilter then
    -- Forever shows the Guild Discord channel with CHAT_MSG_GUILD_DISCORD (seen 2026-12-09).
    for _, ev in ipairs({ "CHAT_MSG_GUILD_DISCORD", "CHAT_MSG_GUILD", "CHAT_MSG_COMMUNITIES_CHANNEL" }) do
        if pcall(addFilter, ev, HideTagged) then ns.hidingLines = true end
    end
end

---------------------------------------------------------------------------
-- Public: send a live update
---------------------------------------------------------------------------
-- kind: short message type ("QA", "QP", "CH", ...); fields: table; key:
-- optional, newer messages with the same key replace queued older ones.
function ns.Emit(kind, fields, key)
    if not ns.db.settings.liveEnabled then return end
    counter = counter + 1
    fields = fields or {}
    fields.f = ns.CharKey()
    fields.s = session .. "." .. counter
    Queue(ns.Encode(kind, fields), key)
end

---------------------------------------------------------------------------
-- Linking to Discord
---------------------------------------------------------------------------
-- Linking one character links every character on this WoW account (the bot
-- matches them by the account id sent with CH), so members do this once.
-- Usually not even that: the bot links people automatically from the Discord
-- account Blizzard shows on their lines.
local function SendLink(code)
    code = (code or ""):upper():gsub("[^A-Z0-9]", "")
    if #code < 4 then
        ns.Print("that doesn't look like a link code. Type /link in your guild's Discord to get one.")
        return
    end
    ns.Emit("LINK", { code = code, a = ns.AccountId() })
    ns.db.linkSent = true
    if CanSend() then
        ns.Print("link code sent. You'll get a Discord DM in a few seconds. Your alts link automatically.")
    else
        ns.Print("link code saved; it's sent as soon as your guild's Guild Discord channel is available "
            .. "(an officer turns it on in Guild Settings -> Discord).")
    end
end

local function PopupEditBox(popup)
    return popup.editBox or popup.EditBox or (popup.GetEditBox and popup:GetEditBox())
end

StaticPopupDialogs["PBGUILDTOOLS_LINK"] = {
    text = "|cff33ccffPB Guild Tools|r\n\nIn your guild's Discord, type |cffffd100/link|r\nand paste the code here:",
    button1 = "Link",
    button2 = "Later",
    hasEditBox = true,
    maxLetters = 12,
    OnShow = function(self)
        local eb = PopupEditBox(self)
        if eb then eb:SetText("") eb:SetFocus() end
    end,
    OnAccept = function(self)
        local eb = PopupEditBox(self)
        SendLink(eb and eb:GetText())
    end,
    EditBoxOnEnterPressed = function(self)
        local popup = self:GetParent()
        SendLink(self:GetText())
        popup:Hide()
    end,
    EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

ns.Command("link", "[code] - link to your Discord account (once per WoW account; get the code with /link in Discord)", function(code)
    if code and code ~= "" then
        SendLink(code)
    else
        StaticPopup_Show("PBGUILDTOOLS_LINK")
    end
end)

-- First login with PB Guild Tools: explain how to link (once per WoW account).
ns.On("PLAYER_ENTERING_WORLD", function()
    if ns.db.linkSent or ns.db.linkHintShown or not IsInGuild() then return end
    C_Timer.After(12, function()
        if ns.db.linkSent or ns.db.linkHintShown then return end
        ns.db.linkHintShown = true
        ns.Print("connect your characters to your guild's Discord: type |cffffd100/link|r in Discord, then "
            .. "|cffffd100" .. ns.SLASH[1] .. " link|r here and paste the code. Only needed once.")
    end)
end)

---------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------
ns.Command("guildsync", "on | off | test | resend - live updates to Discord through the Guild Discord channel", function(arg)
    arg = (arg or ""):lower()
    if arg == "on" or arg == "off" then ns.db.settings.discordStream = (arg == "on") end
    if arg == "guildchat on" or arg == "guildchat off" then ns.db.settings.guildChat = (arg == "guildchat on") end
    discordStream = nil
    local ds = ns.DiscordStream()
    if arg == "resend" then
        ns.ResendAll()
        ns.Print("sending all your characters' data to Discord again (a line every few seconds while you play).")
        return
    end
    if arg == "test later" then
        -- Same as test, but from a timer like real updates: shows whether the game
        -- only lets this channel be used straight from a key press or click.
        if not ds then ns.Print("no Guild Discord channel found.") return end
        ns.Print("sending a test line from a timer in 3 seconds...")
        C_Timer.After(3, function()
            local text = ns.TAG .. ns.Encode("TEST", { f = ns.CharKey(), s = "l" .. time(), at = time(), later = 1 })
            local ok, err = pcall(C_Club.SendMessage, ds.club, ds.stream, text)
            ns.Print(ok and "timer test line handed to the game. Does it show in Discord?"
                or ("the game refused the timer line: " .. tostring(err)))
        end)
        return
    end
    if arg == "test" then
        local text = ns.TAG .. ns.Encode("TEST", { f = ns.CharKey(), s = "t" .. time(), at = time() })
        if not ds then
            ns.Print("no Guild Discord channel found. An officer ticks \"Separate Discord chat from Guild "
                .. "chat\" in Guild Settings -> Discord Settings.")
            return
        end
        local ok, err = pcall(C_Club.SendMessage, ds.club, ds.stream, text)
        ns.Print(ok and ("test line sent to " .. ds.name .. ". It should show in Discord, then vanish.")
            or ("the game refused: " .. tostring(err)))
        return
    end
    SendNext()
    ns.Print("live updates through", ds and ("the " .. ds.name .. " channel:") or "Guild Discord (not found):",
        ns.db.settings.discordStream and "on" or "off", "| through guild chat:",
        ns.db.settings.guildChat and "on" or "off", "| waiting to send:", #queue, "| hiding [GL1] lines:", ns.hidingLines and "yes" or "NO")
    if ns.lastDiscordError then print("   last error: " .. ns.lastDiscordError) end
end)

-- "/pbgt chatinfo": every chat channel and guild/community stream this client
-- knows, for when the Guild Discord channel isn't found.
ns.Command("chatinfo", "- list chat channels and guild/community streams (Discord link troubleshooting)", function()
    ns.Print("chat channels:")
    local list = GetChannelList and { GetChannelList() } or {}
    for i = 1, #list, 3 do
        print(string.format("   /%s %s", tostring(list[i]), tostring(list[i + 1])))
    end
    if not (C_Club and C_Club.GetSubscribedClubs) then
        print("   (no C_Club on this client)")
        return
    end
    ns.Print("guild and communities:")
    for _, club in ipairs(ns.Try(C_Club.GetSubscribedClubs) or {}) do
        print(string.format("   club %s \"%s\" type %s", tostring(club.clubId), tostring(club.name),
            tostring(club.clubType)))
        for _, st in ipairs(ns.Try(C_Club.GetStreams, club.clubId) or {}) do
            local extra = {}
            for k, v in pairs(st) do
                if k ~= "name" and k ~= "streamId" and k ~= "streamType" and type(v) ~= "table" then
                    extra[#extra + 1] = k .. "=" .. tostring(v)
                end
            end
            table.sort(extra)
            print(string.format("      stream %s \"%s\" type %s %s", tostring(st.streamId), tostring(st.name),
                tostring(st.streamType), table.concat(extra, " ")))
        end
    end
end)
