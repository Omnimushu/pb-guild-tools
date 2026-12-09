-- "New event" / "New raid" window: make a guild event in game. It's shared with
-- the guild's addons, posted in Discord and, if ticked, put on the game's calendar.
-- Times are this PC's local time (the same clock the Events list shows).
local _, ns = ...

local Form = {}
ns.EventForm = Form

local DAYS = 42
local SIZES = { 10, 20, 40 }
local win

local function DayOptions()
    local opts, base = {}, date("*t")
    for i = 0, DAYS - 1 do
        local t = time({ year = base.year, month = base.month, day = base.day + i, hour = 12 })
        local d = date("*t", t)
        local text = i == 0 and "Today" or i == 1 and "Tomorrow" or date("%a %d %b", t)
        opts[#opts + 1] = { text = text, value = string.format("%04d-%02d-%02d", d.year, d.month, d.day) }
    end
    return opts
end

-- "20:00", "20.30", "8", "830" -> hour, minute
function Form.ParseTime(text)
    text = strtrim(text or "")
    local h, m = text:match("^(%d%d?)[:%.](%d%d)$")
    if not h then h, m = text:match("^(%d%d?)(%d%d)$") end
    if not h then h, m = text:match("^(%d%d?)$"), "0" end
    h, m = tonumber(h), tonumber(m)
    if not h or h > 23 or m > 59 then return nil end
    return h, m
end

-- day "YYYY-MM-DD" + "20:00" -> unix time (local clock)
function Form.When(day, timeText)
    local y, mo, d = (day or ""):match("^(%d+)-(%d+)-(%d+)$")
    local h, m = Form.ParseTime(timeText)
    if not y or not h then return nil end
    return time({ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = h, min = m, sec = 0 })
end

local function Build()
    local UI = ns.UI
    local f = UI.Window("PBGuildToolsEventForm", 380, 330, "New guild event")
    local y = -36
    local function Row(label)
        local l = UI.Label(f, label, "GameFontNormalSmall")
        l:SetPoint("TOPLEFT", 18, y - 4)
        local at = y
        y = y - 30
        return at, l
    end

    local at = Row("Title")
    f.titleBox = UI.EditBox(f, 250, false, ns.EVENT_LIMITS.title)
    f.titleBox:SetPoint("TOPLEFT", 100, at)

    at = Row("Type")
    f.kind = UI.Dropdown(f, 120, function()
        return { { text = "Event", value = "event" }, { text = "Raid", value = "raid" } }
    end, function() Form.Layout() end)
    f.kind:SetPoint("TOPLEFT", 96, at + 2)

    at = Row("Day")
    f.day = UI.Dropdown(f, 140, DayOptions, function() end)
    f.day:SetPoint("TOPLEFT", 96, at + 2)
    f.timeBox = UI.EditBox(f, 50, false, 5)
    f.timeBox:SetPoint("LEFT", f.day, "RIGHT", 14, 0)
    local hint = UI.Label(f, "(your time)", "GameFontDisableSmall")
    hint:SetPoint("LEFT", f.timeBox, "RIGHT", 6, 0)

    local sizeLabel
    at, sizeLabel = Row("Size")
    f.size = UI.Dropdown(f, 70, function()
        local o = {}
        for _, n in ipairs(SIZES) do o[#o + 1] = { text = tostring(n), value = n } end
        return o
    end, function() end)
    f.size:SetPoint("TOPLEFT", 96, at + 2)
    f.teamText = UI.Label(f, "Team", "GameFontNormalSmall")
    f.teamText:SetPoint("LEFT", f.size, "RIGHT", 16, 0)
    f.team = UI.EditBox(f, 110, false, ns.EVENT_LIMITS.team)
    f.team:SetPoint("LEFT", f.teamText, "RIGHT", 10, 0)
    f.raidRow = { sizeLabel, f.size, f.teamText, f.team }

    at = Row("Details")
    f.desc = UI.EditBox(f, 250, false, ns.EVENT_LIMITS.desc)
    f.desc:SetPoint("TOPLEFT", 100, at)

    f.cal = UI.Check(f, "Add to the in-game calendar", function() end)
    f.cal:SetPoint("TOPLEFT", 14, y - 2)
    f.calNote = UI.Label(f, "", "GameFontDisableSmall")
    f.calNote:SetPoint("TOPLEFT", 40, y - 26)
    f.calNote:SetWidth(320)

    f.error = UI.Label(f, "", "GameFontRedSmall")
    f.error:SetPoint("BOTTOMLEFT", 18, 44)
    f.error:SetWidth(340)

    local create = UI.Button(f, "Create", 100)
    create:SetPoint("BOTTOMRIGHT", -18, 14)
    create:SetScript("OnClick", function() Form.Submit() end)
    f.create = create
    local cancel = UI.Button(f, "Cancel", 80)
    cancel:SetPoint("RIGHT", create, "LEFT", -6, 0)
    cancel:SetScript("OnClick", function() f:Hide() end)
    f.titleBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    f.timeBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    return f
end

function Form.Layout()
    local raid = win.kind.value == "raid"
    for _, w in ipairs(win.raidRow) do w:SetShown(raid) end
    win.title:SetText(raid and "New raid" or "New guild event")
end

-- kind: "event" or "raid"
function Form.Open(kind)
    if not ns.CanChangeDkp() then
        ns.Print(ns.NotOfficerText("create events"))
        return nil
    end
    if not win then win = Build() end
    win.kind:SetValue(kind or "event", kind == "raid" and "Raid" or "Event")
    local days = DayOptions()
    win.day:SetValue(days[1].value, days[1].text)
    win.size:SetValue(40, "40")
    win.titleBox:SetText("")
    win.timeBox:SetText("20:00")
    win.team:SetText("")
    win.desc:SetText("")
    win.error:SetText("")
    local can = ns.Calendar and ns.Calendar.CanAdd()
    win.cal:SetChecked(can and true or false)
    win.cal:SetEnabled(can and true or false)
    win.calNote:SetText(can and "Shows on everyone's calendar in the game." or
        "Your guild rank can't make calendar events; an officer can add it later.")
    Form.Layout()
    win:Show()
    win.titleBox:SetFocus()
    return win
end

function Form.Submit()
    local at = Form.When(win.day.value, win.timeBox:GetText())
    if not at then win.error:SetText("Type the time like 20:00.") return end
    local ok, msg = ns.CreateEvent({
        title = win.titleBox:GetText(), at = at, desc = win.desc:GetText(), kind = win.kind.value,
        size = tonumber(win.size.value) or 40, team = win.team:GetText(),
        calendar = win.cal:GetChecked() and true or false,
    })
    if not ok then win.error:SetText(msg) return end
    win:Hide()
end

ns.Command("newevent", "- officers: make a guild event (goes to Discord and the in-game calendar)", function() Form.Open("event") end)
ns.Command("newraid", "- officers: make a raid with roles and signups", function() Form.Open("raid") end)
