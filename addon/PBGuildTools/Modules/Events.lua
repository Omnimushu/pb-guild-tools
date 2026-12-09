-- Events: guild events made in Discord with /event create, and signing up from game.
--
-- Events arrive from Discord through the live feed (ns.Incoming("events")):
--   { id, title, at (unix time), desc, yes = {names}, maybe = {names}, no = count, me = "yes"|"maybe"|"no"|"" }
-- SU  signup from game: e=<event id>, st=yes|maybe|no (keyed per event, so
--     changing your mind before it's sent only sends the last answer)
-- Your answers are kept in PBGuildToolsDB.signups[id] = { st, at } so they show
-- straight away, before Discord's copy comes back.
local _, ns = ...

local WORDS = {
    yes = "yes", y = "yes", signup = "yes", accept = "yes",
    maybe = "maybe", m = "maybe", tentative = "maybe",
    no = "no", n = "no", decline = "no",
}
local LABEL = { yes = "|cff33ff33signed up|r", maybe = "|cffffd100tentative|r", no = "|cffff5555declined|r" }
local REMIND_WITHIN = 24 * 3600

local function Events()
    local list = {}
    for _, ev in ipairs(ns.Incoming("events") or {}) do
        if type(ev) == "table" and ev.id and ev.at then list[#list + 1] = ev end
    end
    table.sort(list, function(a, b) return a.at < b.at end)
    return list
end

ns.UpcomingEvents = Events
ns.EventWhen = function(at) return date("%a %d %b %H:%M", at) end

local function Find(id)
    for _, ev in ipairs(Events()) do
        if ev.id == id then return ev end
    end
end

function ns.MySignup(ev)
    local mine = ns.db.signups and ns.db.signups[ev.id]
    if mine and mine.at >= ns.IncomingAt() then return mine.st end
    return ev.me ~= "" and ev.me or nil
end

local function When(at)
    local text = date("%a %d %b %H:%M", at)
    local left = at - time()
    if left > 0 and left < 86400 then
        text = text .. string.format(" (in %dh %02dm)", math.floor(left / 3600), math.floor(left % 3600 / 60))
    elseif left <= 0 then
        text = text .. " (started)"
    end
    return text
end

local function Count(t) return type(t) == "table" and #t or tonumber(t) or 0 end

local function Show(ev, detailed)
    local st = ns.MySignup(ev)
    print(string.format("  |cffffd100#%d|r %s - %s - %d going, %d tentative - you: %s",
        ev.id, ev.title or "?", When(ev.at), Count(ev.yes), Count(ev.maybe), st and LABEL[st] or "not answered"))
    if detailed then
        if ev.desc and ev.desc ~= "" then print("     " .. ev.desc) end
        if Count(ev.yes) > 0 then print("     going: " .. table.concat(ev.yes, ", ")) end
        if Count(ev.maybe) > 0 then print("     tentative: " .. table.concat(ev.maybe, ", ")) end
    end
end

ns.Command("events", "[id] - upcoming guild events from Discord", function(arg)
    local id = tonumber(arg)
    if id then
        local ev = Find(id)
        if ev then Show(ev, true) else ns.Print("no event #" .. id .. ".") end
        return
    end
    local list = Events()
    if #list == 0 then
        ns.Print(ns.Incoming() and "no upcoming events." or
            "no events yet. Officers create them here (New event) or in Discord with /event create.")
        return
    end
    ns.Print("upcoming events (sign up: " .. ns.SLASH[1] .. " signup <id> yes|maybe|no):")
    for _, ev in ipairs(list) do Show(ev) end
end)

ns.Command("signup", "<id> yes|maybe|no - answer a guild event", function(arg)
    local id, word = (arg or ""):lower():match("^#?(%d+)%s*(%a*)$")
    id = tonumber(id)
    local st = WORDS[word or ""]
    if not id or not st then
        ns.Print("usage: " .. ns.SLASH[1] .. " signup <event id> yes|maybe|no  (see " .. ns.SLASH[1] .. " events)")
        return
    end
    local ev = Find(id)
    if not ev then
        ns.Print("no event #" .. id .. ". New events arrive from Discord by themselves (the guild needs its Guild Discord channel).")
        return
    end
    ns.Signup(ev, st)
end)

-- Answer an event (used by /pbgt signup, the Events tab and Raids). role:
-- tank|healer|dps for raids (nil keeps the one Discord has).
function ns.Signup(ev, st, role)
    ns.db.signups = ns.db.signups or {}
    ns.db.signups[ev.id] = { st = st, at = time(), role = role }
    ns.Emit("SU", { e = ev.id, st = st, r = role }, "su:" .. ev.id)
    ns.Print(string.format("%s: %s%s. Discord updates when this reaches the bot.", ev.title or ("#" .. ev.id),
        LABEL[st], role and st ~= "no" and (" as " .. role) or ""))
end

---------------------------------------------------------------------------
-- Making events in game. The bot creates it, posts it in Discord and sends it
-- back (BEV with our n= nonce); until then it's listed as "sending".
--   EVN  n=nonce t=title at d=description k=event|raid sz=size tm=team cal=1
--   EVX  e=id                cancel (creator or officers)
--   RA   e=id n=name st=in|out|""   officers: accept / bench a raid signup
--   CAL  e=id                it's on the in-game guild calendar now
---------------------------------------------------------------------------
local MAX_TITLE, MAX_DESC, MAX_TEAM = 50, 80, 20
local PENDING_FOR = 15 * 60
ns.EVENT_LIMITS = { title = MAX_TITLE, desc = MAX_DESC, team = MAX_TEAM }

local function Nonce()
    return string.format("%04x%04x", math.random(0, 65535), math.random(0, 65535))
end

-- spec = { title, at, desc, kind = "event"|"raid", size, team, calendar = true|false }
-- Returns ok, message.
function ns.CreateEvent(spec)
    local title = strtrim(spec.title or ""):sub(1, MAX_TITLE)
    if title == "" then return false, "Give it a title." end
    if not spec.at or spec.at < time() + 60 then return false, "Pick a time in the future." end
    if not ns.CanChangeDkp() then return false, ns.NotOfficerText("create events") end
    if not IsInGuild() then return false, "You need to be in a guild." end
    local onCal, calMsg = false, nil
    if spec.calendar and ns.Calendar then
        onCal, calMsg = ns.Calendar.Add({ title = title, at = spec.at, desc = spec.desc, kind = spec.kind })
    end
    local n = Nonce()
    ns.Emit("EVN", { n = n, t = title, at = spec.at, d = strtrim(spec.desc or ""):sub(1, MAX_DESC),
                     k = spec.kind == "raid" and "raid" or nil, sz = spec.kind == "raid" and spec.size or nil,
                     tm = spec.kind == "raid" and strtrim(spec.team or ""):sub(1, MAX_TEAM) or nil,
                     cal = onCal and 1 or nil }, "evn:" .. n)
    ns.db.pendingEvents = ns.db.pendingEvents or {}
    ns.db.pendingEvents[n] = { title = title, at = spec.at, kind = spec.kind, sent = time() }
    local msg = string.format("%s sent to Discord; it shows here once the bot has posted it.", title)
    if spec.calendar then
        msg = msg .. (onCal and " Added to the in-game calendar." or (" Not added to the calendar: " .. (calMsg or "?") .. "."))
    end
    ns.Print(msg)
    if ns.UI then ns.UI.Refresh() end
    return true, msg
end

-- Events I made that the bot hasn't sent back yet.
function ns.PendingEvents()
    local out, known = {}, {}
    for _, ev in ipairs(Events()) do if ev.nonce then known[ev.nonce] = true end end
    for n, p in pairs(ns.db.pendingEvents or {}) do
        if known[n] or (p.sent or 0) < time() - PENDING_FOR then
            ns.db.pendingEvents[n] = nil
        else
            out[#out + 1] = p
        end
    end
    table.sort(out, function(a, b) return a.at < b.at end)
    return out
end

function ns.CanManageEvent(ev)
    return ns.CanChangeDkp() or (ev.by and ev.by == ns.PlayerName())
end

function ns.CancelEvent(ev)
    ns.Emit("EVX", { e = ev.id }, "evx:" .. ev.id)
    ns.Print(string.format("cancelling %s (Discord updates in a moment).", ev.title or ("#" .. ev.id)))
end

-- The feed's own copy of an event, to show changes before Discord confirms them.
local function Stored(id)
    local s = ns.Feed and ns.Feed.Store and ns.Feed.Store()
    return s and s.events and s.events[id]
end

local function Without(list, name)
    local out = {}
    for _, n in ipairs(list or {}) do if n:lower() ~= name:lower() then out[#out + 1] = n end end
    return out
end

-- Officers: st = "in" (accepted), "out" (bench) or "" (undecided).
function ns.SetRoster(ev, name, st)
    if not ns.CanChangeDkp() then ns.Print(ns.NotOfficerText("accept raid signups")) return end
    ns.Emit("RA", { e = ev.id, n = name, st = st }, "ra:" .. ev.id .. ":" .. name)
    local s = Stored(ev.id)
    if s then
        s.accepted, s.bench = Without(s.accepted, name), Without(s.bench, name)
        if st == "in" then table.insert(s.accepted, name) elseif st == "out" then table.insert(s.bench, name) end
    end
end

-- Someone (us) put a Discord event on the in-game calendar.
function ns.MarkOnCalendar(ev)
    ns.Emit("CAL", { e = ev.id }, "cal:" .. ev.id)
    local s = Stored(ev.id)
    if s then s.cal = true end
end

function ns.AddEventToCalendar(ev)
    if not ns.Calendar then return end
    local ok, msg = ns.Calendar.Add({ title = ev.title, at = ev.at, desc = ev.desc, kind = ev.kind })
    if ok then
        ns.MarkOnCalendar(ev)
        ns.Print((ev.title or "?") .. ": " .. (msg or "added to the in-game calendar") .. ".")
    else
        ns.Print("couldn't add it to the calendar: " .. (msg or "?") .. ".")
    end
    if ns.UI then ns.UI.Refresh() end
end

-- Login reminder for events in the next 24 hours.
local reminded = false
ns.On("PLAYER_ENTERING_WORLD", function()
    if reminded then return end
    reminded = true
    C_Timer.After(8, function()
        local soon = {}
        for _, ev in ipairs(Events()) do
            local left = ev.at - time()
            if left > 0 and left <= REMIND_WITHIN then soon[#soon + 1] = ev end
        end
        if #soon > 0 then
            ns.Print("guild events coming up:")
            for _, ev in ipairs(soon) do Show(ev) end
        end
        -- Officers who can: events from Discord that aren't on the game's calendar yet.
        if ns.Calendar and ns.Calendar.CanAdd() then
            local n = 0
            for _, ev in ipairs(Events()) do
                if ev.cal == false and ev.at > time() + 300 then n = n + 1 end
            end
            if n > 0 then
                ns.Print(n .. " guild event(s) aren't on the in-game calendar yet. Add them with the Calendar button in "
                    .. ns.SLASH[1] .. " (Events).")
            end
        end
    end)
    -- Forget answers to events that are long gone.
    if ns.db.signups then
        for id, s in pairs(ns.db.signups) do
            if type(s) ~= "table" or (s.at or 0) < time() - 30 * 86400 then ns.db.signups[id] = nil end
        end
    end
end)
