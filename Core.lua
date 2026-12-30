--[[
    Xius It's Dead â€” Core
    Namespace, defaults (3 presets + unit toggles), slash commands, boot.
    Modern / Forever API. DoTs use UNIT_SPELLCAST_SUCCEEDED + UNIT_AURA only.
]]

local addonName, ns = ...

local pairs = pairs
local type = type
local tostring = tostring
local pcall = pcall
local lower = string.lower

ns.State = ns.State or {}
ns.UI = ns.UI or {}
ns.Const = ns.Const or {}
ns.Fn = ns.Fn or {}

_G.XiusItsDead = _G.XiusItsDead or ns
_G.XiusItsDead.hasEmbeddedPlates = true

local State = ns.State
local Const = ns.Const
local Fn = ns.Fn

Const.ADDON = addonName
Const.TITLE = "Xius It's Dead"
Const.VERSION = "2.8.2"
Const.DB_VERSION = 12
Const.LERP_SPEED = 18
Const.WHITE = "Interface\\Buttons\\WHITE8X8"
Const.TEXTURE_DIR = "Interface\\AddOns\\" .. addonName .. "\\Textures\\"
Const.MAX_PLATES = 40
Const.DEFAULT_TICK = 3
Const.RED_X = "Interface\\RaidFrame\\ReadyCheck-NotReady"
Const.STRIPES = Const.TEXTURE_DIR .. "Stripes"
Const.MAX_SEGMENTS = 8
Const.MAX_SKULLS = 24
Const.SKULL_MARK = 8
Const.SKULL_TEX = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_8"
Const.SKULL_SIZE = 13
Const.SKULL_STEP = 16
Const.SKULL_BADGE = 14

-- Polished native-style overlay palette.
Const.HATCH_PRIMARY = { 0.55, 0.58, 0.64 }   -- gunmetal diagonal stripes
Const.HATCH_SECONDARY = { 0.48, 0.51, 0.58 }
Const.HATCH_ALT_A = { 0.55, 0.58, 0.64 }
Const.HATCH_ALT_B = { 0.48, 0.51, 0.58 }
Const.TICK_SILVER = { 0.847, 0.863, 0.902 }  -- #D8DCE6 metallic silver
Const.TICK_LETHAL = { 1.0, 0.78, 0.22 }      -- warm gold/crimson border
Const.KILL_ZONE = { 0.06, 0.06, 0.08, 0.45 } -- charcoal translucent fill
Const.LETHAL_ZONE = { 0.18, 0.03, 0.04, 0.58 }
Const.HATCH_ALPHA = 0.55
Const.PANEL_BG = { 0.05, 0.05, 0.06, 1.0 }
Const.PANEL_BORDER = { 0.22, 0.22, 0.25, 1.0 }

-- Distinct spell-school colors for stacked multi-DoT segments.
Const.SCHOOL_COLORS = {
    [1]  = { 0.86, 0.24, 0.24 }, -- Physical / Bleed (crimson)
    [2]  = { 0.96, 0.84, 0.36 }, -- Holy (gold)
    [4]  = { 0.95, 0.48, 0.18 }, -- Fire (orange)
    [8]  = { 0.30, 0.80, 0.38 }, -- Nature (emerald)
    [16] = { 0.36, 0.80, 0.95 }, -- Frost (cyan)
    [20] = { 0.85, 0.56, 0.45 }, -- Frostfire
    [32] = { 0.64, 0.36, 0.92 }, -- Shadow (violet)
    [64] = { 0.40, 0.68, 0.98 }, -- Arcane (azure)
}

Const.DOT_PALETTE = {
    { 0.86, 0.24, 0.24 },
    { 0.64, 0.36, 0.92 },
    { 0.30, 0.80, 0.38 },
    { 0.95, 0.48, 0.18 },
    { 0.40, 0.68, 0.98 },
    { 0.96, 0.84, 0.36 },
    { 0.36, 0.80, 0.95 },
    { 0.82, 0.42, 0.68 },
}

Const.SCHOOL_MASKS = {
    Physical = 1, Bleed = 1, Holy = 2, Fire = 4, Nature = 8,
    Frost = 16, Shadow = 32, Arcane = 64,
}

Const.KNOWN_TICKS = {
    ["Insect Swarm"] = 2,
    ["Curse of Agony"] = 2,
    ["Bane of Agony"] = 2,
    ["Agony"] = 2,
    ["Fireball"] = 2,
    ["Holy Fire"] = 2,
    ["Rip"] = 2,
    ["Rupture"] = 2,
    ["Scorpid Poison"] = 2,
    ["Deep Wounds"] = 2,
    ["Ignite"] = 2,
    ["Rake"] = 3,
    ["Moonfire"] = 3,
    ["Sunfire"] = 2,
    ["Lacerate"] = 3,
    ["Corruption"] = 3,
    ["Shadow Word: Pain"] = 3,
    ["Vampiric Touch"] = 3,
    ["Devouring Plague"] = 3,
    ["Serpent Sting"] = 3,
    ["Rend"] = 3,
    ["Immolate"] = 3,
    ["Unstable Affliction"] = 3,
    ["Flame Shock"] = 3,
    ["Deadly Poison"] = 3,
    ["Garrote"] = 3,
    ["Siphon Life"] = 3,
    ["Stellar Flare"] = 2,
    ["Crimson Tempest"] = 2,
    ["Thrash"] = 3,
    ["Pyroblast"] = 3,
    ["Living Bomb"] = 3,
    ["Frost Fever"] = 3,
    ["Blood Plague"] = 3,
}

-- Seed tick estimates for every DoT / bleed we track: { tickInterval, damagePerPlayerLevel }.
-- Used the instant a DoT lands (before the live spell description is parsed) so the
-- health-bar overlay appears on the very first tick. The real description numbers
-- (C_Spell.GetSpellDescription) replace these as soon as they can be read.
Const.DOT_SEEDS = {
    ["Rake"] = { 3, 2.2 },
    ["Rip"] = { 2, 2.4 },
    ["Lacerate"] = { 3, 1.1 },
    ["Thrash"] = { 3, 0.8 },
    ["Moonfire"] = { 3, 1.1 },
    ["Sunfire"] = { 2, 1.1 },
    ["Stellar Flare"] = { 2, 1.1 },
    ["Insect Swarm"] = { 2, 0.9 },
    ["Corruption"] = { 3, 2.0 },
    ["Agony"] = { 2, 1.0 },
    ["Curse of Agony"] = { 2, 1.2 },
    ["Bane of Agony"] = { 2, 1.2 },
    ["Unstable Affliction"] = { 3, 2.2 },
    ["Immolate"] = { 3, 1.4 },
    ["Siphon Life"] = { 3, 1.2 },
    ["Shadow Word: Pain"] = { 3, 2.2 },
    ["Vampiric Touch"] = { 3, 1.8 },
    ["Devouring Plague"] = { 3, 2.0 },
    ["Holy Fire"] = { 2, 0.8 },
    ["Rupture"] = { 2, 1.6 },
    ["Garrote"] = { 3, 1.6 },
    ["Crimson Tempest"] = { 2, 1.4 },
    ["Deadly Poison"] = { 3, 1.2 },
    ["Serpent Sting"] = { 3, 1.5 },
    ["Rend"] = { 3, 1.0 },
    ["Deep Wounds"] = { 2, 0.9 },
    ["Flame Shock"] = { 3, 1.5 },
    ["Scorpid Poison"] = { 2, 0.4 },
    ["Fireball"] = { 2, 0.7 },
    ["Pyroblast"] = { 3, 1.3 },
    ["Living Bomb"] = { 3, 1.6 },
    ["Ignite"] = { 2, 1.2 },
    ["Frost Fever"] = { 3, 1.0 },
    ["Blood Plague"] = { 3, 1.0 },
}

-- Base DoT durations (seconds) used to seed the cast / aura DoT tracker the
-- instant a DoT is applied, before aura timing is readable or the first tick lands.
Const.DOT_DURATIONS = {
    ["Rake"] = 9, ["Rip"] = 12, ["Lacerate"] = 15, ["Thrash"] = 6,
    ["Moonfire"] = 12, ["Sunfire"] = 12, ["Stellar Flare"] = 24, ["Insect Swarm"] = 12,
    ["Corruption"] = 18, ["Agony"] = 18, ["Curse of Agony"] = 24, ["Bane of Agony"] = 24,
    ["Unstable Affliction"] = 18, ["Immolate"] = 15, ["Siphon Life"] = 30,
    ["Shadow Word: Pain"] = 18, ["Vampiric Touch"] = 15, ["Devouring Plague"] = 24,
    ["Holy Fire"] = 10, ["Rupture"] = 16, ["Garrote"] = 18, ["Crimson Tempest"] = 12,
    ["Deadly Poison"] = 12, ["Serpent Sting"] = 15, ["Rend"] = 21, ["Deep Wounds"] = 12,
    ["Flame Shock"] = 12, ["Scorpid Poison"] = 10, ["Fireball"] = 8, ["Pyroblast"] = 12,
    ["Living Bomb"] = 12, ["Ignite"] = 4, ["Frost Fever"] = 15, ["Blood Plague"] = 15,
}

-- Stacking bleeds: each successful cast adds one application (capped). Tick damage
-- is per-application; remaining damage multiplies by current stacks.
Const.STACKING_DOTS = {
    ["Lacerate"] = 5,
    ["Scorpid Poison"] = 5,
    ["Deadly Poison"] = 5,
}

-- Per-tick Attack Power / Spell Power coefficients used when the tooltip text is
-- empty or secret in combat. Values are Classic/TBC/Forever approximations.
Const.DOT_POWER = {
    ["Rake"] = { ap = 0.08, sp = 0 },
    ["Rip"] = { ap = 0.08, sp = 0, finisher = true },
    ["Lacerate"] = { ap = 0.02, sp = 0 },
    ["Thrash"] = { ap = 0.04, sp = 0 },
    ["Rupture"] = { ap = 0.06, sp = 0, finisher = true },
    ["Garrote"] = { ap = 0.07, sp = 0 },
    ["Rend"] = { ap = 0.04, sp = 0 },
    ["Deep Wounds"] = { ap = 0.03, sp = 0 },
    ["Deadly Poison"] = { ap = 0.02, sp = 0 },
    ["Serpent Sting"] = { ap = 0.02, sp = 0.08 },
    ["Moonfire"] = { ap = 0, sp = 0.13 },
    ["Sunfire"] = { ap = 0, sp = 0.13 },
    ["Insect Swarm"] = { ap = 0, sp = 0.13 },
    ["Corruption"] = { ap = 0, sp = 0.20 },
    ["Curse of Agony"] = { ap = 0, sp = 0.10 },
    ["Bane of Agony"] = { ap = 0, sp = 0.10 },
    ["Agony"] = { ap = 0, sp = 0.10 },
    ["Immolate"] = { ap = 0, sp = 0.15 },
    ["Unstable Affliction"] = { ap = 0, sp = 0.20 },
    ["Siphon Life"] = { ap = 0, sp = 0.10 },
    ["Shadow Word: Pain"] = { ap = 0, sp = 0.18 },
    ["Vampiric Touch"] = { ap = 0, sp = 0.20 },
    ["Devouring Plague"] = { ap = 0, sp = 0.15 },
    ["Holy Fire"] = { ap = 0, sp = 0.10 },
    ["Flame Shock"] = { ap = 0, sp = 0.15 },
    ["Ignite"] = { ap = 0, sp = 0.10 },
    ["Fireball"] = { ap = 0, sp = 0.05 },
    ["Pyroblast"] = { ap = 0, sp = 0.10 },
}

-- Classic / TBC / Forever rank spell IDs for the most common DoTs (name match is primary).
Const.DOT_SPELL_IDS = {
    [1822] = "Rake", [1823] = "Rake", [1824] = "Rake", [9904] = "Rake", [27003] = "Rake",
    [48573] = "Rake", [48574] = "Rake",
    [1079] = "Rip", [9492] = "Rip", [9493] = "Rip", [9752] = "Rip", [9894] = "Rip",
    [9896] = "Rip", [27008] = "Rip", [49799] = "Rip", [49800] = "Rip",
    [33745] = "Lacerate", [48567] = "Lacerate", [48568] = "Lacerate",
    [8921] = "Moonfire", [8924] = "Moonfire", [8925] = "Moonfire", [8926] = "Moonfire",
    [8927] = "Moonfire", [8928] = "Moonfire", [8929] = "Moonfire", [9833] = "Moonfire",
    [9834] = "Moonfire", [9835] = "Moonfire", [26987] = "Moonfire", [26988] = "Moonfire",
    [5570] = "Insect Swarm", [24974] = "Insect Swarm", [24975] = "Insect Swarm",
    [24976] = "Insect Swarm", [24977] = "Insect Swarm", [27013] = "Insect Swarm",
    [172] = "Corruption", [6222] = "Corruption", [6223] = "Corruption", [7648] = "Corruption",
    [11671] = "Corruption", [11672] = "Corruption", [25311] = "Corruption", [27216] = "Corruption",
    [980] = "Curse of Agony", [1014] = "Curse of Agony", [6217] = "Curse of Agony",
    [11711] = "Curse of Agony", [11712] = "Curse of Agony", [11713] = "Curse of Agony",
    [27218] = "Curse of Agony",
    [348] = "Immolate", [707] = "Immolate", [1094] = "Immolate", [2941] = "Immolate",
    [11665] = "Immolate", [11667] = "Immolate", [11668] = "Immolate", [25309] = "Immolate",
    [27215] = "Immolate",
    [30108] = "Unstable Affliction", [30404] = "Unstable Affliction", [30405] = "Unstable Affliction",
    [589] = "Shadow Word: Pain", [594] = "Shadow Word: Pain", [970] = "Shadow Word: Pain",
    [992] = "Shadow Word: Pain", [2767] = "Shadow Word: Pain", [10892] = "Shadow Word: Pain",
    [10893] = "Shadow Word: Pain", [10894] = "Shadow Word: Pain", [25367] = "Shadow Word: Pain",
    [25368] = "Shadow Word: Pain",
    [2944] = "Devouring Plague", [19276] = "Devouring Plague", [19277] = "Devouring Plague",
    [19278] = "Devouring Plague", [19279] = "Devouring Plague", [19280] = "Devouring Plague",
    [25467] = "Devouring Plague",
    [34914] = "Vampiric Touch", [34916] = "Vampiric Touch", [34917] = "Vampiric Touch",
    [1943] = "Rupture", [8639] = "Rupture", [8640] = "Rupture", [11273] = "Rupture",
    [11274] = "Rupture", [11275] = "Rupture", [26867] = "Rupture",
    [703] = "Garrote", [8631] = "Garrote", [8632] = "Garrote", [8633] = "Garrote",
    [11289] = "Garrote", [11290] = "Garrote", [26839] = "Garrote", [26884] = "Garrote",
    [2818] = "Deadly Poison", [2819] = "Deadly Poison", [11353] = "Deadly Poison",
    [11354] = "Deadly Poison", [25349] = "Deadly Poison", [26968] = "Deadly Poison",
    [27187] = "Deadly Poison",
    [1978] = "Serpent Sting", [13549] = "Serpent Sting", [13550] = "Serpent Sting",
    [13551] = "Serpent Sting", [13552] = "Serpent Sting", [13553] = "Serpent Sting",
    [13554] = "Serpent Sting", [13555] = "Serpent Sting", [25295] = "Serpent Sting",
    [27016] = "Serpent Sting",
    [772] = "Rend", [6546] = "Rend", [6547] = "Rend", [6548] = "Rend",
    [11572] = "Rend", [11573] = "Rend", [11574] = "Rend", [25208] = "Rend",
    [12834] = "Deep Wounds", [12849] = "Deep Wounds", [12867] = "Deep Wounds",
    [12654] = "Ignite",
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
    dbVersion = 7,
    enabled = true,
    ShowTTK = true,
    ShowAlert = true,
    trackTarget = true,
    trackFocus = false,
    NameplateDotBar = true,
    AlertTTK = 5,
    AlertPct = 20,
    ExecutePulse = true,
    ExecuteSound = false,
    IncludeDotDPS = false,
    showDeathRecap = true,
}

---------------------------------------------------------------------------
-- Helpers (SecretValue + CombatGate via XiusCore service bus)
---------------------------------------------------------------------------

function Fn.Secrets()
    if State.secrets == nil then
        if XiusCore and XiusCore.UseService then
            State.secrets = XiusCore:UseService("SecretValue") or false
        else
            State.secrets = false
        end
    end
    if State.secrets then
        return State.secrets
    end
end

function Fn.CombatGate()
    if State.combat == nil then
        if XiusCore and XiusCore.UseService then
            State.combat = XiusCore:UseService("CombatGate") or false
        else
            State.combat = false
        end
    end
    if State.combat then
        return State.combat
    end
end

function Fn.IsSecret(value)
    local svc = Fn.Secrets()
    if svc then
        return svc:IsSecret(value)
    end
    if value == nil then
        return false
    end
    if XiusCore and XiusCore.Hidden then
        return XiusCore:Hidden(value) and true or false
    end
    if issecretvalue then
        local ok, secret = pcall(issecretvalue, value)
        if ok then
            if secret then
                return true
            end
        elseif type(secret) == "string" and string.find(secret, "secret", 1, true) then
            return true
        end
    end
    if issecrettable then
        local ok, secret = pcall(issecrettable, value)
        if ok and secret then
            return true
        end
    end
    if canaccessvalue then
        local ok, can = pcall(canaccessvalue, value)
        if ok and not can then
            return true
        end
        if not ok and type(can) == "string" and string.find(can, "secret", 1, true) then
            return true
        end
    end
    return false
end

-- Safe for Lua arithmetic / comparisons. Forever secret numbers report
-- type "number" but throw on +, -, *, /, <, >=, max(), min(), etc.
function Fn.IsSafeNumber(v)
    if Fn.IsSecret(v) then
        return false
    end
    if type(v) ~= "number" then
        return false
    end
    -- Reject NaN / inf so StatusBar and comparisons stay sane.
    if v ~= v or v > 1e300 or v < -1e300 then
        return false
    end
    return true
end

function Fn.ReadableString(value, fallback)
    local svc = Fn.Secrets()
    if svc and svc.ReadableString then
        return svc:ReadableString(value, fallback)
    end
    if Fn.IsSecret(value) then
        return fallback
    end
    if type(value) == "string" then
        return value
    end
    return fallback
end

function Fn.ReadableNumber(value, fallback)
    local svc = Fn.Secrets()
    if svc and svc.ReadableNumber then
        return svc:ReadableNumber(value, fallback)
    end
    if Fn.IsSafeNumber(value) then
        return value
    end
    return fallback
end

function Fn.InCombat()
    local gate = Fn.CombatGate()
    if gate and gate.InCombat then
        return gate:InCombat()
    end
    if InCombatLockdown then
        local ok, locked = pcall(InCombatLockdown)
        if not ok or Fn.IsSecret(locked) or locked == true then
            return true
        end
    end
    return false
end

-- Runs fn now when out of combat; otherwise queues on CombatGate until regen.
-- Fallback (no XiusCore): one local regen listener only while work is queued.
function Fn.DeferCombat(key, fn)
    if type(fn) ~= "function" then
        return false
    end
    local gate = Fn.CombatGate()
    if gate and gate.Defer then
        return gate:Defer(key, fn)
    end
    if not Fn.InCombat() then
        pcall(fn)
        return true
    end
    State.pendingCombat = State.pendingCombat or {}
    local id = key or ("anon-" .. tostring((State.pendingSeq or 0) + 1))
    if key == nil then
        State.pendingSeq = (State.pendingSeq or 0) + 1
    end
    State.pendingCombat[id] = fn
    if not State.pendingCombatFrame then
        local f = CreateFrame("Frame")
        State.pendingCombatFrame = f
        f:RegisterEvent("PLAYER_REGEN_ENABLED")
        f:SetScript("OnEvent", function(self)
            local pending = State.pendingCombat
            State.pendingCombat = nil
            self:UnregisterEvent("PLAYER_REGEN_ENABLED")
            State.pendingCombatFrame = nil
            if type(pending) == "table" then
                for _, work in pairs(pending) do
                    if type(work) == "function" then
                        pcall(work)
                    end
                end
            end
        end)
    end
    return true
end

function Fn.Readable(kind, fn, ...)
    if type(fn) ~= "function" then
        return nil
    end
    local ok, value = pcall(fn, ...)
    if not ok or Fn.IsSecret(value) then
        return nil
    end
    if kind == "number" then
        local svc = Fn.Secrets()
        if svc and svc.ReadableNumber then
            value = svc:ReadableNumber(value, nil)
            if value == nil or not Fn.IsSafeNumber(value) then
                return nil
            end
            return value
        end
        if not Fn.IsSafeNumber(value) then
            return nil
        end
        return value
    end
    if kind == "string" then
        local svc = Fn.Secrets()
        if svc and svc.ReadableString then
            return svc:ReadableString(value, nil)
        end
    end
    if type(value) == kind then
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
        DEFAULT_CHAT_FRAME:AddMessage("|cffFFD100[Xius It's Dead]|r " .. tostring(msg))
    end
end

function Fn.GetDB()
    return State.db
end

function Fn.UnitEnabled(unit)
    local db = State.db
    if not db or db.enabled == false then
        return false
    end
    if db.ShowTTK == false and db.ShowAlert == false then
        return false
    end
    if unit == "target" then
        return db.trackTarget ~= false
    end
    if unit == "focus" then
        return db.trackFocus == true
    end
    return false
end

local VALID_POINTS = {
    TOP = true, BOTTOM = true, LEFT = true, RIGHT = true, CENTER = true,
    TOPLEFT = true, TOPRIGHT = true, BOTTOMLEFT = true, BOTTOMRIGHT = true,
}

function Fn.ValidatePos(pos)
    if type(pos) ~= "table" then
        return nil
    end
    local pt = pos.point
    local relPt = pos.relativePoint or pt
    local x, y = pos.x, pos.y
    if type(pt) ~= "string" or not VALID_POINTS[pt] then
        return nil
    end
    if type(relPt) ~= "string" or not VALID_POINTS[relPt] then
        relPt = pt
    end
    if not Fn.IsSafeNumber(x) or not Fn.IsSafeNumber(y) then
        return nil
    end
    if x < -4000 or x > 4000 or y < -4000 or y > 4000 then
        return nil
    end
    return {
        point = pt,
        relativePoint = relPt,
        x = x,
        y = y,
        userMoved = pos.userMoved == true,
    }
end

function Fn.SyncProfileDB()
    if type(XiusUIDB) == "table" and type(XiusUIDB.itsdead) == "table" then
        if State.db ~= XiusUIDB.itsdead then
            State.db = XiusUIDB.itsdead
            ns.db = XiusUIDB.itsdead
        end
        if XiusItsDeadDB ~= XiusUIDB.itsdead then
            XiusItsDeadDB = XiusUIDB.itsdead
        end
        Fn.CopyTable(Const.DEFAULTS, State.db)
        if type(State.db.ticks) ~= "table" then
            State.db.ticks = {}
        end
        return State.db
    end
    return State.db
end

function Fn.NotifyEnabled()
    Fn.SyncProfileDB()
    if ns.UI and ns.UI.ApplyPositions then
        ns.UI.ApplyPositions()
    end
    if ns.Engine and ns.Engine.SetEnabled then
        local db = State.db
        ns.Engine.SetEnabled(db and db.enabled ~= false)
    end
    if ns.UI and ns.UI.RefreshAll then
        ns.UI.RefreshAll()
    end
end

function Fn.ApplyPreset(id)
    local db = State.db
    if not db then
        return
    end
    local preset = Fn.FindById(Const.PRESETS, id)
    if not preset then
        return
    end
    Fn.Print("Preset '" .. (preset.label or id) .. "' is unused. Portrait and skull keys are not part of the live badge.")
end

function Fn.ResetAll()
    local db = State.db
    if not db then
        return
    end
    for k, v in pairs(Const.DEFAULTS) do
        db[k] = v
    end
    db.pos = nil
    db.focusPos = nil
    if ns.UI and ns.UI.ResetPosition then
        ns.UI.ResetPosition(true)
    end
    Fn.NotifyEnabled()
    local Lib = _G.XiusCoreSettingsLib or _G.XiusUISettingsLib
    if Lib and Lib.RefreshPage and Lib.frame and Lib.frame:IsShown() then
        pcall(Lib.RefreshPage, Lib)
    end
    Fn.Print("Settings and position reset.")
end

local function MigrateDB(db)
    local keep = {
        enabled = true, ShowTTK = true, ShowAlert = true,
        trackTarget = true, trackFocus = true, NameplateDotBar = true,
        AlertTTK = true, AlertPct = true,
        ExecutePulse = true, ExecuteSound = true, IncludeDotDPS = true,
        showDeathRecap = true,
        plates = true, platesMigrated = true,
        pos = true, focusPos = true, dbVersion = true,
    }
    for k in pairs(db) do
        if not keep[k] then
            db[k] = nil
        end
    end
    if db.NameplateDotBar == nil then
        db.NameplateDotBar = true
    end
    if not Fn.IsSafeNumber(db.AlertTTK) or db.AlertTTK < 2 or db.AlertTTK > 10 then
        db.AlertTTK = Const.DEFAULTS.AlertTTK
    end
    if not Fn.IsSafeNumber(db.AlertPct) or db.AlertPct < 5 or db.AlertPct > 35 then
        db.AlertPct = Const.DEFAULTS.AlertPct
    end
    local prevVer = tonumber(db.dbVersion) or 0
    db.pos = Fn.ValidatePos(db.pos)
    db.focusPos = Fn.ValidatePos(db.focusPos)
    -- Migrate legacy above-TargetFrame or non-user-dragged default positions to the
    -- new left-of-TargetFrameHealthBar default anchor.
    if prevVer < 7 and db.pos then
        local pt = db.pos.point
        if db.pos.userMoved ~= true or pt == "BOTTOMLEFT" or pt == "BOTTOM" or pt == "TOP" or pt == "TOPRIGHT" then
            db.pos = nil
        end
    end
    -- v8â€“v12: clear stuck/outdated badge anchors so the freestanding mover starts clean.
    if prevVer < 12 then
        db.pos = nil
        db.focusPos = nil
        local xui = _G.XiusUI or _G.XiusCore
        if xui and xui.Movers and xui.Movers.ClearSavedPosition then
            pcall(xui.Movers.ClearSavedPosition, xui.Movers, "XiusItsDead")
        end
    end
    db.dbVersion = Const.DB_VERSION
end

local function BindCoreModule()
    if type(XiusCore) == "table" then
        XiusCore.modules = XiusCore.modules or {}
        XiusCore.modules.ItsDead = ns
    end
end

local function InitDB()
    if type(XiusItsDeadDB) ~= "table" then
        XiusItsDeadDB = {}
    end
    if type(XiusUIDB) == "table" then
        if type(XiusUIDB.itsdead) ~= "table" then
            XiusUIDB.itsdead = XiusItsDeadDB
        elseif XiusUIDB.itsdead ~= XiusItsDeadDB then
            if next(XiusUIDB.itsdead) ~= nil then
                XiusItsDeadDB = XiusUIDB.itsdead
            else
                XiusUIDB.itsdead = XiusItsDeadDB
            end
        end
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
    Fn.Print("Options are still loading. Try /xdead again in a moment.")
end

local function RegisterSlash()
    SLASH_XIUSITSDEAD1 = "/xdead"
    -- Legacy aliases stay bound silently so old macros keep working.
    SLASH_XIUSITSDEAD2 = "/xid"
    SLASH_XIUSITSDEAD3 = "/xiusitsdead"
    SlashCmdList.XIUSITSDEAD = function(msg)
        msg = lower((msg or ""):match("^%s*(.-)%s*$") or "")
        if msg == "reset" then
            Fn.ResetAll()
            return
        end
        if msg == "test" or msg == "sim" or msg == "simulate" then
            if ns.UI and ns.UI.StartSimulation then
                ns.UI.StartSimulation()
            elseif ns.UI and ns.UI.RunPlacementTest then
                ns.UI.RunPlacementTest(5)
            else
                Fn.Print("UI not ready yet.")
            end
            return
        end
        if msg == "recap" then
            if ns.DeathRecap and ns.DeathRecap.Show then
                ns.DeathRecap.Show(ns.DeathRecap.Snapshot())
            else
                Fn.Print("Death Recap is not ready yet.")
            end
            return
        end
        if msg == "debug" then
            if ns.Engine and ns.Engine.DebugTarget then
                ns.Engine.DebugTarget()
            else
                Fn.Print("Engine not ready yet.")
            end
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
        -- Bind shared Core services once (OptionalDeps: XiusCore loads first when present).
        Fn.Secrets()
        Fn.CombatGate()
        BindCoreModule()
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
        Fn.Secrets()
        Fn.CombatGate()
        BindCoreModule()
        if ns.Engine and ns.Engine.OnLogin then
            ns.Engine.OnLogin()
        end
        if ns.UI and ns.UI.OnLogin then
            ns.UI.OnLogin()
        end
        if ns.DeathRecap and ns.DeathRecap.Init then
            ns.DeathRecap.Init()
        end
        if ns.Options and ns.Options.Setup then
            ns.Options.Setup()
        end
        self:UnregisterEvent("PLAYER_LOGIN")
    end
end)

ns.InitDB = InitDB
ns.DEFAULTS = Const.DEFAULTS
ns.ApplySettings = Fn.NotifyEnabled
ns.Apply = Fn.NotifyEnabled
