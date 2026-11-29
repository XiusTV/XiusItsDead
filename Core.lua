--[[
    Xius It's Dead — Core
    Namespace, defaults (3 presets + unit toggles), slash commands, boot.
    Forever 16001 / Retail API. Never registers COMBAT_LOG_EVENT_UNFILTERED.
]]

local addonName, ns = ...

local pairs = pairs
local type = type
local tostring = tostring
local tonumber = tonumber
local pcall = pcall
local floor = math.floor
local max = math.max
local min = math.min
local lower = string.lower
local wipe = wipe or table.wipe

ns.State = ns.State or {}
ns.UI = ns.UI or {}
ns.Const = ns.Const or {}
ns.Fn = ns.Fn or {}

local State = ns.State
local Const = ns.Const
local Fn = ns.Fn

Const.ADDON = addonName
Const.TITLE = "Xius It's Dead"
Const.VERSION = "2.0.0"
Const.DB_VERSION = 2
Const.UPDATE_INTERVAL = 0.05
Const.LERP_SPEED = 12
Const.WHITE = "Interface\\Buttons\\WHITE8X8"
Const.TEXTURE_DIR = "Interface\\AddOns\\" .. addonName .. "\\Textures\\"
Const.MAX_PLATES = 40
Const.DEFAULT_TICK = 3
Const.RED_X = "Interface\\RaidFrame\\ReadyCheck-NotReady"
Const.STRIPES = Const.TEXTURE_DIR .. "Stripes"
Const.MAX_SEGMENTS = 8
Const.SKULL_MARK = 8

-- High-contrast school hues that pop on red nameplates and green unit bars.
Const.SCHOOL_COLORS = {
    [1]  = { 1.00, 0.35, 0.35 }, -- Physical — warm red
    [2]  = { 1.00, 0.92, 0.35 }, -- Holy — gold
    [4]  = { 1.00, 0.55, 0.12 }, -- Fire — amber
    [8]  = { 0.20, 0.95, 0.55 }, -- Nature — mint (not flat health green)
    [16] = { 0.35, 0.85, 1.00 }, -- Frost — cyan
    [20] = { 0.75, 0.55, 1.00 }, -- Frostfire
    [32] = { 0.85, 0.35, 1.00 }, -- Shadow — magenta
    [64] = { 1.00, 0.45, 0.85 }, -- Arcane — pink
}

Const.DOT_PALETTE = {
    { 0.85, 0.35, 1.00 }, -- magenta
    { 1.00, 0.55, 0.12 }, -- amber
    { 0.20, 0.90, 0.95 }, -- teal
    { 1.00, 0.88, 0.20 }, -- gold
    { 0.55, 0.40, 1.00 }, -- purple
    { 1.00, 0.35, 0.55 }, -- rose
    { 0.35, 1.00, 0.70 }, -- spring
    { 0.40, 0.70, 1.00 }, -- sky
}

Const.SCHOOL_MASKS = {
    Physical = 1, Holy = 2, Fire = 4, Nature = 8,
    Frost = 16, Shadow = 32, Arcane = 64,
}

Const.KNOWN_TICKS = {
    ["Insect Swarm"] = 2,
    ["Curse of Agony"] = 2,
    ["Bane of Agony"] = 2,
    ["Fireball"] = 2,
    ["Holy Fire"] = 2,
    ["Rip"] = 2,
    ["Rupture"] = 2,
    ["Scorpid Poison"] = 2,
}

Const.IGNORED = {
    ["Rain of Fire"] = true, ["Hellfire"] = true, ["Blizzard"] = true,
    ["Flamestrike"] = true, ["Consecration"] = true, ["Hurricane"] = true,
    ["Volley"] = true, ["Drain Life"] = true, ["Drain Soul"] = true,
    ["Drain Mana"] = true, ["Health Funnel"] = true, ["Mind Flay"] = true,
    ["Arcane Missiles"] = true, ["Explosive Trap"] = true, ["Wyvern Sting"] = true,
}

-- Preset feature flags (applied into db on selection).
Const.PRESETS = {
    {
        id = "minimal",
        label = "Minimal",
        tip = "Striped per-DoT segments + black lethal line only.",
        values = {
            preset = "minimal",
            showPortraitX = false,
            autoSkull = false,
        },
    },
    {
        id = "classic",
        label = "Classic",
        tip = "Striped DoT segments + lethal line + Red X on the portrait when lethal.",
        values = {
            preset = "classic",
            showPortraitX = true,
            autoSkull = false,
        },
    },
    {
        id = "ultimate",
        label = "Ultimate",
        tip = "Striped DoT segments + Red X + Auto-Skull raid mark when lethal.",
        values = {
            preset = "ultimate",
            showPortraitX = true,
            autoSkull = true,
        },
    },
}

Const.DEFAULTS = {
    dbVersion = 2,
    enabled = true,
    preset = "classic",
    showPortraitX = true,
    autoSkull = false,
    trackTarget = true,
    trackFocus = true,
    trackToT = true,
    trackNameplates = true,
    fillR = 0.25,
    fillG = 0.95,
    fillB = 0.35,
    fillA = 0.55,
}

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

function Fn.IsSecret(value)
    if value == nil then
        return false
    end
    if type(issecretvalue) == "function" then
        local ok, secret = pcall(issecretvalue, value)
        if not ok or secret == true then
            return true
        end
    end
    if type(canaccessvalue) == "function" then
        local ok, access = pcall(canaccessvalue, value)
        if not ok or access == false then
            return true
        end
    end
    return false
end

function Fn.Readable(kind, fn, ...)
    if type(fn) ~= "function" then
        return nil
    end
    local ok, value = pcall(fn, ...)
    if ok and not Fn.IsSecret(value) and type(value) == kind then
        return value
    end
    return nil
end

function Fn.CopyTable(src, dst)
    if type(dst) ~= "table" then
        dst = {}
    end
    for k, v in pairs(src) do
        if type(v) == "table" then
            dst[k] = Fn.CopyTable(v, type(dst[k]) == "table" and dst[k] or {})
        elseif dst[k] == nil then
            dst[k] = v
        end
    end
    return dst
end

function Fn.FindById(list, id)
    for i = 1, #list do
        if list[i].id == id then
            return list[i]
        end
    end
    return list[1]
end

function Fn.Print(msg)
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cffffd100Xius It's Dead|r " .. tostring(msg))
    end
end

function Fn.Trace(msg)
    -- Kept for engine diagnostics; silent unless a future debug flag is added.
end

function Fn.GetDB()
    return State.db
end

function Fn.UnitEnabled(unit)
    local db = State.db
    if not db or not db.enabled then
        return false
    end
    if unit == "target" then
        return db.trackTarget ~= false
    end
    if unit == "focus" then
        return db.trackFocus ~= false
    end
    if unit == "targettarget" then
        return db.trackToT ~= false
    end
    if type(unit) == "string" and unit:match("^nameplate%d+$") then
        return db.trackNameplates ~= false
    end
    if unit == "previewPlate" or unit == "previewFocus" then
        return true
    end
    return false
end

function Fn.ApplyPreset(id)
    local db = State.db
    if not db then
        return
    end
    local preset = Fn.FindById(Const.PRESETS, id)
    if not preset or not preset.values then
        return
    end
    for k, v in pairs(preset.values) do
        db[k] = v
    end
    if ns.UI and ns.UI.RefreshAll then
        ns.UI.RefreshAll()
    end
    Fn.Print("Preset: " .. (preset.label or id))
end

function Fn.ResetAll()
    local db = State.db
    if not db then
        return
    end
    for k, v in pairs(Const.DEFAULTS) do
        db[k] = v
    end
    if ns.UI and ns.UI.RefreshAll then
        ns.UI.RefreshAll()
    end
    Fn.Print("Settings reset.")
end

local function MigrateDB(db)
    -- Drop bloated v1 keys; keep unit toggles / preset if present.
    local keep = {
        enabled = true, preset = true, showPortraitX = true, autoSkull = true,
        trackTarget = true, trackFocus = true, trackToT = true, trackNameplates = true,
        fillR = true, fillG = true, fillB = true, fillA = true, dbVersion = true,
        ticks = true, execRatios = true,
    }
    for k in pairs(db) do
        if not keep[k] then
            db[k] = nil
        end
    end
    if db.preset == "juicy" then
        db.preset = "ultimate"
    end
    local preset = Fn.FindById(Const.PRESETS, db.preset or "classic")
    if preset and preset.values then
        for k, v in pairs(preset.values) do
            if db[k] == nil then
                db[k] = v
            end
        end
    end
    db.dbVersion = Const.DB_VERSION
end

local function InitDB()
    if type(XiusItsDeadDB) ~= "table" then
        XiusItsDeadDB = {}
    end
    local db = XiusItsDeadDB
    Fn.CopyTable(Const.DEFAULTS, db)
    MigrateDB(db)
    if type(db.ticks) ~= "table" then
        db.ticks = {}
    end
    State.db = db
    ns.db = db
    return db
end

function Fn.OpenOptions(subTab)
    if ns.Options and ns.Options.Open then
        ns.Options.Open(subTab)
        return
    end
    Fn.Print("Options are still loading. Try /xid again in a moment.")
end

local function RegisterSlash()
    SLASH_XIUSITSDEAD1 = "/xid"
    SLASH_XIUSITSDEAD2 = "/xiusitsdead"
    SlashCmdList.XIUSITSDEAD = function(msg)
        msg = lower(msg or "")
        if msg == "reset" then
            Fn.ResetAll()
            return
        end
        if msg:find("^preset") then
            local id = msg:match("^preset%s+(%S+)") or "classic"
            Fn.ApplyPreset(id)
            return
        end
        Fn.OpenOptions()
    end
end

local boot = CreateFrame("Frame")
boot:RegisterEvent("ADDON_LOADED")
boot:RegisterEvent("PLAYER_LOGIN")
boot:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" and arg1 == addonName then
        InitDB()
        RegisterSlash()
        State.loaded = true
        if ns.Engine and ns.Engine.OnLoaded then
            ns.Engine.OnLoaded()
        end
        if ns.UI and ns.UI.OnLoaded then
            ns.UI.OnLoaded()
        end
        if ns.Options and ns.Options.OnLoaded then
            ns.Options.OnLoaded()
        end
        self:UnregisterEvent("ADDON_LOADED")
    elseif event == "PLAYER_LOGIN" then
        if ns.Engine and ns.Engine.OnLogin then
            ns.Engine.OnLogin()
        end
        if ns.UI and ns.UI.OnLogin then
            ns.UI.OnLogin()
        end
        if ns.Options and ns.Options.Setup then
            ns.Options.Setup()
        end
        self:UnregisterEvent("PLAYER_LOGIN")
    end
end)

ns.InitDB = InitDB
ns.DEFAULTS = Const.DEFAULTS
