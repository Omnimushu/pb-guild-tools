-- Main window: the guild logo minimap button opens it. Sections down the left
-- (modules add more with ns.UI.AddTab). Uses the game's own window frame where
-- the client has it, and opens beside the game's windows (setting dockWindow).
local _, ns = ...

local UI = {}
ns.UI = UI

local FW, FH = 740, 620                 -- whole window
local SIDEBAR = 150                     -- section buttons down the left
local HEADER = 74                       -- logo + guild name
local FOOTER = 26                       -- status line
local W = FW - SIDEBAR - 16             -- width of a section's panel (tabs lay out against this)
UI.CW = W
local LOGO = 256                       -- ns.Logo size: the guild's logo, or the robot
local WHITE = "Interface\\Buttons\\WHITE8X8"
UI.ACCENT = { 0.62, 0.48, 0.92 }        -- violet, used for borders and the selected section

-- Icons for the sidebar (any icon a module doesn't name gets the gear).
local ICONS = {
    events = "Interface\\Icons\\INV_Misc_PocketWatch_01",
    dkp = "Interface\\Icons\\INV_Misc_Coin_02",
    members = "Interface\\Icons\\INV_Misc_Head_Human_01",
    chars = "Interface\\Icons\\INV_Misc_Bag_10",
    profs = "Interface\\Icons\\Trade_BlackSmithing",
    kos = "Interface\\Icons\\INV_Misc_Bone_HumanSkull_01",
    settings = "Interface\\Icons\\INV_Misc_Gear_01",
}

---------------------------------------------------------------------------
-- Building blocks (shared with DkpWindow.lua and later tabs)
---------------------------------------------------------------------------
function UI.Label(parent, text, template)
    local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontNormalSmall")
    fs:SetText(text or "")
    fs:SetJustifyH("LEFT")
    return fs
end

function UI.Button(parent, text, width, height)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, height or 22)
    b:SetText(text)
    return b
end

function UI.EditBox(parent, width, numeric, maxLetters)
    local e = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    e:SetSize(width, 20)
    e:SetAutoFocus(false)
    e:SetMaxLetters(maxLetters or (numeric and 6 or 100))
    if numeric then e:SetNumeric(true) end
    e:SetScript("OnEscapePressed", e.ClearFocus)
    e:SetScript("OnEnterPressed", e.ClearFocus)
    return e
end

function UI.Check(parent, text, onClick)
    local c = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    c:SetSize(24, 24)
    c.label = UI.Label(parent, text, "GameFontHighlight")
    c.label:SetPoint("LEFT", c, "RIGHT", 2, 0)
    c.label:SetWidth(W - 80)                  -- long text wraps instead of leaving the window
    if c.label.SetWordWrap then c.label:SetWordWrap(true) end
    c:SetScript("OnClick", function(self) onClick(self:GetChecked() and true or false) end)
    return c
end

function UI.ClassColor(class)
    local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if c then return c.r, c.g, c.b end
    return 1, 1, 1
end

-- Dark background with a thin accent border (every PB Guild Tools window).
function UI.Skin(f, alpha)
    if not f.SetBackdrop then return end
    f:SetBackdrop({ bgFile = WHITE, edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                    tile = false, edgeSize = 14, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    f:SetBackdropColor(0.05, 0.045, 0.07, alpha or 0.96)
    f:SetBackdropBorderColor(UI.ACCENT[1], UI.ACCENT[2], UI.ACCENT[3], 0.9)
end

-- A flat coloured rectangle.
function UI.Fill(parent, r, g, b, a, layer)
    local t = parent:CreateTexture(nil, layer or "BACKGROUND")
    t:SetTexture(WHITE)
    t:SetVertexColor(r, g, b, a)
    return t
end

-- Column headings with a line under them: heads = { { "Name", x }, ... }.
function UI.Columns(parent, heads, y)
    for _, h in ipairs(heads) do
        local l = UI.Label(parent, h[1], "GameFontNormalSmall")
        l:SetPoint("TOPLEFT", h[2], y)
    end
    local line = UI.Fill(parent, UI.ACCENT[1], UI.ACCENT[2], UI.ACCENT[3], 0.35, "ARTWORK")
    line:SetPoint("TOPLEFT", 12, y - 13)
    line:SetPoint("TOPRIGHT", -12, y - 13)
    line:SetHeight(1)
end

-- A right-click style menu: items = { { text = ..., fn = ... } or { title = ... } }.
-- Uses the game's menu; without it, the first item runs.
function UI.Menu(owner, items)
    if MenuUtil and MenuUtil.CreateContextMenu then
        MenuUtil.CreateContextMenu(owner, function(_, root)
            for _, it in ipairs(items) do
                if it.title then root:CreateTitle(it.title) else root:CreateButton(it.text, it.fn) end
            end
        end)
        return
    end
    for _, it in ipairs(items) do
        if it.fn then return it.fn() end
    end
end

-- A button that picks one of several options. options() returns
-- { { text = "All classes", value = "" }, ... }; onPick(value) runs on a pick.
function UI.Dropdown(parent, width, options, onPick)
    local b = UI.Button(parent, "", width, 22)
    b.value = ""
    function b:SetValue(value, text)
        self.value = value
        self:SetText(text)
    end
    local function pick(o)
        b:SetValue(o.value, o.text)
        onPick(o.value)
    end
    b:SetScript("OnClick", function(self)
        local opts = options()
        if MenuUtil and MenuUtil.CreateContextMenu then
            local items = {}
            for _, o in ipairs(opts) do items[#items + 1] = { text = o.text, fn = function() pick(o) end } end
            UI.Menu(self, items)
        elseif #opts > 0 then                     -- no menus on this client: click cycles
            local i = 1
            for k, o in ipairs(opts) do if o.value == self.value then i = k % #opts + 1 end end
            pick(opts[i])
        end
    end)
    return b
end

-- A window frame with a title bar, close button, drag, Esc to close.
function UI.Window(name, width, height, title)
    local f = CreateFrame("Frame", name, UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    UI.Skin(f)
    local bar = UI.Fill(f, UI.ACCENT[1], UI.ACCENT[2], UI.ACCENT[3], 0.18, "BORDER")
    bar:SetPoint("TOPLEFT", 4, -4)
    bar:SetPoint("TOPRIGHT", -4, -4)
    bar:SetHeight(20)
    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 1, 1)
    f.close = close
    f:SetSize(width, height)
    f:SetPoint("CENTER")
    f:SetFrameStrata("HIGH")
    f:SetToplevel(true)                 -- clicking it brings it to the front
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    if UISpecialFrames then table.insert(UISpecialFrames, name) end
    local t = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    t:SetPoint("TOP", 0, -8)
    t:SetText(title or "")
    f.title = t
    f:Hide()
    return f
end

-- A scrolling list of fixed rows. opts: rows, rowHeight, top (y offset),
-- build(row), update(row, item). list:SetItems(items) redraws it.
function UI.List(parent, opts)
    local list = { items = {}, offset = 0, rows = {} }
    local width = opts.width or (W - 40)
    for i = 1, opts.rows do
        local row = CreateFrame("Button", nil, parent)
        row:SetSize(width, opts.rowHeight)
        row:SetPoint("TOPLEFT", 14, opts.top - (i - 1) * opts.rowHeight)
        if opts.highlight ~= false then
            row:SetHighlightTexture(WHITE)
            local hl = row:GetHighlightTexture()
            if hl then hl:SetVertexColor(UI.ACCENT[1], UI.ACCENT[2], UI.ACCENT[3], 0.18) end
        end
        if i % 2 == 0 then                       -- zebra stripes
            local stripe = UI.Fill(row, 1, 1, 1, 0.035)
            stripe:SetAllPoints()
        end
        opts.build(row)
        list.rows[i] = row
    end
    function list:Redraw()
        self.offset = math.max(0, math.min(self.offset, #self.items - opts.rows))
        for i, row in ipairs(self.rows) do
            local item = self.items[self.offset + i]
            row.item = item
            if item then
                opts.update(row, item)
                row:Show()
            else
                row:Hide()
            end
        end
    end
    function list:SetItems(items)
        self.items = items or {}
        self:Redraw()
    end
    parent:EnableMouseWheel(true)
    parent:SetScript("OnMouseWheel", function(_, delta)
        list.offset = list.offset - delta * 3
        list:Redraw()
    end)
    return list
end

---------------------------------------------------------------------------
-- Window and tabs
---------------------------------------------------------------------------
local frame
local tabs, order = {}, {}           -- tabs[id] = { id, label, order, build, panel, button, badge }
local current
local top = HEADER                   -- where the sidebar and sections start (less with the game's frame)

-- Modules register sections: build(panel) runs the first time it's shown,
-- refresh(panel) every time it's shown. icon: optional texture path.
function UI.AddTab(id, label, sortKey, build, refresh, panelName, icon)
    tabs[id] = { id = id, label = label, order = sortKey, build = build, refresh = refresh, panelName = panelName,
                 icon = icon or ICONS[id] }
    order[#order + 1] = id
    table.sort(order, function(a, b) return tabs[a].order < tabs[b].order end)
end

-- A small count next to a section's name (nil or 0 hides it). fn() is asked
-- whenever the window opens or UI.UpdateBadges() runs.
function UI.SetBadge(id, fn)
    if tabs[id] then tabs[id].badge = fn end
end

function UI.UpdateBadges()
    for _, t in pairs(tabs) do
        if t.button then
            local n = t.badge and ns.Try(t.badge)
            t.button.badge:SetText((n and n ~= 0 and n ~= "") and tostring(n) or "")
        end
    end
end

local function GuildTitle()
    local guild = IsInGuild() and GetGuildInfo("player")
    return guild or ns.NAME
end

local function Select(id)
    local tab = tabs[id] or tabs[order[1]]
    if not tab then return end
    for _, t in pairs(tabs) do
        if t.panel and t ~= tab then t.panel:Hide() end
        if t.button then t.button:SetSelected(t == tab) end
    end
    if not tab.panel then
        local p = CreateFrame("Frame", tab.panelName, frame)
        p:SetPoint("TOPLEFT", SIDEBAR + 8, -top - 4)
        p:SetPoint("BOTTOMRIGHT", -8, FOOTER)
        p:SetFrameLevel(frame:GetFrameLevel() + 10)      -- above the inset borders
        tab.panel = p
        tab.build(p)
    end
    current = tab.id
    tab.panel:Show()
    if tab.refresh then tab.refresh(tab.panel) end
    ns.db.lastTab = tab.id
end

-- One section button in the sidebar: icon, name, badge; accent stripe when selected.
local function SideButton(parent, tab, y)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(SIDEBAR - 12, 30)
    b:SetPoint("TOPLEFT", 7, y)
    b:SetFrameLevel(parent:GetFrameLevel() + 10)
    b.bg = UI.Fill(b, UI.ACCENT[1], UI.ACCENT[2], UI.ACCENT[3], 0.22)
    b.bg:SetAllPoints()
    b.stripe = UI.Fill(b, UI.ACCENT[1], UI.ACCENT[2], UI.ACCENT[3], 1, "ARTWORK")
    b.stripe:SetPoint("TOPLEFT")
    b.stripe:SetPoint("BOTTOMLEFT")
    b.stripe:SetWidth(3)
    b:SetHighlightTexture(WHITE)
    local hl = b:GetHighlightTexture()
    if hl then hl:SetVertexColor(1, 1, 1, 0.06) end
    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(tab.icon or ICONS.settings)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)     -- trim the icon border
    icon:SetSize(20, 20)
    icon:SetPoint("LEFT", 10, 0)
    b.label = UI.Label(b, tab.label, "GameFontHighlight")
    b.label:SetPoint("LEFT", icon, "RIGHT", 8, 0)
    b.badge = UI.Label(b, "", "GameFontNormalSmall")
    b.badge:SetPoint("RIGHT", -8, 0)
    b.badge:SetJustifyH("RIGHT")
    function b:SetSelected(on)
        self.bg:SetShown(on)
        self.stripe:SetShown(on)
        if on then self.label:SetTextColor(1, 0.82, 0) else self.label:SetTextColor(0.9, 0.9, 0.9) end
    end
    b:SetSelected(false)
    b:SetScript("OnClick", function() Select(tab.id) end)
    return b
end

-- "12 online · 85 members"
local function GuildCounts()
    if not IsInGuild() then return "Not in a guild" end
    local total, online = ns.Try(GetNumGuildMembers)
    if not total or total == 0 then return "" end
    return string.format("|cff33ff33%d online|r  ·  %d members", online or 0, total)
end

-- Is a frame template known to this client? (Asking first: a failed CreateFrame
-- would still leave a half-made window under our name.)
local function HasTemplate(name)
    if C_XMLUtil and C_XMLUtil.GetTemplateInfo then
        local ok, info = pcall(C_XMLUtil.GetTemplateInfo, name)
        return ok and info ~= nil
    end
    return false
end

-- A darker box with the game's inset border (as in the Professions window).
local function Inset(parent)
    local box
    if HasTemplate("InsetFrameTemplate") then
        box = CreateFrame("Frame", nil, parent, "InsetFrameTemplate")
    else
        box = CreateFrame("Frame", nil, parent)
        local bg = UI.Fill(box, 0, 0, 0, 0.35, "BACKGROUND")
        bg:SetAllPoints()
    end
    box:SetFrameLevel(parent:GetFrameLevel() + 2)
    return box
end

-- The game's own window: stone border, title bar, round portrait, close
-- button. Nil if this client hasn't got it (then our own dark window is used).
local function GameWindow(name)
    if not HasTemplate("PortraitFrameTemplate") then return nil end
    local ok, f = pcall(CreateFrame, "Frame", name, UIParent, "PortraitFrameTemplate")
    if not (ok and f and f.SetTitle) then return nil end
    f:SetSize(FW, FH)
    f:SetPoint("CENTER")
    f:SetFrameStrata("MEDIUM")                          -- same layer as the game's windows
    f:SetToplevel(true)
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    if f.SetPortraitToAsset then
        ns.WatchLogo(LOGO, function(path) pcall(f.SetPortraitToAsset, f, path) end)
    end
    if UISpecialFrames then table.insert(UISpecialFrames, name) end
    f:Hide()
    return f
end

---------------------------------------------------------------------------
-- Opening beside the game's windows
-- The game lines its windows up from the left (character, spellbook, ...).
-- We don't join that queue (that would mean changing the game's own tables);
-- we only look at which of its windows are open and sit to the right of them.
---------------------------------------------------------------------------
local PANEL_AREAS = { "left", "center", "right", "doublewide" }

function UI.Docked()
    return ns.db.settings.dockWindow ~= false
end

-- The right-most open game window, if any.
local function OpenGamePanel()
    if type(GetUIPanel) ~= "function" then return nil end
    local best, bestRight
    for _, area in ipairs(PANEL_AREAS) do
        local ok, p = pcall(GetUIPanel, area)
        if ok and type(p) == "table" and p ~= frame and p.IsShown and p:IsShown() then
            local r = p:GetRight()
            if r and (not bestRight or r > bestRight) then best, bestRight = p, r end
        end
    end
    return best
end

local GAP = 6                -- space between the game's window and ours
local MAX_STICK_OUT = 150    -- ignore bits further out than this (they're separate windows)

-- The right edge of a game window, counting what sticks out of it (the
-- Professions book's icon tabs, for one), two levels of child frames deep.
local function OuterRight(f, edge, limit, depth, ...)
    for i = 1, select("#", ...) do
        local c = select(i, ...)
        if c and c.IsVisible and c:IsVisible() then
            local r = c:GetRight()
            if r and r > edge and r <= limit then edge = r end
            if depth > 1 and c.GetChildren then edge = OuterRight(c, edge, limit, depth - 1, c:GetChildren()) end
        end
    end
    return edge
end

function UI.PanelRight(p)
    local right = p:GetRight()
    if not right or not p.GetChildren then return right end
    return OuterRight(p, right, right + MAX_STICK_OUT, 2, p:GetChildren())
end

-- Where our top-left corner goes (UIParent coordinates).
function UI.DockPoint()
    local scale = frame:GetEffectiveScale()
    local p = OpenGamePanel()
    if p and p:GetRight() and p:GetTop() then
        local s = p:GetEffectiveScale() / scale
        return UI.PanelRight(p) * s + GAP, p:GetTop() * s
    end
    local screenTop = UIParent:GetTop()
    if not screenTop then return nil end
    local left, topOff = 16, -104                       -- the game's own spot for its first window
    local ok, l = pcall(UIParent.GetAttribute, UIParent, "LEFT_OFFSET")
    if ok and tonumber(l) then left = tonumber(l) end
    local ok2, t = pcall(UIParent.GetAttribute, UIParent, "TOP_OFFSET")
    if ok2 and tonumber(t) then topOff = tonumber(t) end
    return left, screenTop * UIParent:GetEffectiveScale() / scale + topOff
end

function UI.Dock(force)
    if not frame or not UI.Docked() then return end
    local x, y = UI.DockPoint()
    if not x then return end
    if not force and frame.dockX and math.abs(frame.dockX - x) < 1 and math.abs(frame.dockY - y) < 1 then return end
    frame.dockX, frame.dockY = x, y
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
end

-- Setting changed: dock now, or go back to the middle of the screen.
function UI.SetDocked(on)
    ns.db.settings.dockWindow = on and true or false
    if not frame then return end
    if on then
        UI.Dock(true)
    else
        frame.dockX = nil
        frame:ClearAllPoints()
        frame:SetPoint("CENTER")
    end
end

local OwnChrome                                         -- below

local function Create()
    frame = GameWindow("PBGuildToolsMainFrame")
    local game = frame ~= nil
    if not game then
        frame = UI.Window("PBGuildToolsMainFrame", FW, FH, "")
        frame.title:Hide()                              -- the header shows the guild name instead
    end
    frame.game = game

    -- Docked: it follows the game's windows (checked a few times a second while open).
    -- Undocked: drag it anywhere.
    frame:SetScript("OnDragStart", function(self) if not UI.Docked() then self:StartMoving() end end)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    local wait = 0
    frame:SetScript("OnUpdate", function(_, elapsed)
        wait = wait - elapsed
        if wait > 0 then return end
        wait = 0.25
        UI.Dock()
    end)

    if game then
        top = 60
        -- Title bar: guild name. Under it: member counts and the addon's name.
        frame.guild = { SetText = function(_, text) frame:SetTitle(text) end }
        frame.counts = UI.Label(frame, "", "GameFontHighlightSmall")
        frame.counts:SetPoint("TOPLEFT", 64, -34)
        local brand = UI.Label(frame, ns.NAME .. "  v" .. ns.VERSION, "GameFontDisableSmall")
        brand:SetPoint("TOPRIGHT", -14, -34)
        brand:SetJustifyH("RIGHT")
        local side = Inset(frame)
        side:SetPoint("TOPLEFT", 4, -top)
        side:SetPoint("BOTTOMRIGHT", frame, "BOTTOMLEFT", SIDEBAR + 1, 6)
        local main = Inset(frame)
        main:SetPoint("TOPLEFT", SIDEBAR + 4, -top)
        main:SetPoint("BOTTOMRIGHT", -6, FOOTER - 2)
    else
        OwnChrome()
    end

    local y = -top - 6
    for _, id in ipairs(order) do
        tabs[id].button = SideButton(frame, tabs[id], y)
        y = y - 32
    end

    -- footer: Discord link status
    frame.footer = UI.Label(frame, "", "GameFontDisableSmall")
    frame.footer:SetPoint("BOTTOMLEFT", SIDEBAR + 12, 9)
    frame.footer:SetPoint("RIGHT", frame, "RIGHT", -14, 0)

    function frame.UpdateHeader()
        frame.guild:SetText(GuildTitle())
        frame.counts:SetText(GuildCounts())
        local ds = ns.DiscordStream and ns.DiscordStream()
        frame.footer:SetText(ds and ("|cff33ff33Linked to Discord|r through \"" .. ds.name .. "\"")
            or "|cff808080Not linked to Discord: an officer turns it on in Guild Settings -> Discord.|r")
        UI.UpdateBadges()
    end
end

-- Our own look, for a client without the game's window frame.
function OwnChrome()
    -- header: logo, guild name, member counts, addon name
    local head = UI.Fill(frame, 0, 0, 0, 0.35, "BORDER")
    head:SetPoint("TOPLEFT", 4, -4)
    head:SetPoint("TOPRIGHT", -4, -4)
    head:SetHeight(HEADER - 4)
    local logo = frame:CreateTexture(nil, "ARTWORK")
    ns.WatchLogo(LOGO, function(path) logo:SetTexture(path) end)
    logo:SetSize(58, 58)
    logo:SetPoint("TOPLEFT", 12, -8)
    frame.logo = logo
    frame.guild = UI.Label(frame, "", "GameFontNormalLarge")
    frame.guild:SetPoint("TOPLEFT", logo, "TOPRIGHT", 10, -10)
    frame.counts = UI.Label(frame, "", "GameFontHighlightSmall")
    frame.counts:SetPoint("TOPLEFT", frame.guild, "BOTTOMLEFT", 0, -6)
    local brand = UI.Label(frame, ns.NAME .. "  v" .. ns.VERSION, "GameFontDisableSmall")
    brand:SetPoint("TOPRIGHT", -30, -12)
    brand:SetJustifyH("RIGHT")
    local line = UI.Fill(frame, UI.ACCENT[1], UI.ACCENT[2], UI.ACCENT[3], 0.6, "ARTWORK")
    line:SetPoint("TOPLEFT", 4, -HEADER)
    line:SetPoint("TOPRIGHT", -4, -HEADER)
    line:SetHeight(1)

    -- sidebar
    local side = UI.Fill(frame, 1, 1, 1, 0.03, "BORDER")
    side:SetPoint("TOPLEFT", 4, -HEADER - 1)
    side:SetPoint("BOTTOMLEFT", 4, 4)
    side:SetWidth(SIDEBAR - 4)
    local sideLine = UI.Fill(frame, UI.ACCENT[1], UI.ACCENT[2], UI.ACCENT[3], 0.3, "ARTWORK")
    sideLine:SetPoint("TOPLEFT", SIDEBAR, -HEADER - 1)
    sideLine:SetPoint("BOTTOMLEFT", SIDEBAR, 4)
    sideLine:SetWidth(1)
end

function UI.Show(id)
    if not frame then Create() end
    frame:Show()
    UI.Dock(true)
    Select(id or current or ns.db.lastTab or order[1])
    frame.UpdateHeader()
end

function UI.Toggle(id)
    if frame and frame:IsShown() and (not id or id == current) then
        frame:Hide()
    else
        UI.Show(id)
    end
end

function UI.IsShown(id)
    return frame and frame:IsShown() and (not id or id == current) or false
end

function UI.Refresh(id)
    local tab = tabs[id]
    if tab and tab.panel and UI.IsShown(id) and tab.refresh then tab.refresh(tab.panel) end
end

ns.Command("window", "- open the " .. ns.NAME .. " window", function() UI.Toggle() end)

---------------------------------------------------------------------------
-- Events tab
---------------------------------------------------------------------------
local STATUS = { yes = "|cff33ff33Going|r", maybe = "|cffffd100Tentative|r", no = "|cffff5555Declined|r" }
local function Count(t) return type(t) == "table" and #t or tonumber(t) or 0 end

UI.AddTab("events", "Events", 10, function(p)
    p.new = UI.Button(p, "New event", 96, 22)
    p.new:SetPoint("TOPRIGHT", -14, -8)
    p.new:SetScript("OnClick", function() if ns.EventForm then ns.EventForm.Open("event") end end)
    p.pending = UI.Label(p, "", "GameFontDisableSmall")
    p.pending:SetPoint("TOPLEFT", 20, -12)
    p.pending:SetWidth(W - 160)
    p.empty = UI.Label(p, "", "GameFontHighlight")
    p.empty:SetPoint("TOPLEFT", 20, -44)
    p.empty:SetWidth(W - 50)
    p.list = UI.List(p, {
        rows = 7, rowHeight = 62, top = -36, highlight = false,
        build = function(row)
            row.title = UI.Label(row, "", "GameFontNormal")
            row.title:SetPoint("TOPLEFT", 6, -2)
            row.when = UI.Label(row, "", "GameFontHighlightSmall")
            row.when:SetPoint("TOPLEFT", 6, -18)
            row.who = UI.Label(row, "", "GameFontDisableSmall")
            row.who:SetPoint("TOPLEFT", 6, -32)
            row.who:SetWidth(W - 60)
            row.me = UI.Label(row, "", "GameFontHighlightSmall")
            row.me:SetPoint("TOPRIGHT", -6, -2)
            row.me:SetJustifyH("RIGHT")
            local x = -6
            for _, st in ipairs({ "no", "maybe", "yes" }) do
                local b = UI.Button(row, st == "yes" and "Going" or st == "maybe" and "Maybe" or "Can't", 64, 20)
                b:SetPoint("TOPRIGHT", x, -18)
                b:SetScript("OnClick", function()
                    if row.item and ns.Signup then
                        ns.Signup(row.item, st)
                        UI.Refresh("events")
                    end
                end)
                x = x - 68
            end
            row.cal = UI.Button(row, "Calendar", 70, 20)
            row.cal:SetPoint("TOPRIGHT", x, -18)
            row.cal:SetScript("OnClick", function()
                if row.item and ns.AddEventToCalendar then ns.AddEventToCalendar(row.item) end
            end)
            local line = row:CreateTexture(nil, "BACKGROUND")
            line:SetColorTexture(1, 1, 1, 0.08)
            line:SetPoint("BOTTOMLEFT", 0, 2)
            line:SetPoint("BOTTOMRIGHT", 0, 2)
            line:SetHeight(1)
        end,
        update = function(row, ev)
            row.title:SetText(string.format("#%d  %s%s", ev.id, ev.kind == "raid" and "|cffb48cff[Raid]|r " or "",
                ev.title or "?"))
            row.cal:SetShown(ev.cal == false and ev.at > time() and ns.Calendar and ns.Calendar.CanAdd() or false)
            local left = ev.at - time()
            local soon = (left > 0 and left < 86400) and string.format("  (in %dh %02dm)",
                math.floor(left / 3600), math.floor(left % 3600 / 60)) or (left <= 0 and "  (started)" or "")
            row.when:SetText(ns.EventWhen(ev.at) .. soon)
            local going = type(ev.yes) == "table" and table.concat(ev.yes, ", ") or ""
            row.who:SetText(string.format("%d going, %d tentative%s", Count(ev.yes), Count(ev.maybe),
                going ~= "" and (": " .. going) or ""))
            local st = ns.MySignup(ev)
            row.me:SetText(st and STATUS[st] or "|cff808080not answered|r")
        end,
    })
end, function(p)
    local list = ns.UpcomingEvents and ns.UpcomingEvents() or {}
    p.list:SetItems(list)
    local pending = ns.PendingEvents and ns.PendingEvents() or {}
    local names = {}
    for _, e in ipairs(pending) do names[#names + 1] = e.title end
    p.pending:SetText(#names > 0 and ("Sending to Discord: " .. table.concat(names, ", ")) or "")
    local officer = ns.CanChangeDkp()
    p.new:SetShown(officer)
    p.empty:SetText(#list > 0 and "" or (officer and "No upcoming events. Make one with New event (or /event create in Discord)."
        or "No upcoming events. Officers post them here and in Discord."))
end)

-- Badge: upcoming events you haven't answered yet.
UI.SetBadge("events", function()
    local n = 0
    for _, ev in ipairs(ns.UpcomingEvents and ns.UpcomingEvents() or {}) do
        if not ns.MySignup(ev) then n = n + 1 end
    end
    return n
end)

-- The header's online count follows the guild roster.
ns.On("GUILD_ROSTER_UPDATE", function()
    if frame and frame:IsShown() then frame.counts:SetText(GuildCounts()) end
end)

---------------------------------------------------------------------------
-- Characters tab: your characters (this WoW account), gold, IRS-style totals
---------------------------------------------------------------------------
UI.AddTab("chars", "Characters", 40, function(p)
    p.summary = UI.Label(p, "", "GameFontHighlight")
    p.summary:SetPoint("TOPLEFT", 18, -8)
    p.summary:SetWidth(W - 50)
    p.summary:SetJustifyV("TOP")
    UI.Columns(p, { { "Character", 18 }, { "Lvl", 205 }, { "Gold", 250 }, { "Where / when", 385 } }, -82)
    p.list = UI.List(p, {
        rows = 20, rowHeight = 20, top = -98,
        build = function(row)
            row.name = UI.Label(row, "", "GameFontHighlightSmall")
            row.name:SetPoint("LEFT", 4, 0)
            row.name:SetWidth(185)
            row.level = UI.Label(row, "", "GameFontHighlightSmall")
            row.level:SetPoint("LEFT", 191, 0)
            row.gold = UI.Label(row, "", "GameFontHighlightSmall")
            row.gold:SetPoint("LEFT", 236, 0)
            row.where = UI.Label(row, "", "GameFontDisableSmall")
            row.where:SetPoint("LEFT", 371, 0)
            row.where:SetWidth(165)
        end,
        update = function(row, c)
            row.name:SetText(c.name .. (c.key == ns.CharKey() and " |cff808080(you)|r" or ""))
            row.name:SetTextColor(UI.ClassColor(c.class))
            row.level:SetText(c.level or "")
            row.gold:SetText(ns.FormatMoney and ns.FormatMoney(c.money or 0) or tostring(c.money or 0))
            local ago = c.lastSeen and (time() - c.lastSeen) or nil
            row.where:SetText((c.zone or "") .. (ago and ago > 3600 and string.format(" (%dd)", math.floor(ago / 86400)) or ""))
        end,
    })
end, function(p)
    local list, total, realm = {}, 0, "-" .. ns.RealmName():gsub("%s", "")
    for key, c in pairs(ns.db.chars or {}) do
        if type(c) == "table" and c.name and key:sub(-#realm) == realm then
            local copy = { key = key }
            for k, v in pairs(c) do copy[k] = v end
            if key == ns.CharKey() then copy.money = GetMoney() end
            list[#list + 1] = copy
            total = total + (copy.money or 0)
        end
    end
    table.sort(list, function(a, b) return (a.money or 0) > (b.money or 0) end)
    local fm = ns.FormatMoney or tostring
    local text = string.format("All %d characters (%s): |cffffd100%s|r", #list, ns.RealmName(), fm(total))
    if ns.GoldSummary then
        local g = ns.GoldSummary()
        text = text .. string.format("\nThis character today: |cff33ff33+%s|r  |cffff5555-%s|r"
            .. "\nLast 7 days: |cff33ff33+%s|r  |cffff5555-%s|r  (net %s)",
            fm(g.todayIn), fm(g.todayOut), fm(g.weekIn), fm(g.weekOut), fm(g.weekIn - g.weekOut))
    end
    p.summary:SetText(text)
    p.list:SetItems(list)
end)

ns.On("PLAYER_MONEY", function() UI.Refresh("chars") end)

---------------------------------------------------------------------------
-- Settings tab
---------------------------------------------------------------------------
local SETTINGS = {
    { "discordStream", "Send my updates to Discord live" },
    { "shareQuests", "Share my quest log (for LFG in Discord)" },
    { "shareProfessions", "Share my professions and recipes (/crafter)" },
    { "shareInventory", "Share my bags and bank (/find)" },
    { "shareLoot", "Share my rare and epic items in Guild Loot (in game only)" },
    { "lootAlerts", "Tell me in chat when a guildmate gets an epic" },
    { "sharePvp", "Share my PvP rank, kills, deaths and nemesis with the guild" },
    { "shareRoster", "Share the guild roster (officers only)" },
    { "kosSound", "KoS: play a sound when a KoS player is spotted" },
    { "kosRaidMark", "KoS: put a skull marker over KoS players I target (not in raids)" },
    { "kosInBattlegrounds", "KoS: also alert and count kills in battlegrounds and arenas" },
}

UI.AddTab("settings", "Settings", 90, function(p)
    p.checks = {}
    local y = -10
    UI.Label(p, "What " .. ns.NAME .. " shares with your guild's Discord", "GameFontNormal"):SetPoint("TOPLEFT", 18, y)
    y = y - 22
    for _, s in ipairs(SETTINGS) do
        local key = s[1]
        local c = UI.Check(p, s[2], function(v) ns.db.settings[key] = v end)
        c:SetPoint("TOPLEFT", 14, y)
        p.checks[key] = c
        y = y - 25
    end
    y = y - 10
    UI.Label(p, "Display", "GameFontNormal"):SetPoint("TOPLEFT", 18, y)
    y = y - 22
    p.minimap = UI.Check(p, "Show the minimap button", function(v)
        SlashCmdList.PBGUILDTOOLS("minimap " .. (v and "on" or "off"))
    end)
    p.minimap:SetPoint("TOPLEFT", 14, y)
    p.minimap.label:SetWidth(200)
    p.dock = UI.Check(p, "Open beside the game's windows", function(v) UI.SetDocked(v) end)
    p.dock:SetPoint("TOPLEFT", 260, y)
    p.dock.label:SetWidth(W - 320)
    y = y - 32
    UI.Label(p, "Recruitment", "GameFontNormal"):SetPoint("TOPLEFT", 18, y)
    y = y - 22
    p.recruit = UI.Check(p, "Remind me every 30 min to post the guild's recruitment message in /1 General",
        function(v)
            ns.db.settings.recruit = v
            if ns.Recruit then ns.Recruit.Changed() end
        end)
    p.recruit:SetPoint("TOPLEFT", 14, y)
    y = y - 40
    local commands = UI.Button(p, "All commands", 140)
    commands:SetPoint("TOPLEFT", 18, y)
    commands:SetScript("OnClick", function() if ns.ShowCommandsWindow then ns.ShowCommandsWindow() end end)
    local recruit = UI.Button(p, "Recruitment message...", 170)
    recruit:SetPoint("LEFT", commands, "RIGHT", 10, 0)
    recruit:SetScript("OnClick", function() if ns.Recruit then ns.Recruit.ShowWindow() end end)
    p.info = UI.Label(p, "", "GameFontDisableSmall")
    p.info:SetPoint("TOPLEFT", 18, y - 34)
    p.info:SetWidth(W - 50)
end, function(p)
    for key, c in pairs(p.checks) do c:SetChecked(ns.db.settings[key] and true or false) end
    if ns.Kos then pcall(ns.Kos.UpdateAllMarks) end
    p.minimap:SetChecked(not (ns.db.minimap and ns.db.minimap.hide))
    p.dock:SetChecked(UI.Docked())
    p.recruit:SetChecked(ns.db.settings.recruit and true or false)
    local ds = ns.DiscordStream and ns.DiscordStream()
    p.info:SetText((ds and ("Live channel: " .. ds.name) or
        "No Guild Discord channel: an officer ticks \"Separate Discord chat from Guild chat\" in Guild Settings -> Discord.")
        .. "\nCharacter: " .. ns.CharKey())
end)
