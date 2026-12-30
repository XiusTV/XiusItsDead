--[[
    Xius It's Dead — Engine
    Dual-mode Time-to-Kill (TTK), Execute Alert, and Nameplate DoT engine:
    - Accessible Mode (out of combat / readable HP): pre-allocated 6s sliding ring buffer
      of (t, hp) samples per UnitGUID; computes exact dps and ttk on the very first drop.
    - Protected Mode (combat/dungeon secret health): evaluates target health natively
      in C++ via C_CurveUtil.CreateCurve() + UnitHealthPercent(unit, true, curve) and formats
      the secret TTK string via C_StringUtil.RoundToNearestString / C_StringUtil.WrapString,
      plus a second execute-threshold curve driving the crimson "IT'S DEAD!" alert layer alpha.
    - Modern / Forever API. DoTs use UNIT_SPELLCAST_SUCCEEDED + UNIT_AURA only.
      Zero UNIT_HEALTH_FREQUENT.
]]

local addonName, ns = ...

local type = type
local pairs = pairs
local pcall = pcall
local floor = math.floor
local ceil = math.ceil
local abs = math.abs
local max = math.max
local min = math.min
local format = string.format
local tostring = tostring
local tremove = table.remove
local GetTime = GetTime
local CreateFrame = CreateFrame
local UnitExists = UnitExists
local UnitIsUnit = UnitIsUnit
local UnitCanAttack = UnitCanAttack
local UnitIsDead = UnitIsDead
local UnitIsDeadOrGhost = UnitIsDeadOrGhost
local UnitClassification = UnitClassification
local UnitHealth = UnitHealth
local UnitHealthMax = UnitHealthMax
local UnitGUID = UnitGUID
local UnitLevel = UnitLevel
local InCombatLockdown = InCombatLockdown
local unpack = unpack

local State = ns.State
local Const = ns.Const
local Fn = ns.Fn

ns.Engine = ns.Engine or {}
local Engine = ns.Engine

Engine.SAMPLE_INTERVAL = 0.25 -- matches Forever TTD sampler cadence
Engine.OVERLAY_INTERVAL = 0.1 -- DoT marker redraw (anti-overwrite / plate persistence)
Engine.MIN_EVENT_GAP = 0.05
Engine.RING_SIZE = 48         -- 12s window @ 0.25s + headroom
Engine.WINDOW_SECONDS = 12.0  -- sliding health-sample window
Engine.MIN_SAMPLE_SPAN = 1.5  -- need this much history before TTK is trusted
Engine.MIN_HEALTH_LOSS = 1    -- ignore noise smaller than 1 HP
Engine.STALE_SECONDS = 12.0
Engine.MAX_TTK = 599
Engine.PROTECTED_MIN_ELAPSED = 1.5
Engine.PROTECTED_SAMPLES = 36
Engine.PROTECTED_EPS = 0.01
Engine.PROTECTED_MAX_TTK = 1800
Engine.UNITS = { "target", "focus" }

Engine.dotTickCache = Engine.dotTickCache or {}
Engine.dotTickParsed = Engine.dotTickParsed or {}
Engine.maxHPByGuid = Engine.maxHPByGuid or {}
Engine.maxHPCount = Engine.maxHPCount or 0
Engine.plates = Engine.plates or {}
Engine.playerGUID = nil
Engine.inCombat = false

---@secret-guard v is-secret
local function isSecretVal(v)
    return Fn.IsSecret(v)
end

---@secret-guard t is-secret
local function isSecretTable(t)
    if type(t) ~= "table" then
        return false
    end
    local svc = Fn.Secrets and Fn.Secrets()
    if svc and svc.IsSecretTable then
        return svc:IsSecretTable(t)
    end
    if type(issecrettable) == "function" then
        local ok, sec = pcall(issecrettable, t)
        return (not ok) or sec == true
    end
    return false
end

---@secret-guard v accessible
local function isSafeNum(v)
    if isSecretVal(v) or type(v) ~= "number" then
        return false
    end
    if v ~= v or v > 1e300 or v < -1e300 then
        return false
    end
    return true
end

---@secret-guard v accessible
local function isSafeStr(v)
    if isSecretVal(v) or type(v) ~= "string" then
        return false
    end
    return true
end

local function safeTruth(fn, ...)
    if type(fn) ~= "function" then
        return nil
    end
    local ok, v = pcall(fn, ...)
    if not ok or isSecretVal(v) then
        return nil
    end
    if v == true or v == 1 then
        return true
    end
    if v == false or v == nil or v == 0 then
        return false
    end
    return nil
end

local function readSafeGUID(unit)
    if type(UnitGUID) ~= "function" then
        return nil
    end
    local ok, g = pcall(UnitGUID, unit)
    if ok and isSafeStr(g) and g ~= "" then
        return g
    end
    return nil
end

local function makeCurve()
    if not C_CurveUtil or type(C_CurveUtil.CreateCurve) ~= "function" then
        return nil
    end
    local ok, curve = pcall(C_CurveUtil.CreateCurve)
    if not ok or not curve then
        return nil
    end
    if Enum and Enum.LuaCurveType and Enum.LuaCurveType.Linear and type(curve.SetType) == "function" then
        pcall(curve.SetType, curve, Enum.LuaCurveType.Linear)
    end
    return curve
end

local function makeUnitState()
    local times = {}
    local values = {}
    for i = 1, Engine.RING_SIZE do
        times[i] = 0
        values[i] = 0
    end
    return {
        times = times,
        values = values,
        head = 1,
        count = 0,
        targetSeq = 0,
        valid = false,
        mode = "none", -- "none" | "accessible" | "protected"
        alert = false,
        isBoss = false,
        classification = nil,
        startHP = nil,
        startTime = 0,
        cur = nil,
        maxH = nil,
        pct = nil,
        minHP = nil,
        minPct = nil,
        lastHP = nil,
        lastSampleTime = 0,
        lastDamageTime = 0,
        dps = 0,
        ttk = nil,
        -- Protected-health baseline & reusable curves
        baseFrac = nil,
        baseMaxH = nil,
        baseTime = 0,
        baseSeq = 0,
        baseGUID = nil,
        baseFallback = false,
        ttkCurve = nil,
        alertCurve = nil,
        secretTTKText = nil,
        secretAlertText = nil,
        secretAlertAlpha = nil,
        -- DoT metrics
        hasActivePlayerDoT = false,
        isItsDead = false,
        dotDamage = 0,
        dotCount = 0,
        dotFatal = false,
        seq = 0,
        guid = nil,
    }
end

Engine.state = Engine.state or {
    target = makeUnitState(),
    focus = makeUnitState(),
}

local driver = CreateFrame("Frame")
driver:Hide()
local events = CreateFrame("Frame")

local function clearWindow(st)
    for i = 1, Engine.RING_SIZE do
        st.times[i] = 0
        st.values[i] = 0
    end
    st.head = 1
    st.count = 0
    st.startHP = nil
    st.startTime = 0
    st.minHP = nil
    st.minPct = nil
    st.lastHP = nil
    st.lastDamageTime = 0
    st.dps = 0
    st.ttk = nil
end

local function clearProtected(st)
    st.baseFrac = nil
    st.baseMaxH = nil
    st.baseTime = 0
    st.baseSeq = 0
    st.baseGUID = nil
    st.baseFallback = false
    st.secretTTKText = nil
    st.secretAlertText = nil
    st.secretAlertAlpha = nil
end

local function unitTracked(unit)
    if Fn and Fn.UnitEnabled then
        return Fn.UnitEnabled(unit)
    end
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

local function platesEnabled()
    local db = State.db
    return db and db.enabled ~= false and db.NameplateDotBar ~= false
end

local function readClassification(unit)
    if type(UnitClassification) ~= "function" then
        return "normal", false
    end
    local ok, cls = pcall(UnitClassification, unit)
    if not ok or not isSafeStr(cls) or cls == "" then
        return "normal", false
    end
    local isBoss = (cls == "worldboss" or cls == "elite" or cls == "rareelite")
    return cls, isBoss
end

function Engine.IsAliveAttackable(unit)
    -- Exists must be a plain true. Attackable and dead are only trusted when the
    -- client says so plainly: in combat those returns are often secret, and
    -- treating secret as "not attackable" hid the DoT fill for the whole fight.
    if safeTruth(UnitExists, unit) ~= true then
        return false
    end
    if safeTruth(UnitCanAttack, "player", unit) == false then
        return false
    end
    if safeTruth(UnitIsDeadOrGhost, unit) == true then
        return false
    end
    if safeTruth(UnitIsDead, unit) == true then
        return false
    end
    return true
end

-- Paint / cast-seed gate matching the Forever DoT marker: need a living unit that
-- exists. Secret UnitCanAttack must not block seeding or painting.
function Engine.CanPaintUnit(unit)
    if safeTruth(UnitExists, unit) ~= true then
        return false
    end
    if safeTruth(UnitIsDeadOrGhost, unit) == true then
        return false
    end
    if safeTruth(UnitIsDead, unit) == true then
        return false
    end
    return true
end

local function isHealthSecret(unit, rawHP, rawMax)
    if isSecretVal(rawHP) or isSecretVal(rawMax) then
        return true
    end
    local checker = C_Secrets and C_Secrets.ShouldUnitHealthMaxBeSecret
    if type(checker) == "function" then
        local ok, sec = pcall(checker, unit)
        if ok and not isSecretVal(sec) and sec == true then
            return true
        end
    end
    return false
end

-- Reads accessible numeric health or detects protected/secret health.
-- Returns: cur, maxH, pct (0..1), protected
function Engine.ReadUnitHealth(unit)
    if safeTruth(UnitExists, unit) ~= true then
        return nil, nil, nil, false
    end
    local okH, rawHP = pcall(UnitHealth, unit)
    local okM, rawMax = pcall(UnitHealthMax, unit)
    local protected = isHealthSecret(unit, rawHP, rawMax)

    if okH and okM and isSafeNum(rawHP) and isSafeNum(rawMax) and rawMax > 0 and rawHP >= 0 then
        local pct = min(1, max(0, rawHP / rawMax))
        return rawHP, rawMax, pct, protected
    end

    if not protected then
        local pctFn = _G.UnitHealthPercent or _G.UnitHealthPercentage
        if type(pctFn) == "function" then
            local curve = _G.CurveConstants and _G.CurveConstants.ScaleTo100
            local okP, rawPct
            if curve ~= nil then
                okP, rawPct = pcall(pctFn, unit, true, curve)
            end
            if not okP or not isSafeNum(rawPct) then
                okP, rawPct = pcall(pctFn, unit)
            end
            if okP and isSafeNum(rawPct) then
                local pct100 = (rawPct > 0 and rawPct <= 1.0001) and (rawPct * 100) or rawPct
                if pct100 >= 0 and pct100 <= 100 then
                    return pct100, 100, pct100 / 100, false
                end
            elseif okP and isSecretVal(rawPct) then
                protected = true
            end
        end
    end

    return nil, nil, nil, protected
end

local function estimateUnitMaxHP(unit, knownMaxH)
    if isSafeNum(knownMaxH) and knownMaxH > 0 and knownMaxH ~= 100 then
        return knownMaxH
    end
    local lvl, skull = 1, false
    if type(UnitLevel) == "function" then
        local ok, v = pcall(UnitLevel, unit)
        if ok and isSafeNum(v) then
            if v > 0 then
                lvl = v
            elseif v == -1 then
                skull = true
            end
        end
    end
    if skull then
        local okP, pv = pcall(UnitLevel, "player")
        lvl = ((okP and isSafeNum(pv) and pv > 0) and pv or 60) + 3
    end
    local base
    if lvl > 60 then
        base = 5000 + (lvl - 60) * 300
    elseif lvl >= 50 then
        base = 2600 + (lvl - 50) * 240
    elseif lvl >= 30 then
        base = 900 + (lvl - 30) * 85
    else
        base = max(80, 60 + lvl * 30)
    end
    local cls = readClassification(unit)
    local inInstance = false
    if type(IsInInstance) == "function" then
        local okI, v = pcall(IsInInstance)
        inInstance = okI and v == true
    end
    local mult = 1
    if cls == "worldboss" then
        mult = 70
    elseif cls == "elite" or cls == "rareelite" then
        -- Dire Maul / dungeon elites (e.g. Gordok Brute ~20k at 58) sit near 4.5x.
        mult = inInstance and 4.5 or 2.8
        if skull then
            mult = 6.5
        end
    elseif cls == "rare" then
        mult = 1.6
    elseif cls == "minus" or cls == "trivial" then
        mult = 0.5
    end
    return max(80, base * mult)
end
Engine.EstimateUnitMaxHP = estimateUnitMaxHP

-- Evaluates protected-health TTK and fatal-DoT alert alpha natively inside Blizzard's C++ curve API.
-- IT'S DEAD! is strictly gated on hasActivePlayerDoT == true and totalRemainingDoTDamage >= estCurrentHP.
local function evaluateProtectedUnit(unit, st, now, dotDmg, dotCount)
    st.secretTTKText = nil
    st.secretAlertText = nil
    st.secretAlertAlpha = nil

    if type(UnitHealthPercent) ~= "function" then
        return false
    end

    local inFight = Engine.inCombat or (InCombatLockdown and InCombatLockdown()) or false
    if st.baseFrac == nil or st.baseSeq ~= st.targetSeq then
        if not inFight then
            return false
        end
        st.baseFrac = 1.0
        st.baseTime = now
        st.baseSeq = st.targetSeq
        st.baseGUID = st.guid
        st.baseFallback = true
    end

    local baseFrac = st.baseFrac
    local dt = now - (st.baseTime or now)
    local eps = Engine.PROTECTED_EPS

    -- 1. Build & evaluate TTK lookup curve: h -> dt * h / (baseFrac - h)
    local roundedSec = nil
    if baseFrac > eps and dt >= Engine.PROTECTED_MIN_ELAPSED then
        local ttkCurve = st.ttkCurve or makeCurve()
        st.ttkCurve = ttkCurve
        if ttkCurve and ttkCurve.ClearPoints and ttkCurve.AddPoint then
            ttkCurve:ClearPoints()
            local steps = Engine.PROTECTED_SAMPLES
            local topH = max(0, min(1, baseFrac - eps))
            for idx = 0, steps - 1 do
                local h = topH * (idx / (steps - 1))
                local denom = baseFrac - h
                local cap = Engine.PROTECTED_MAX_TTK or Engine.MAX_TTK
                local sec = (denom > eps) and (dt * h / denom) or cap
                if sec < 0 then
                    sec = 0
                elseif sec > cap then
                    sec = cap
                end
                ttkCurve:AddPoint(h, sec)
            end
            local cap = Engine.PROTECTED_MAX_TTK or Engine.MAX_TTK
            ttkCurve:AddPoint(min(1, baseFrac), cap)
            if baseFrac < 1 then
                ttkCurve:AddPoint(1, cap)
            end

            local okSec, secretSec = pcall(UnitHealthPercent, unit, true, ttkCurve)
            if okSec and secretSec and C_StringUtil and type(C_StringUtil.RoundToNearestString) == "function" then
                local okR, rounded = pcall(C_StringUtil.RoundToNearestString, secretSec)
                if okR and rounded ~= nil then
                    roundedSec = rounded
                    if type(C_StringUtil.WrapString) == "function" then
                        local okW, wrappedTTK = pcall(C_StringUtil.WrapString, rounded, "TTK ~", "s")
                        if okW and wrappedTTK ~= nil then
                            st.secretTTKText = wrappedTTK
                        end
                        local okWA, wrappedAlert = pcall(C_StringUtil.WrapString, rounded, "IT'S DEAD! ~", "s")
                        if okWA and wrappedAlert ~= nil then
                            st.secretAlertText = wrappedAlert
                        end
                    end
                end
            end
        end
    end

    -- 2. Gate IT'S DEAD! strictly on lethal active player DoTs:
    --    hasActivePlayerDoT == true AND totalRemainingDoTDamage >= estCurrentHP (h <= dotDmg / estMaxHP).
    local hasDoT = (dotCount > 0 and isSafeNum(dotDmg) and dotDmg > 0)
    if hasDoT then
        local estMaxHP = estimateUnitMaxHP(unit, st.baseMaxH)
        local hFatal = (estMaxHP > 0) and (dotDmg / estMaxHP) or 0
        if hFatal > 0.004 then
            local alertCurve = st.alertCurve or makeCurve()
            st.alertCurve = alertCurve
            if alertCurve and alertCurve.ClearPoints and alertCurve.AddPoint then
                alertCurve:ClearPoints()
                if hFatal >= 0.995 then
                    alertCurve:AddPoint(0, 1)
                    alertCurve:AddPoint(1, 1)
                else
                    alertCurve:AddPoint(0, 1)
                    alertCurve:AddPoint(hFatal, 1)
                    alertCurve:AddPoint(min(1, hFatal + 0.004), 0)
                    alertCurve:AddPoint(1, 0)
                end
                local okA, secretAlpha = pcall(UnitHealthPercent, unit, true, alertCurve)
                if okA and secretAlpha then
                    st.secretAlertAlpha = secretAlpha
                    if not st.secretAlertText then
                        st.secretAlertText = "IT'S DEAD!"
                    end
                end
            end
        end
    end

    return (st.secretTTKText ~= nil) or (st.secretAlertAlpha ~= nil) or (roundedSec ~= nil)
end

---------------------------------------------------------------------------
-- DoT damage model (secret-safe; UNIT_SPELLCAST_SUCCEEDED + UNIT_AURA)
---------------------------------------------------------------------------

local DESC_TTL = 12
local descCache = {}
local scanTotal = 0
local scanCount = 0

local function playerLevel()
    local lvl = 1
    if type(UnitLevel) == "function" then
        local ok, v = pcall(UnitLevel, "player")
        if ok and isSafeNum(v) and v > 0 then
            lvl = v
        end
    end
    return lvl
end

local function getScanTooltip()
    if Engine.scanTip then
        return Engine.scanTip
    end
    if not CreateFrame then
        return nil
    end
    local tip = CreateFrame("GameTooltip", "XiusItsDeadScanTip", nil, "GameTooltipTemplate")
    if tip and tip.SetOwner then
        pcall(tip.SetOwner, tip, _G.WorldFrame or UIParent, "ANCHOR_NONE")
    end
    Engine.scanTip = tip
    return tip
end

local function readTooltipInfoText(spellID)
    if not (C_TooltipInfo and type(C_TooltipInfo.GetSpellByID) == "function") then
        return nil
    end
    local ok, data = pcall(C_TooltipInfo.GetSpellByID, spellID)
    if not ok or type(data) ~= "table" or isSecretVal(data) or isSecretTable(data) then
        return nil
    end
    local lines = data.lines
    if type(lines) ~= "table" or isSecretVal(lines) or isSecretTable(lines) then
        return nil
    end
    local parts = {}
    for i = 1, #lines do
        local line = lines[i]
        if type(line) == "table" and not isSecretVal(line) then
            local left = line.leftText
            if isSafeStr(left) and left ~= "" then
                parts[#parts + 1] = left
            end
        end
    end
    if #parts > 0 then
        return table.concat(parts, "\n")
    end
    return nil
end

local function readScanTipText(spellID)
    local tip = getScanTooltip()
    if not tip or type(tip.SetSpellByID) ~= "function" then
        return nil
    end
    pcall(tip.ClearLines, tip)
    local ok = pcall(tip.SetSpellByID, tip, spellID)
    if not ok then
        return nil
    end
    local parts = {}
    for i = 1, 10 do
        local fs = _G["XiusItsDeadScanTipTextLeft" .. i]
        if fs and type(fs.GetText) == "function" then
            local okT, t = pcall(fs.GetText, fs)
            if okT and isSafeStr(t) and t ~= "" then
                parts[#parts + 1] = t
            end
        end
    end
    if #parts > 0 then
        return table.concat(parts, "\n")
    end
    return nil
end

local function readSpellDescription(spellID)
    if spellID == nil then
        return nil
    end
    -- 1. Live spellbook tooltip via C_TooltipInfo (includes AP/SP/talents/ranks).
    local tipText = readTooltipInfoText(spellID)
    if tipText and isSafeStr(tipText) and tipText:find("damage", 1, true) then
        return tipText
    end
    -- 2. Direct C_Spell.GetSpellDescription.
    if C_Spell and type(C_Spell.GetSpellDescription) == "function" then
        local ok, v = pcall(C_Spell.GetSpellDescription, spellID)
        if ok and isSafeStr(v) and v ~= "" then
            return v
        end
    end
    -- 3. Hidden scanning GameTooltip fallback.
    local scanText = readScanTipText(spellID)
    if isSafeStr(scanText) and scanText ~= "" then
        return scanText
    end
    return tipText
end

-- Reads live periodic damage from spell tooltip/description text.
-- Handles finishers ("1 point : X damage over Y sec ... 5 points : Z damage over Y sec"),
-- upfront+DoT clauses ("X damage and an additional Y damage over Z sec" -> takes last clause),
-- and "X damage every Y sec" / "X damage each second for Y sec".
-- Returns damagePerTick, tickInterval, totalDuration (or nil).
local function tickFromDescription(text, interval, comboPoints)
    if not isSafeStr(text) or text == "" then
        return nil, nil, nil
    end
    local clean = text:gsub("|c%x%x%x%x%x%x%x%x", "")
    clean = clean:gsub("|r", "")
    for _ = 1, 2 do
        clean = clean:gsub("(%d),(%d%d%d)%f[^%d]", "%1%2")
    end
    if clean:find("[Cc]oats a weapon") or clean:find("^Heals") then
        return nil, nil, nil
    end

    local iv = (isSafeNum(interval) and interval > 0) and interval or 3

    -- Finisher per-combo-point table (Rip, Rupture).
    if clean:find("Finishing move", 1, true) or clean:find("points?%s*:%s*%d+") then
        local byPoints, highest = {}, 0
        for ptsStr, amtStr, durStr in clean:gmatch("(%d+)%s*points?%s*:%s*(%d+)%s*[%a ]-damage over (%d+%.?%d*) sec") do
            local pts = tonumber(ptsStr)
            local amt = tonumber(amtStr)
            local dur = tonumber(durStr)
            if pts and amt and dur and amt > 0 and dur > 0 then
                byPoints[pts] = { total = amt, duration = dur }
                if pts > highest then
                    highest = pts
                end
            end
        end
        if highest > 0 then
            local cp = (isSafeNum(comboPoints) and comboPoints >= 1) and floor(comboPoints) or highest
            cp = max(1, min(cp, highest))
            local picked = byPoints[cp] or byPoints[highest]
            if picked then
                local ticks = max(1, floor(picked.duration / iv + 0.5))
                return picked.total / ticks, iv, picked.duration
            end
        end
    end

    -- Standard "X [school] damage over Y sec": take the LAST clause so upfront hits
    -- ("X damage and an additional Y damage over Z sec") yield the periodic damage.
    local lastTotal, lastDur
    for totalStr, durStr in clean:gmatch("(%d+)%s*[%a ]-damage over (%d+%.?%d*) sec") do
        local t = tonumber(totalStr)
        local d = tonumber(durStr)
        if t and d and t > 0 and d > 0 then
            lastTotal, lastDur = t, d
        end
    end
    if lastTotal and lastDur then
        local ticks = max(1, floor(lastDur / iv + 0.5))
        return lastTotal / ticks, iv, lastDur
    end

    -- "X [school] damage each second for Y sec"
    local eachStr, eachDurStr = clean:match("(%d+)%s*[%a ]-damage each second for (%d+%.?%d*) sec")
    if eachStr and eachDurStr then
        local eachAmt = tonumber(eachStr)
        local eachDur = tonumber(eachDurStr)
        if eachAmt and eachDur and eachAmt > 0 and eachDur > 0 then
            return eachAmt, 1, eachDur
        end
    end

    -- "X [school] damage every Y sec"
    local tickStr, everyStr = clean:match("(%d+)%s*[%a ]-damage every (%d+%.?%d*) sec")
    if tickStr then
        local tick = tonumber(tickStr)
        local every = tonumber(everyStr)
        if tick and tick > 0 then
            local lasts = tonumber(clean:match("[Ll]asts (%d+%.?%d*) sec") or "")
            return tick, (every and every > 0) and every or iv, lasts
        end
    end

    return nil, nil, nil
end

-- Resolve a DoT spell name.
-- allowSecretId: only for UNIT_SPELLCAST_SUCCEEDED (player). C APIs may return a readable
-- name from a secret cast spellID. Aura scans must NOT pass secret IDs here — that would
-- mis-attribute every secret debuff. Never use a secret spellID as a Lua table key.
local function resolveAuraName(name, spellID, allowSecretId)
    if isSafeStr(name) and name ~= "" then
        return name
    end
    if spellID == nil then
        return nil
    end
    local idIsSafe = isSafeNum(spellID) and spellID > 0
    if idIsSafe then
        local byId = Const and Const.DOT_SPELL_IDS and Const.DOT_SPELL_IDS[spellID]
        if isSafeStr(byId) and byId ~= "" then
            return byId
        end
    end
    if not idIsSafe and not allowSecretId then
        return nil
    end
    if C_Spell and type(C_Spell.GetSpellName) == "function" then
        local ok, v = pcall(C_Spell.GetSpellName, spellID)
        if ok and isSafeStr(v) and v ~= "" then
            return v
        end
    end
    if C_Spell and type(C_Spell.GetSpellInfo) == "function" then
        local ok, info = pcall(C_Spell.GetSpellInfo, spellID)
        if ok and type(info) == "table" and not isSecretVal(info) and isSafeStr(info.name) and info.name ~= "" then
            return info.name
        end
    end
    return nil
end

local function readPlayerAP()
    if type(UnitAttackPower) ~= "function" then
        return 0
    end
    local ok, base, pos, neg = pcall(UnitAttackPower, "player")
    if not ok then
        return 0
    end
    local total = 0
    if isSafeNum(base) then
        total = total + base
    end
    if isSafeNum(pos) then
        total = total + pos
    end
    if isSafeNum(neg) then
        total = total + neg
    end
    return max(0, total)
end

local function readPlayerSP()
    local best = 0
    if type(GetSpellBonusDamage) == "function" then
        for school = 2, 7 do
            local ok, v = pcall(GetSpellBonusDamage, school)
            if ok and isSafeNum(v) and v > best then
                best = v
            end
        end
    end
    return best
end

local function readComboPoints()
    if type(GetComboPoints) == "function" then
        local ok, cp = pcall(GetComboPoints, "player", "target")
        if ok and isSafeNum(cp) and cp > 0 then
            return floor(cp)
        end
    end
    if type(UnitPower) == "function" then
        local pType = (Enum and Enum.PowerType and Enum.PowerType.ComboPoints) or 4
        local ok, cp = pcall(UnitPower, "player", pType)
        if ok and isSafeNum(cp) and cp > 0 then
            return floor(cp)
        end
    end
    return 0
end

-- Seed tick: level baseline + AP/SP coefficients (and combo-point scaling for finishers)
-- when tooltip text is empty/secret.
function Engine.GetSeedTickDamage(spellName, comboPoints)
    local seeds = Const and Const.DOT_SEEDS
    local seed = seeds and spellName and seeds[spellName]
    local factor = (seed and seed[2]) or 1.4
    local tick = playerLevel() * factor
    local power = Const and Const.DOT_POWER and Const.DOT_POWER[spellName]
    if power then
        if isSafeNum(power.ap) and power.ap > 0 then
            tick = tick + readPlayerAP() * power.ap
        end
        if isSafeNum(power.sp) and power.sp > 0 then
            tick = tick + readPlayerSP() * power.sp
        end
        if power.finisher then
            local cp = (isSafeNum(comboPoints) and comboPoints >= 1) and min(5, floor(comboPoints)) or 5
            tick = tick * (0.28 + 0.144 * cp)
        end
    end
    return floor(max(10, tick))
end

function Engine.GetBaseTickDamage(spellName)
    local live = spellName and Engine.dotTickLive[spellName]
    if isSafeNum(live) and live > 0 then
        return live
    end
    local cached = spellName and Engine.dotTickCache[spellName]
    if isSafeNum(cached) and cached > 0 then
        return cached
    end
    return Engine.GetSeedTickDamage(spellName)
end

-- Seeds dotTickCache for every DoT / bleed we know so the overlay paints on the first tick.
-- Parsed (real) description values are never overwritten by seeds.
function Engine.SeedDotTicks()
    local seeds = Const and Const.DOT_SEEDS
    if seeds then
        for name in pairs(seeds) do
            if not Engine.dotTickParsed[name] then
                Engine.dotTickCache[name] = Engine.GetSeedTickDamage(name)
            end
        end
    end
    local known = Const and Const.KNOWN_TICKS
    if known then
        for name in pairs(known) do
            if Engine.dotTickCache[name] == nil then
                Engine.dotTickCache[name] = Engine.GetSeedTickDamage(name)
            end
        end
    end
end

-- Live tick damage from the spell tooltip/description (cached 12s per spell+cp), else seed/cache.
local function resolveTick(name, spellID, interval, now, comboPoints)
    if spellID == nil then
        return nil, nil, nil
    end
    local cp = (isSafeNum(comboPoints) and comboPoints >= 1) and floor(comboPoints) or 0
    if isSafeNum(spellID) and spellID > 0 then
        local cacheKey = spellID * 10 + cp
        local e = descCache[cacheKey]
        if not e then
            e = { at = -999 }
            descCache[cacheKey] = e
        end
        if (now - e.at) >= DESC_TTL then
            e.at = now
            e.tick, e.interval, e.duration = tickFromDescription(readSpellDescription(spellID), interval, cp > 0 and cp or nil)
        end
        if e.tick then
            Engine.dotTickCache[name] = e.tick
            Engine.dotTickParsed[name] = true
            return e.tick, e.interval or interval, e.duration
        end
    else
        -- Secret spellID from UNIT_SPELLCAST_SUCCEEDED: C APIs may still return a readable description.
        local tick, iv, dur = tickFromDescription(readSpellDescription(spellID), interval, cp > 0 and cp or nil)
        if tick then
            Engine.dotTickCache[name] = tick
            Engine.dotTickParsed[name] = true
            return tick, iv or interval, dur
        end
    end
    return nil, nil, nil
end

---------------------------------------------------------------------------
-- Combat-safe active-player DoT lists (NEVER keyed by a secret UnitGUID).
-- targetDoTs / focusDoTs are plain arrays of entries. Identity for the current
-- target is a non-secret snapshot (name + level + classification) reset on
-- PLAYER_TARGET_CHANGED. Seeded instantly by UNIT_SPELLCAST_SUCCEEDED.
---------------------------------------------------------------------------

Engine.targetDoTs = Engine.targetDoTs or {}
Engine.focusDoTs = Engine.focusDoTs or {}
Engine.plateDoTs = Engine.plateDoTs or {}
Engine.targetID = Engine.targetID or {}
Engine.focusID = Engine.focusID or {}
Engine.dotTickLive = Engine.dotTickLive or {}
Engine.debugList = nil

-- Seconds either side of an expected tick (matches Forever DoT tracker windows).
local TICK_MATCH_WINDOW = 0.45
local TICK_MATCH_WINDOW_ANCHORED = 0.25
local MISSED_TICKS_BEFORE_DROP = 2

local scanSeen = {}
local scanList = nil

local function dotInterval(name)
    local known = Const and Const.KNOWN_TICKS and Const.KNOWN_TICKS[name]
    if isSafeNum(known) and known > 0 then
        return known
    end
    local seed = Const and Const.DOT_SEEDS and Const.DOT_SEEDS[name]
    if seed and isSafeNum(seed[1]) and seed[1] > 0 then
        return seed[1]
    end
    return 3
end

function Engine.IsDotSpell(name)
    if not isSafeStr(name) or name == "" then
        return false
    end
    if Const and Const.IGNORED and Const.IGNORED[name] then
        return false
    end
    return (Const and Const.DOT_SEEDS and Const.DOT_SEEDS[name] ~= nil)
        or (Const and Const.KNOWN_TICKS and Const.KNOWN_TICKS[name] ~= nil)
        or (Const and Const.DOT_DURATIONS and Const.DOT_DURATIONS[name] ~= nil)
        or false
end

local function findDotEntry(list, name)
    if not list or not name then
        return nil, nil
    end
    for i = 1, #list do
        local e = list[i]
        if e and e.name == name then
            return e, i
        end
    end
    return nil, nil
end

local function unitDotList(unit, createIfPlate)
    if unit == "target" then
        return Engine.targetDoTs
    end
    if unit == "focus" then
        return Engine.focusDoTs
    end
    if isSafeStr(unit) and unit ~= "" then
        local list = Engine.plateDoTs[unit]
        if not list and createIfPlate then
            list = {}
            Engine.plateDoTs[unit] = list
        end
        return list
    end
    return Engine.targetDoTs
end

local function unitDotID(unit)
    if unit == "focus" then
        return Engine.focusID
    end
    return Engine.targetID
end

-- Non-secret identity snapshot. Never stores a GUID (may be secret in combat).
function Engine.CaptureUnitID(unit)
    local id = unitDotID(unit)
    for k in pairs(id) do
        id[k] = nil
    end
    if type(UnitName) == "function" then
        local ok, n = pcall(UnitName, unit)
        if ok and isSafeStr(n) and n ~= "" then
            id.name = n
        end
    end
    if type(UnitLevel) == "function" then
        local ok, lvl = pcall(UnitLevel, unit)
        if ok and isSafeNum(lvl) then
            id.level = lvl
        end
    end
    local cls = readClassification(unit)
    if isSafeStr(cls) then
        id.class = cls
    end
    id.seq = (Engine.state[unit] and Engine.state[unit].targetSeq) or 0
    id.at = GetTime()
    return id
end

function Engine.ClearUnitDots(unit)
    local list = unitDotList(unit)
    if list then
        for i = #list, 1, -1 do
            list[i] = nil
        end
    end
    if unit == "target" or unit == "focus" then
        Engine.CaptureUnitID(unit)
    elseif isSafeStr(unit) then
        Engine.plateDoTs[unit] = nil
    end
end

-- Best known per-tick damage: live periodic average, then tooltip/description, then AP/SP seed.
local function bestTick(name, spellID, interval, now, comboPoints)
    local live = Engine.dotTickLive[name]
    if isSafeNum(live) and live > 0 then
        return live, interval, nil
    end
    local tick, iv, dur = resolveTick(name, spellID, interval, now, comboPoints)
    if tick then
        return tick, iv or interval, dur
    end
    local cached = name and Engine.dotTickCache[name]
    if isSafeNum(cached) and cached > 0 and Engine.dotTickParsed[name] then
        return cached, interval, nil
    end
    return Engine.GetSeedTickDamage(name, comboPoints), interval, nil
end

-- Stacking DoTs (Lacerate): keep the first-cast tick beat; only bump stacks and
-- extend expiry from the rhythm slot (never re-anchor applied/firstTickAt).
local function stackOnto(e, previous, cap, now, dur, interval)
    local anchor = previous.firstTickAt or previous.applied or now
    if not isSafeNum(anchor) then
        anchor = now
    end
    local iv = (isSafeNum(previous.interval) and previous.interval > 0) and previous.interval
        or (isSafeNum(interval) and interval > 0) and interval or 3
    local slot = anchor + max(0, floor((now - anchor) / iv)) * iv
    local nextTick = previous.nextTickAt
    while isSafeNum(nextTick) and iv > 0 and (slot + iv) < (nextTick - TICK_MATCH_WINDOW) do
        slot = slot + iv
    end
    e.stacks = min(cap, (previous.stacks or 1) + 1)
    e.applied = slot
    e.firstTickAt = previous.firstTickAt or previous.applied
    e.interval = iv
    e.nextTickAt = slot + iv
    e.expires = slot + dur
    e.duration = dur
    e.lastTick = previous.lastTick
    e.tickSum = previous.tickSum or 0
    e.tickCount = previous.tickCount or 0
    e.tick = previous.tick
    e.missed = previous.missed or 0
end

function Engine.ApplyUnitDot(unit, name, spellID, now, duration, source, comboPoints)
    if not isSafeStr(name) or not Engine.IsDotSpell(name) then
        return nil
    end
    now = now or GetTime()
    local list = unitDotList(unit, true)
    if not list then
        return nil
    end
    local previous = findDotEntry(list, name)
    local e = previous
    if not e then
        e = { tickSum = 0, tickCount = 0, stacks = 0, missed = 0 }
        list[#list + 1] = e
    end
    local interval = dotInterval(name)
    local resolvedTick, resolvedIv, resolvedDur = bestTick(name, spellID, interval, now, comboPoints)
    local dur = (isSafeNum(duration) and duration > 0) and duration
        or (isSafeNum(resolvedDur) and resolvedDur > 0) and resolvedDur
        or (Const and Const.DOT_DURATIONS and Const.DOT_DURATIONS[name]) or 12
    local stackCap = Const and Const.STACKING_DOTS and Const.STACKING_DOTS[name]

    e.name = name
    -- Only store a non-secret spellID (never use a secret as a table field that might be keyed later).
    if isSafeNum(spellID) and spellID > 0 then
        e.spellID = spellID
    end
    e.source = source or "cast"
    e.lastSeen = now
    e.comboPoints = (isSafeNum(comboPoints) and comboPoints >= 1) and floor(comboPoints) or e.comboPoints

    if previous and isSafeNum(stackCap) and stackCap > 1 and (previous.stacks or 0) >= 1 then
        stackOnto(e, previous, stackCap, now, dur, resolvedIv or interval)
    else
        e.applied = now
        e.expires = now + dur
        e.duration = dur
        e.stacks = 1
        e.nextTickAt = now + (resolvedIv or interval)
        e.firstTickAt = nil
        e.missed = 0
        if e.tickCount > 0 then
            e.interval = e.interval or resolvedIv or interval
            e.tick = e.tick or resolvedTick or Engine.GetSeedTickDamage(name, comboPoints)
        else
            e.tick, e.interval = resolvedTick, resolvedIv or interval
        end
    end
    if not isSafeNum(e.interval) or e.interval <= 0 then
        e.interval = interval
    end
    if not isSafeNum(e.tick) or e.tick <= 0 then
        e.tick = Engine.GetSeedTickDamage(name, comboPoints)
    end
    if not isSafeNum(e.nextTickAt) then
        e.nextTickAt = (e.applied or now) + e.interval
    end
    return e
end

-- Readable tick amount: learn size + anchor rhythm.
function Engine.TickUnitDot(unit, name, spellID, amount, now)
    if not isSafeStr(name) or not isSafeNum(amount) or amount <= 0 then
        return
    end
    now = now or GetTime()
    local list = unitDotList(unit)
    local e = findDotEntry(list, name)
    if not e then
        e = Engine.ApplyUnitDot(unit, name, spellID, now, nil, "tick")
        if not e then
            return
        end
    end
    e.tickSum = (e.tickSum or 0) + amount
    e.tickCount = (e.tickCount or 0) + 1
    e.tick = e.tickSum / e.tickCount
    e.lastTick = now
    e.lastSeen = now
    e.missed = 0
    if not e.firstTickAt then
        e.firstTickAt = now
        -- Re-expire from observed first-tick rhythm.
        if isSafeNum(e.duration) and e.duration > 0 then
            e.expires = now + e.duration
        end
    end
    local iv = e.interval or dotInterval(name)
    e.nextTickAt = now + iv
    local live = Engine.dotTickLive[name]
    Engine.dotTickLive[name] = (isSafeNum(live) and live > 0) and (live * 0.7 + amount * 0.3) or amount
end

-- Secret UNIT_COMBAT amount (normal in combat): advance schedule without teaching size.
-- Physical bleeds before firstTickAt only count the slot — never re-anchor (stops white-hit drift).
function Engine.HiddenTickUnitDot(unit, name, now, schoolHint)
    if not isSafeStr(name) then
        return
    end
    now = now or GetTime()
    local list = unitDotList(unit)
    local e = findDotEntry(list, name)
    if not e or not isSafeNum(e.expires) or e.expires < now then
        return
    end
    local iv = e.interval or dotInterval(name)
    if not isSafeNum(iv) or iv <= 0 then
        return
    end
    local physical = (schoolHint == 1 or schoolHint == "Physical" or schoolHint == "physical")
    e.lastSeen = now
    e.missed = 0
    if not e.firstTickAt then
        if physical then
            -- Count on schedule only; keep applied beat.
            local expected = e.nextTickAt or ((e.applied or now) + iv)
            if abs(now - expected) <= TICK_MATCH_WINDOW then
                e.nextTickAt = expected + iv
                e.lastTick = now
            end
            return
        end
        e.firstTickAt = now
        if isSafeNum(e.duration) and e.duration > 0 then
            e.expires = now + e.duration
        end
    end
    e.lastTick = now
    e.nextTickAt = now + iv
end

-- When health is readable, a drop that lands on exactly one due DoT refines that
-- tick. Spikes (direct hits) larger than 4x the expected stacked tick are ignored.
function Engine.LearnTickFromHealthDrop(unit, prevHP, curHP, now)
    if not isSafeNum(prevHP) or not isSafeNum(curHP) then
        return
    end
    local drop = prevHP - curHP
    if drop < 1 then
        return
    end
    local list = unitDotList(unit)
    if not list or #list == 0 then
        return
    end
    now = now or GetTime()
    local due, dueCount = nil, 0
    for i = 1, #list do
        local e = list[i]
        if e and isSafeStr(e.name) and isSafeNum(e.expires) and e.expires > now
            and isSafeNum(e.interval) and e.interval > 0 then
            local window = e.firstTickAt and TICK_MATCH_WINDOW_ANCHORED or TICK_MATCH_WINDOW
            local expected = e.nextTickAt
                or (e.lastTick and (e.lastTick + e.interval))
                or ((e.applied or now) + e.interval)
            if isSafeNum(expected) and abs(now - expected) <= window then
                due, dueCount = e, dueCount + 1
            end
        end
    end
    if dueCount ~= 1 or not due then
        return
    end
    local stacks = (isSafeNum(due.stacks) and due.stacks > 1) and due.stacks or 1
    local per = due.tick or Engine.GetSeedTickDamage(due.name)
    if isSafeNum(per) and per > 0 and drop > (per * stacks * 4) then
        return
    end
    Engine.TickUnitDot(unit, due.name, due.spellID, drop / stacks, now)
end

function Engine.RemoveUnitDot(unit, name)
    local list = unitDotList(unit)
    local _, idx = findDotEntry(list, name)
    if idx then
        tremove(list, idx)
    end
end

-- Drop expired DoTs; advance overdue nextTick slots; drop never-ticked DoTs after
-- MISSED_TICKS_BEFORE_DROP observable misses (resisted/immune).
function Engine.PruneUnitDots(unit, now)
    now = now or GetTime()
    local list = unitDotList(unit)
    if not list then
        return
    end
    local observable = Engine.IsAliveAttackable and Engine.IsAliveAttackable(unit)
    for i = #list, 1, -1 do
        local e = list[i]
        if not e then
            tremove(list, i)
        elseif isSafeNum(e.expires) and e.expires < (now - TICK_MATCH_WINDOW) then
            tremove(list, i)
        else
            local iv = e.interval or (e.name and dotInterval(e.name)) or 3
            if isSafeNum(iv) and iv > 0 then
                local nextAt = e.nextTickAt
                    or (e.lastTick and (e.lastTick + iv))
                    or (e.applied and (e.applied + iv))
                if isSafeNum(nextAt) then
                    local advanced = false
                    while nextAt < (now - TICK_MATCH_WINDOW) and isSafeNum(e.expires) and nextAt <= (e.expires + iv / 2) do
                        nextAt = nextAt + iv
                        advanced = true
                        if observable and (not e.firstTickAt) and (e.tickCount or 0) == 0 then
                            e.missed = (e.missed or 0) + 1
                        end
                    end
                    if advanced then
                        e.nextTickAt = nextAt
                    end
                    -- A cast-seeded DoT stays until it expires. Dropping it after two
                    -- unmatched ticks hid the fill while the bleed was still killing.
                end
            end
        end
    end
end

function Engine.PruneDotState(now)
    Engine.PruneUnitDots("target", now)
    Engine.PruneUnitDots("focus", now)
    for unit, list in pairs(Engine.plateDoTs) do
        Engine.PruneUnitDots(unit, now)
        if not Engine.plates[unit] and #list == 0 then
            Engine.plateDoTs[unit] = nil
        end
    end
end

local function addDamage(name, rem, interval, tick, source)
    if not isSafeNum(rem) or rem <= 0.15 or not isSafeNum(interval) or interval <= 0 or not isSafeNum(tick) then
        return false
    end
    local ticks = ceil(rem / interval)
    if ticks < 1 then
        return false
    end
    scanTotal = scanTotal + (ticks * tick)
    scanCount = scanCount + 1
    scanSeen[name] = true
    local dbg = Engine.debugList
    if dbg then
        dbg[#dbg + 1] = format("%s %.1fs %dx%d (%s)", name, rem, ticks, floor(tick + 0.5), tostring(source))
    end
    return true
end

local function syncTrackedFromAura(unit, name, spellID, expTime, duration, applications, now)
    name = resolveAuraName(name, spellID)
    if not name or scanSeen[name] then
        return
    end
    if Const and Const.IGNORED and Const.IGNORED[name] then
        return
    end
    local list = scanList
    local entry = list and findDotEntry(list, name)
    local known = Engine.IsDotSpell(name)
        or (isSafeNum(Engine.dotTickCache[name]) and Engine.dotTickCache[name] > 0)

    -- Aura present but timer secret: keep / seed the tracked entry for this unit only.
    if not isSafeNum(expTime) then
        if known then
            if not entry then
                entry = Engine.ApplyUnitDot(unit, name, spellID, now, nil, "aura")
                scanList = unitDotList(unit)
            elseif entry then
                entry.lastSeen = now
            end
        end
        return
    end
    if expTime <= now then
        return
    end

    local interval = dotInterval(name)
    local tick, iv
    if entry and entry.tickCount and entry.tickCount > 0 then
        tick, iv = entry.tick, entry.interval
    else
        tick, iv = bestTick(name, spellID, interval, now)
        if not known and not Engine.dotTickParsed[name] then
            return
        end
    end
    local stacks = 1
    local stackCap = Const and Const.STACKING_DOTS and Const.STACKING_DOTS[name]
    if isSafeNum(applications) and applications > 1 then
        stacks = isSafeNum(stackCap) and min(stackCap, floor(applications)) or floor(applications)
        tick = tick * stacks
    elseif entry and isSafeNum(entry.stacks) and entry.stacks > 1 then
        stacks = entry.stacks
        tick = tick * stacks
    end
    interval = iv or interval
    if entry then
        entry.expires = expTime
        entry.lastSeen = now
        entry.stacks = stacks
        if isSafeNum(duration) and duration > 0 then
            entry.duration = duration
        end
    elseif known then
        -- Readable aura but no cast entry yet: seed so combat cast-fallback stays warm.
        entry = Engine.ApplyUnitDot(unit, name, spellID, now, duration, "aura")
        if entry then
            entry.stacks = stacks
            entry.expires = expTime
            scanList = unitDotList(unit)
        end
    end

    local rem = expTime - now
    if isSafeNum(duration) and duration > 0 and rem > duration then
        rem = duration
    end
    addDamage(name, rem, interval, tick, "aura")
end

local function scanAuraEntry(unit, aura, now)
    local src = aura.sourceUnit
    if not isSafeStr(src) or src == "player" or src == "pet" or src == "vehicle" then
        syncTrackedFromAura(unit, aura.name, aura.spellId, aura.expirationTime,
            aura.duration, aura.applications, now)
    end
end

-- Secret table helper consolidated at top of Engine.lua.

-- TargetFrameDebuff1..16: sync remaining timers from visible cooldown frames when readable.
function Engine.SyncTargetFrameDebuffs(now)
    now = now or GetTime()
    local list = Engine.targetDoTs
    for i = 1, 16 do
        local btn = _G["TargetFrameDebuff" .. i]
        if type(btn) ~= "table" then
            break
        end
        local rem
        local cd = btn.cooldown or btn.Cooldown
        if type(cd) == "table" and type(cd.GetCooldownTimes) == "function" then
            local ok, start, duration = pcall(cd.GetCooldownTimes, cd)
            if ok and isSafeNum(start) and isSafeNum(duration) and duration > 0 and start > 0 then
                rem = (start + duration) - now
            end
        end
        if isSafeNum(rem) and rem > 0.15 then
            -- Match a tracked DoT whose remaining time is close (same order of magnitude).
            for j = 1, #list do
                local e = list[j]
                if e and isSafeNum(e.expires) then
                    local tracked = e.expires - now
                    if tracked > 0 and abs(tracked - rem) < 2.5 then
                        e.expires = now + rem
                        e.lastSeen = now
                        break
                    end
                end
            end
        end
    end
end

local function addTrackedDots(now)
    if not scanList then
        return
    end
    for i = 1, #scanList do
        local e = scanList[i]
        if e and isSafeStr(e.name) and not scanSeen[e.name] and isSafeNum(e.expires) and e.expires > now then
            local tick = e.tick or Engine.GetBaseTickDamage(e.name)
            local stacks = (isSafeNum(e.stacks) and e.stacks > 1) and e.stacks or 1
            if isSafeNum(tick) and tick > 0 then
                addDamage(e.name, e.expires - now, e.interval or dotInterval(e.name),
                    tick * stacks, e.source or "cast")
            end
        end
    end
end

function Engine.ComputeRemainingDoTDamage(unit, now)
    if not unit then
        return 0, 0
    end
    now = now or GetTime()
    scanTotal = 0
    scanCount = 0
    for k in pairs(scanSeen) do
        scanSeen[k] = nil
    end
    scanList = unitDotList(unit)
    Engine.PruneUnitDots(unit, now)

    -- 1. Centralized XiusCore AuraCache (one scan per unit; empty lists still count as a hit).
    local cacheHit = false
    if XiusCore and XiusCore.UseService then
        local ac = State.auraCache
        if ac == nil then
            ac = XiusCore:UseService("AuraCache") or false
            State.auraCache = ac
        end
        if ac then
            if platesEnabled() and ac.EnableNameplateAuras then
                pcall(ac.EnableNameplateAuras, ac)
            end
            local getter = ac.GetUnitPlayerDebuffs or ac.GetTargetPlayerDebuffs
            if getter then
                local okL, list
                if ac.GetUnitPlayerDebuffs then
                    okL, list = pcall(ac.GetUnitPlayerDebuffs, ac, unit)
                elseif unit == "target" then
                    okL, list = pcall(ac.GetTargetPlayerDebuffs, ac)
                end
                if okL and type(list) == "table" and not isSecretTable(list) then
                    for i = 1, #list do
                        local aura = list[i]
                        if type(aura) == "table" and not isSecretTable(aura) then
                            pcall(scanAuraEntry, unit, aura, now)
                        end
                    end
                    cacheHit = true
                end
            end
        end
    end

    -- 2. Indexed C_UnitAuras scan of auras cast by the player.
    local auraFn = C_UnitAuras and (C_UnitAuras.GetDebuffDataByIndex or C_UnitAuras.GetAuraDataByIndex)
    if not cacheHit and auraFn then
        local useDebuffFn = (auraFn == C_UnitAuras.GetDebuffDataByIndex)
        for i = 1, 40 do
            local ok, aura
            if useDebuffFn then
                ok, aura = pcall(auraFn, unit, i, "PLAYER")
            else
                ok, aura = pcall(auraFn, unit, i, "HARMFUL|PLAYER")
            end
            if not ok or type(aura) ~= "table" then
                break
            end
            if not isSecretTable(aura) then
                pcall(scanAuraEntry, unit, aura, now)
            end
        end
    end

    -- 3. TargetFrame debuff button cooldown sync (non-secret timers only).
    if unit == "target" then
        pcall(Engine.SyncTargetFrameDebuffs, now)
    end

    -- 4. Cast-tracked DoTs whose auras were unreadable (secret) or not yet visible.
    addTrackedDots(now)

    return scanTotal, scanCount
end

---------------------------------------------------------------------------
-- Player cast feed for the DoT lists (secret-safe)
---------------------------------------------------------------------------

-- Combat-safe cast tracker. spellID may be secret in combat; still pass it to C_Spell.GetSpellName
-- / C_Spell.GetSpellInfo so the readable DoT name can be recovered without reading secret fields.
function Engine.OnPlayerCast(spellID)
    if State.db and State.db.enabled == false then
        return
    end
    if spellID == nil then
        return
    end
    -- Reject only obvious non-IDs; secret numbers are allowed through to C APIs.
    if isSafeNum(spellID) and spellID <= 0 then
        return
    end
    if (not isSafeNum(spellID)) and (not isSecretVal(spellID)) then
        return
    end
    local name = resolveAuraName(nil, spellID, true)
    if not name or not Engine.IsDotSpell(name) then
        return
    end
    if not Engine.CanPaintUnit("target") then
        return
    end
    local now = GetTime()
    local cp = readComboPoints()
    if cp <= 0 and isSafeNum(Engine.lastComboPoints) and Engine.lastComboPoints > 0 then
        cp = Engine.lastComboPoints
    end
    local seeded = Engine.ApplyUnitDot("target", name, spellID, now, nil, "cast", cp > 0 and cp or nil)
    if type(UnitIsUnit) == "function" then
        for plateUnit in pairs(Engine.plates) do
            local ok, same = pcall(UnitIsUnit, plateUnit, "target")
            if ok and not isSecretVal(same) and same == true then
                Engine.ApplyUnitDot(plateUnit, name, spellID, now, nil, "cast", cp > 0 and cp or nil)
            end
        end
    end
    if seeded then
        -- Paint immediately on the same frame the DoT lands.
        Engine.Kick()
        if ns.UI and ns.UI.PaintUnitBar then
            ns.UI.PaintUnitBar("target", now)
        end
        if ns.UI and ns.UI.PaintNameplates then
            ns.UI.PaintNameplates(now)
        end
    end
end

-- Dual UNIT_COMBAT path:
--   * readable amount → learn tick size + anchor rhythm
--   * secret amount (normal in combat) → advance schedule only (no size learn)
-- Covers target, focus, and nameplate1..40.
local function pickDueDot(list, now, window)
    local best, bestDist = nil, window + 1
    for i = 1, #list do
        local e = list[i]
        if e and isSafeNum(e.expires) and e.expires > now and isSafeNum(e.interval) and e.interval > 0 then
            local expected = e.nextTickAt
                or (e.lastTick and (e.lastTick + e.interval))
                or (e.applied and (e.applied + e.interval))
                or now
            local dist = abs(now - expected)
            if dist < bestDist then
                best, bestDist = e, dist
            end
        end
    end
    if best and bestDist <= window then
        return best
    end
    return nil
end

local function mirrorTick(unit, isPlate, fn, name, spellID, amount, now, schoolHint)
    if unit == "target" and type(UnitIsUnit) == "function" then
        for plateUnit in pairs(Engine.plates) do
            local ok, same = pcall(UnitIsUnit, plateUnit, "target")
            if ok and not isSecretVal(same) and same == true then
                fn(plateUnit, name, spellID, amount, now, schoolHint)
            end
        end
    elseif isPlate and type(UnitIsUnit) == "function" then
        local ok, same = pcall(UnitIsUnit, unit, "target")
        if ok and not isSecretVal(same) and same == true then
            fn("target", name, spellID, amount, now, schoolHint)
        end
    end
end

function Engine.OnUnitCombat(unit, action, descriptor, amount)
    if not isSafeStr(unit) then
        return
    end
    local isPlate = unit:find("^nameplate%d+$") ~= nil
    if unit ~= "target" and unit ~= "focus" and not isPlate then
        return
    end
    if not isSafeStr(action) then
        return
    end
    if action ~= "WOUND" and action ~= "PERIODIC" then
        return
    end
    local list = unitDotList(unit)
    if not list or #list == 0 then
        return
    end
    local now = GetTime()
    local amountReadable = isSafeNum(amount) and amount > 0
    local best = pickDueDot(list, now, amountReadable and TICK_MATCH_WINDOW or TICK_MATCH_WINDOW_ANCHORED)
    -- Before first tick, use the wider window so the opening hit can still match.
    if not best then
        best = pickDueDot(list, now, TICK_MATCH_WINDOW)
    end
    if not best then
        return
    end

    if amountReadable then
        Engine.TickUnitDot(unit, best.name, best.spellID, amount, now)
        local db = State.db
        if db then
            if type(db.ticks) ~= "table" then
                db.ticks = {}
            end
            if isSafeStr(best.name) and isSafeNum(best.tick) then
                db.ticks[best.name] = best.tick
                Engine.dotTickCache[best.name] = best.tick
                Engine.dotTickParsed[best.name] = true
            end
        end
        mirrorTick(unit, isPlate, function(u, n, id, amt, t)
            Engine.TickUnitDot(u, n, id, amt, t)
        end, best.name, best.spellID, amount, now)
    else
        -- Secret amount: school hint from descriptor when readable (Physical = 1).
        local schoolHint = nil
        if isSafeNum(descriptor) then
            schoolHint = descriptor
        elseif isSafeStr(descriptor) then
            schoolHint = descriptor
        end
        Engine.HiddenTickUnitDot(unit, best.name, now, schoolHint)
        mirrorTick(unit, isPlate, function(u, n, _, _, t, school)
            Engine.HiddenTickUnitDot(u, n, t, school)
        end, best.name, best.spellID, nil, now, schoolHint)
    end
end

-- Remembers readable max health per GUID so the overlay stays accurate once health turns secret.
local function rememberMaxHP(guid, maxH)
    if not guid or not isSafeNum(maxH) or maxH <= 0 or maxH == 100 then
        return
    end
    local cache = Engine.maxHPByGuid
    if cache[guid] == nil then
        if Engine.maxHPCount >= 96 then
            for k in pairs(cache) do
                cache[k] = nil
            end
            Engine.maxHPCount = 0
        end
        Engine.maxHPCount = Engine.maxHPCount + 1
    end
    cache[guid] = maxH
end

-- Everything the health-bar / nameplate overlays need for one unit.
-- Returns nil when the unit has no ticking player DoTs, else:
--   dotDamage, dotCount, estMaxHP, pct (0..1 or nil when secret), exactCurrentHP (or nil)
function Engine.GetDoTInfo(unit, now)
    -- Match Forever DoT marker: paint while the unit exists and is not plainly dead.
    if not Engine.CanPaintUnit(unit) then
        return nil
    end
    now = now or GetTime()
    local dotDmg, dotCount = Engine.ComputeRemainingDoTDamage(unit, now)
    if dotCount <= 0 or not isSafeNum(dotDmg) or dotDmg <= 0 then
        return nil
    end
    local cur, maxH, pct = Engine.ReadUnitHealth(unit)
    -- Always prefer raw UnitHealthMax (may be secret). StatusBars accept it in C++.
    local rawCur, rawMax = nil, nil
    do
        local okC, c = pcall(UnitHealth, unit)
        if okC and c ~= nil then
            rawCur = c
        end
        local okM, m = pcall(UnitHealthMax, unit)
        if okM and m ~= nil then
            rawMax = m
        end
    end
    local guid = readSafeGUID(unit)
    local exactCur = nil
    local estMax = nil
    if cur ~= nil and maxH ~= nil and maxH > 0 and maxH ~= 100 then
        exactCur = cur
        estMax = maxH
        rememberMaxHP(guid, maxH)
    else
        local st = Engine.state and Engine.state[unit]
        estMax = (guid and Engine.maxHPByGuid[guid]) or estimateUnitMaxHP(unit, st and st.baseMaxH)
    end
    -- Forever marker: SetMinMaxValues(0, UnitHealthMax(...)) even when secret.
    local scaleMax = rawMax
    if scaleMax == nil or (isSafeNum(scaleMax) and scaleMax <= 0) then
        scaleMax = estMax
    end
    -- Last resort: still paint with a plain 1 so SetValue can show something; C++
    -- compare with secret max is preferred whenever rawMax exists.
    if scaleMax == nil then
        scaleMax = 1
    elseif isSafeNum(scaleMax) and scaleMax <= 0 then
        return nil
    end
    if not isSafeNum(estMax) or estMax <= 0 then
        estMax = isSafeNum(scaleMax) and scaleMax or 1
    end
    local scaleCur = rawCur
    if scaleCur == nil then
        scaleCur = exactCur
    end
    return dotDmg, dotCount, estMax, pct, exactCur, scaleMax, scaleCur
end

function Engine.ResetUnit(unit, bumpSeq)
    local st = Engine.state[unit]
    if not st then
        return
    end
    if bumpSeq then
        st.targetSeq = (st.targetSeq or 0) + 1
    end
    clearWindow(st)
    clearProtected(st)
    st.valid = false
    st.mode = "none"
    st.alert = false
    st.isBoss = false
    st.classification = nil
    st.cur = nil
    st.maxH = nil
    st.pct = nil
    st.hasActivePlayerDoT = false
    st.isItsDead = false
    st.dotDamage = 0
    st.dotCount = 0
    st.dotFatal = false
    st.guid = nil
    st.lastSampleTime = 0
    st.seq = st.seq + 1
end

local function pruneWindow(st, now)
    local cap = Engine.RING_SIZE
    local cutoff = now - (Engine.WINDOW_SECONDS or 12.0)
    while st.count > 0 and st.times[st.head] < cutoff do
        st.head = (st.head % cap) + 1
        st.count = st.count - 1
    end
end

local function pushSample(st, now, cur, maxH, pct)
    local cap = Engine.RING_SIZE

    -- Heal / full reset: any upward HP jump replaces the window with this sample.
    if st.lastHP ~= nil and cur > st.lastHP then
        clearWindow(st)
        st.ttk = nil
        st.dps = 0
    elseif pct >= 1 then
        clearWindow(st)
        st.ttk = nil
        st.dps = 0
    end

    if st.startHP == nil then
        st.startHP = cur
        st.startTime = now
    end
    if st.minHP == nil or cur < st.minHP then
        st.minHP = cur
    end
    if st.minPct == nil or pct < st.minPct then
        st.minPct = pct
    end
    if st.lastHP ~= nil and cur < st.lastHP then
        st.lastDamageTime = now
    end
    st.lastHP = cur

    if st.count > 0 then
        local newestIdx = ((st.head - 1 + st.count - 1) % cap) + 1
        if (now - st.times[newestIdx]) < 0.05 then
            st.times[newestIdx] = now
            st.values[newestIdx] = cur
            pruneWindow(st, now)
            return
        end
    end

    if st.count < cap then
        local idx = ((st.head - 1 + st.count) % cap) + 1
        st.times[idx] = now
        st.values[idx] = cur
        st.count = st.count + 1
    else
        st.times[st.head] = now
        st.values[st.head] = cur
        st.head = (st.head % cap) + 1
    end

    pruneWindow(st, now)
end

-- IT'S DEAD! triggers strictly when active player DoTs will kill the target (no melee/direct-damage false alarms).
local function computeIsItsDead(hasActivePlayerDoT, dotDmg, estCurrentHP)
    if not hasActivePlayerDoT then
        return false
    end
    if not isSafeNum(dotDmg) or dotDmg <= 0 or not isSafeNum(estCurrentHP) or estCurrentHP <= 0 then
        return false
    end
    return dotDmg >= estCurrentHP
end

function Engine.SampleUnit(unit, now)
    local st = Engine.state[unit]
    if not st then
        return false
    end
    if not unitTracked(unit) or not Engine.IsAliveAttackable(unit) then
        if st.valid or st.mode ~= "none" or st.count > 0 or st.alert or st.isItsDead then
            Engine.ResetUnit(unit, false)
        end
        return false
    end

    local guid = readSafeGUID(unit)
    if guid ~= nil and st.guid ~= nil and guid ~= st.guid then
        st.targetSeq = (st.targetSeq or 0) + 1
        clearWindow(st)
        clearProtected(st)
        st.alert = false
        st.isItsDead = false
    end
    if guid ~= nil then
        st.guid = guid
    end

    local cls, isBoss = readClassification(unit)
    st.valid = true
    st.classification = cls
    st.isBoss = isBoss
    st.lastSampleTime = now

    local dotDmg, dotCount = Engine.ComputeRemainingDoTDamage(unit, now)
    local hasActivePlayerDoT = (dotCount > 0 and dotDmg > 0)
    st.dotDamage = dotDmg
    st.dotCount = dotCount
    st.hasActivePlayerDoT = hasActivePlayerDoT

    local cur, maxH, pct, protected = Engine.ReadUnitHealth(unit)

    -- Protected-health branch (combat/instance secret health)
    if cur == nil or maxH == nil or maxH <= 0 then
        clearWindow(st)
        st.cur = nil
        st.maxH = nil
        st.pct = nil
        st.dotFatal = false
        st.isItsDead = false
        st.alert = false
        if protected then
            st.mode = "protected"
            evaluateProtectedUnit(unit, st, now, dotDmg, dotCount)
        else
            st.mode = "none"
            st.secretTTKText = nil
            st.secretAlertText = nil
            st.secretAlertAlpha = nil
        end
        st.seq = st.seq + 1
        return true
    end

    if cur <= 0 then
        Engine.ResetUnit(unit, false)
        return false
    end

    -- Accessible-health branch: capture exact baseline & maxHP for any upcoming protected transition too.
    st.mode = "accessible"
    st.secretTTKText = nil
    st.secretAlertText = nil
    st.secretAlertAlpha = nil

    if st.maxH ~= nil and st.maxH > 0 and maxH ~= st.maxH then
        clearWindow(st)
    end

    st.cur = cur
    st.maxH = maxH
    st.pct = pct
    if pct > 0 and pct <= 1 then
        st.baseFrac = pct
        if maxH ~= 100 then
            st.baseMaxH = maxH
        end
        st.baseTime = now
        st.baseSeq = st.targetSeq
        st.baseGUID = st.guid
        st.baseFallback = false
    end

    if pct >= 1 then
        clearWindow(st)
        st.dps = 0
        st.ttk = nil
    else
        if isSafeNum(st.lastHP) and cur < st.lastHP then
            Engine.LearnTickFromHealthDrop(unit, st.lastHP, cur, now)
        end
        pushSample(st, now, cur, maxH, pct)
    end

    -- Accessible TTK: OLS over the 12s HP window. TTK = currentHP / -slope.
    -- DoT ticks are already inside the HP samples, so they are not added again.
    local dps, ttk = Engine.CalculateAccessibleTTD(st, cur)

    local estCur = (maxH ~= 100) and cur or (estimateUnitMaxHP(unit, st.baseMaxH) * pct)
    local isItsDead = computeIsItsDead(hasActivePlayerDoT, dotDmg, estCur)

    st.dps = dps or 0
    st.ttk = ttk
    st.dotFatal = isItsDead
    st.isItsDead = isItsDead
    st.alert = isItsDead
    st.seq = st.seq + 1
    return true
end

-- Linear-regression TTD from the ring buffer (Forever-safe accessible path).
-- Returns dps, ttkSeconds (or 0, nil when not enough evidence).
function Engine.CalculateAccessibleTTD(st, curHP)
    if not st or st.count < 2 then
        return 0, nil
    end
    local cap = Engine.RING_SIZE
    local n = st.count
    local firstIdx = st.head
    local lastIdx = ((st.head - 1 + n - 1) % cap) + 1
    local t0 = st.times[firstIdx]
    local span = st.times[lastIdx] - t0
    local loss = st.values[firstIdx] - st.values[lastIdx]
    if span < (Engine.MIN_SAMPLE_SPAN or 1.5) or loss < (Engine.MIN_HEALTH_LOSS or 1) then
        return 0, nil
    end

    local sumT, sumH, sumTT, sumTH = 0, 0, 0, 0
    for i = 0, n - 1 do
        local idx = ((st.head - 1 + i) % cap) + 1
        local t = st.times[idx] - t0
        local h = st.values[idx]
        sumT = sumT + t
        sumH = sumH + h
        sumTT = sumTT + (t * t)
        sumTH = sumTH + (t * h)
    end
    local denom = (n * sumTT) - (sumT * sumT)
    if denom == 0 then
        return 0, nil
    end
    local slope = ((n * sumTH) - (sumT * sumH)) / denom
    if not isSafeNum(slope) or slope >= 0 then
        return 0, nil
    end
    local dps = -slope
    local hp = isSafeNum(curHP) and curHP or st.values[lastIdx]
    local seconds = hp / dps
    if not isSafeNum(seconds) or seconds <= 0 or seconds > Engine.MAX_TTK then
        return dps, nil
    end
    return dps, seconds
end

local function stopTicker()
    if Engine.ticking then
        Engine.ticking = false
        driver:SetScript("OnUpdate", nil)
        driver:Hide()
    end
end

local function hasAnyActivePlate()
    if not platesEnabled() then
        return false
    end
    for unitID in pairs(Engine.plates) do
        if Engine.IsAliveAttackable(unitID) then
            return true
        end
    end
    return false
end

-- "Health Bar / Nameplate DoT Overlay" toggle (db.NameplateDotBar) drives both
-- the unit-frame health bars (target/focus) and the enemy nameplates.
local function barsEnabled()
    return platesEnabled() and true or false
end

local function hasActiveTrackableUnit()
    for i = 1, #Engine.UNITS do
        local u = Engine.UNITS[i]
        if unitTracked(u) and Engine.IsAliveAttackable(u) then
            return true
        end
    end
    -- Keep the 0.1s overlay driver alive while a living target can take DoT paint,
    -- even when UnitCanAttack is secret in combat.
    if barsEnabled() and Engine.CanPaintUnit("target") then
        return true
    end
    return hasAnyActivePlate()
end

-- Paints the DoT damage overlays on the target/focus health bars and every enemy nameplate.
-- Returns true when at least one overlay is visible.
local function paintOverlays(now)
    local UI = ns.UI
    if not UI then
        return false
    end
    if not barsEnabled() then
        if UI.HideAllBars then
            UI.HideAllBars()
        end
        return false
    end
    local any = false
    if UI.PaintUnitBars and UI.PaintUnitBars(now) then
        any = true
    end
    if UI.PaintNameplates and UI.PaintNameplates(now) then
        any = true
    end
    return any
end

local function onUpdate(self, elapsed)
    if type(elapsed) ~= "number" or isSecretVal(elapsed) or elapsed <= 0 then
        return
    end
    if ns.UI and ns.UI.simActive then
        return
    end

    local sampleInterval = Engine.SAMPLE_INTERVAL or 0.25
    local overlayInterval = Engine.OVERLAY_INTERVAL or 0.1
    self.accum = (self.accum or 0) + elapsed
    self.overlayAccum = (self.overlayAccum or 0) + elapsed

    local now = GetTime()
    local anyActive = false
    local ranWork = false

    -- DoT overlays + housekeep at 10 Hz so Forever / custom plates cannot bury the marker.
    if self.overlayAccum >= overlayInterval then
        self.overlayAccum = 0
        ranWork = true
        Engine.PruneDotState(now)
        if Engine._auraDirty then
            Engine._auraDirty = nil
            if Engine.SampleUnit("target", now) then
                anyActive = true
            end
            if Engine.SampleUnit("focus", now) then
                anyActive = true
            end
            if ns.UI and ns.UI.Paint then
                ns.UI.Paint()
            end
        end
        if paintOverlays(now) then
            anyActive = true
        end
    end

    -- TTK sampler stays on the 0.25s cadence.
    if self.accum >= sampleInterval then
        self.accum = 0
        ranWork = true
        for i = 1, #Engine.UNITS do
            if Engine.SampleUnit(Engine.UNITS[i], now) then
                anyActive = true
            end
        end
        if ns.UI and ns.UI.Paint then
            ns.UI.Paint()
        end
    end

    if ranWork and not anyActive and not hasActiveTrackableUnit() then
        stopTicker()
    end
end

local function syncTicker()
    if hasActiveTrackableUnit() then
        if not Engine.ticking then
            Engine.ticking = true
            driver.accum = 0
            driver.overlayAccum = 0
            driver:Show()
            driver:SetScript("OnUpdate", onUpdate)
        end
    else
        stopTicker()
    end
end

function Engine.GetUnitState(unit)
    return Engine.state[unit or "target"]
end

function Engine.GetTTK(unit)
    local st = Engine.state[unit or "target"]
    if not st or not st.valid then
        return nil, 0, nil, nil, 0, nil, false, false
    end
    if st.mode == "protected" then
        return nil, 0, nil, nil, st.seq, nil, true, false
    end
    return st.ttk, st.dps, st.cur, st.maxH, st.seq, st.pct, true, st.alert
end

function Engine.Kick()
    local now = GetTime()
    local anyActive = false
    for i = 1, #Engine.UNITS do
        if Engine.SampleUnit(Engine.UNITS[i], now) then
            anyActive = true
        end
    end
    if ns.UI and ns.UI.Paint then
        ns.UI.Paint()
    end
    if paintOverlays(now) then
        anyActive = true
    end
    if anyActive or hasActiveTrackableUnit() then
        syncTicker()
    else
        stopTicker()
    end
end

function Engine.SetEnabled(enabled)
    if not enabled then
        stopTicker()
        for i = 1, #Engine.UNITS do
            Engine.ResetUnit(Engine.UNITS[i], true)
        end
        if ns.UI and ns.UI.HideAll then
            ns.UI.HideAll()
        elseif ns.UI and ns.UI.Paint then
            ns.UI.Paint()
        end
        if Engine.UnbindRuntimeEvents then
            Engine.UnbindRuntimeEvents()
        end
        return
    end
    if Engine.BindRuntimeEvents then
        Engine.BindRuntimeEvents()
    end
    Engine.Kick()
end

local function onEvent(_, event, arg1, arg2, arg3, arg4)
    if event == "UNIT_SPELLCAST_SENT" or event == "UNIT_POWER_UPDATE" then
        if arg1 == "player" then
            local cp = readComboPoints()
            if cp > 0 then
                Engine.lastComboPoints = cp
            end
        end
        return
    end

    if event == "UNIT_SPELLCAST_SUCCEEDED" then
        -- Payload: unit, castGUID, spellID (RegisterUnitEvent / RegisterEvent).
        -- Modern/Forever clients may secrete spellID; OnPlayerCast still resolves the name via C APIs.
        if arg1 == "player" and not (ns.UI and ns.UI.simActive) then
            local spellID = arg3
            -- Fallback if an older client orders args as (unit, spellID, ...)
            if spellID == nil and (isSafeNum(arg2) or isSecretVal(arg2)) then
                spellID = arg2
            end
            Engine.OnPlayerCast(spellID)
        end
        return
    end

    if event == "UNIT_COMBAT" then
        if not (ns.UI and ns.UI.simActive) then
            -- arg1=unit, arg2=action, arg3=descriptor, arg4=amount
            Engine.OnUnitCombat(arg1, arg2, arg3, arg4)
        end
        return
    end

    if event == "UNIT_HEALTH" or event == "UNIT_MAXHEALTH" then
        if arg1 ~= "target" and arg1 ~= "focus" then
            return
        end
        if ns.UI and ns.UI.simActive then
            return
        end
        local now = GetTime()
        if barsEnabled() and ns.UI and ns.UI.PaintUnitBar then
            if ns.UI.PaintUnitBar(arg1, now) then
                syncTicker()
            end
        end
        if not unitTracked(arg1) then
            return
        end
        -- Decoupled from the 0.25s OLS TTK sampler to prevent burst-hit TTK flicker:
        -- handle target death and tick-damage learning immediately, then repaint cached TTK.
        if not Engine.IsAliveAttackable(arg1) then
            Engine.ResetUnit(arg1, false)
            if ns.UI and ns.UI.Paint then
                ns.UI.Paint()
            end
            if not hasActiveTrackableUnit() then
                stopTicker()
            end
            return
        end
        local st = Engine.state[arg1]
        if st then
            local cur, maxH = Engine.ReadUnitHealth(arg1)
            if cur ~= nil and maxH ~= nil and maxH > 0 then
                if isSafeNum(st.lastHP) and cur < st.lastHP then
                    Engine.LearnTickFromHealthDrop(arg1, st.lastHP, cur, now)
                end
            end
        end
        if ns.UI and ns.UI.Paint then
            ns.UI.Paint()
        end
        syncTicker()
        return
    end

    if event == "UNIT_AURA" then
        if not isSafeStr(arg1) or (ns.UI and ns.UI.simActive) then
            return
        end
        local tracked = (arg1 == "target" or arg1 == "focus") or (platesEnabled() and Engine.plates[arg1])
        if not tracked then
            return
        end
        -- Coalesce aura storms onto the existing 0.1s overlay tick.
        Engine._auraDirty = true
        syncTicker()
        if not Engine.ticking and ns.UI then
            local now = GetTime()
            if arg1 == "target" or arg1 == "focus" then
                Engine.SampleUnit(arg1, now)
                if ns.UI.Paint then
                    ns.UI.Paint()
                end
                if barsEnabled() and ns.UI.PaintUnitBar then
                    ns.UI.PaintUnitBar(arg1, now)
                end
            elseif ns.UI.PaintNameplate then
                ns.UI.PaintNameplate(arg1, now)
            end
            Engine._auraDirty = nil
        end
        return
    end

    if event == "NAME_PLATE_UNIT_ADDED" then
        if isSafeStr(arg1) then
            Engine.plates[arg1] = true
            -- Force health-bar rediscovery (custom plates often build frames a tick late).
            if ns.UI and ns.UI.plateHosts then
                ns.UI.plateHosts[arg1] = nil
            end
            -- Seed plate DoTs from the current target when this plate is the target.
            if type(UnitIsUnit) == "function" then
                local ok, same = pcall(UnitIsUnit, arg1, "target")
                if ok and not isSecretVal(same) and same == true then
                    local src = Engine.targetDoTs
                    if type(src) == "table" and #src > 0 then
                        local now = GetTime()
                        for i = 1, #src do
                            local e = src[i]
                            if e and isSafeStr(e.name) and isSafeNum(e.expires) and e.expires > now then
                                local seeded = Engine.ApplyUnitDot(arg1, e.name, e.spellID, e.applied or now,
                                    e.duration, e.source or "cast")
                                if seeded then
                                    seeded.expires = e.expires
                                    seeded.stacks = e.stacks or 1
                                    seeded.tick = e.tick
                                    seeded.interval = e.interval
                                    seeded.tickSum = e.tickSum
                                    seeded.tickCount = e.tickCount
                                    seeded.lastTick = e.lastTick
                                end
                            end
                        end
                    end
                end
            end
            if platesEnabled() and ns.UI and ns.UI.PaintNameplate then
                ns.UI.PaintNameplate(arg1, GetTime())
                syncTicker()
            end
        end
        return
    end

    if event == "NAME_PLATE_UNIT_REMOVED" then
        if isSafeStr(arg1) then
            Engine.plates[arg1] = nil
            Engine.plateDoTs[arg1] = nil
            if ns.UI and ns.UI.ReleaseNameplate then
                ns.UI.ReleaseNameplate(arg1)
            end
        end
        return
    end

    if event == "PLAYER_TARGET_CHANGED" then
        if State.auraCache and State.auraCache.Refresh then
            pcall(State.auraCache.Refresh, State.auraCache, "target")
        end
        -- Keep cast-seeded DoTs when the non-secret GUID is unchanged (retarget same mob).
        -- Clear when the unit is gone or the readable GUID differs. Never key tables on secret GUIDs.
        local newGuid = readSafeGUID("target")
        local exists = safeTruth(UnitExists, "target")
        if exists == false then
            Engine.ClearUnitDots("target")
            Engine.targetDotGuid = nil
        elseif newGuid and Engine.targetDotGuid and newGuid ~= Engine.targetDotGuid then
            Engine.ClearUnitDots("target")
            Engine.targetDotGuid = newGuid
        elseif newGuid then
            Engine.targetDotGuid = newGuid
        elseif not newGuid and not Engine.targetDotGuid then
            -- Both secret/unknown across a target swap: clear to avoid painting the wrong mob.
            Engine.ClearUnitDots("target")
        end
        Engine.ResetUnit("target", true)
        Engine.Kick()
    elseif event == "PLAYER_FOCUS_CHANGED" then
        local newGuid = readSafeGUID("focus")
        local exists = safeTruth(UnitExists, "focus")
        if exists == false then
            Engine.ClearUnitDots("focus")
            Engine.focusDotGuid = nil
        elseif newGuid and Engine.focusDotGuid and newGuid ~= Engine.focusDotGuid then
            Engine.ClearUnitDots("focus")
            Engine.focusDotGuid = newGuid
        elseif newGuid then
            Engine.focusDotGuid = newGuid
        elseif not newGuid and not Engine.focusDotGuid then
            Engine.ClearUnitDots("focus")
        end
        Engine.ResetUnit("focus", true)
        Engine.Kick()
    elseif event == "PLAYER_REGEN_DISABLED" then
        Engine.OnCombatEnter()
    elseif event == "PLAYER_REGEN_ENABLED" then
        Engine.OnCombatLeave()
    elseif event == "ENCOUNTER_START" or event == "ENCOUNTER_END" then
        for i = 1, #Engine.UNITS do
            Engine.ResetUnit(Engine.UNITS[i], true)
        end
        Engine.Kick()
    elseif event == "PLAYER_ENTERING_WORLD" then
        Engine.inCombat = (InCombatLockdown and InCombatLockdown()) and true or false
        Engine.playerGUID = readSafeGUID("player")
        for u in pairs(Engine.plates) do
            Engine.plates[u] = nil
        end
        for u in pairs(Engine.plateDoTs) do
            Engine.plateDoTs[u] = nil
        end
        if ns.UI and ns.UI.HideAllBars then
            ns.UI.HideAllBars()
        end
        if type(UnitExists) == "function" then
            for i = 1, 40 do
                local np = "nameplate" .. i
                if safeTruth(UnitExists, np) == true then
                    Engine.plates[np] = true
                end
            end
        end
        Engine.SeedDotTicks()
        Engine.ClearUnitDots("target")
        Engine.ClearUnitDots("focus")
        for i = 1, #Engine.UNITS do
            Engine.ResetUnit(Engine.UNITS[i], true)
        end
        Engine.Kick()
    elseif event == "PLAYER_LEVEL_UP" then
        Engine.SeedDotTicks()
    end
end

local function safeRegisterUnitEvent(frame, eventName)
    if not frame.RegisterUnitEvent then
        return
    end
    local ok = pcall(frame.RegisterUnitEvent, frame, eventName, "target", "focus")
    if ok then
        return
    end
    pcall(frame.RegisterUnitEvent, frame, eventName, "target")
    pcall(frame.RegisterUnitEvent, frame, eventName, "focus")
end

local function BindAuraFallback()
    local auraUnits = Engine._auraUnits
    if not auraUnits then
        auraUnits = { "target", "focus" }
        for i = 1, 40 do
            auraUnits[#auraUnits + 1] = "nameplate" .. i
        end
        Engine._auraUnits = auraUnits
    end
    if not events.RegisterUnitEvent then
        return
    end
    local batch = 8
    local index = 1
    while index <= #auraUnits do
        local chunk = {}
        for n = index, math.min(index + batch - 1, #auraUnits) do
            chunk[#chunk + 1] = auraUnits[n]
        end
        local ok = pcall(events.RegisterUnitEvent, events, "UNIT_AURA", unpack(chunk))
        if not ok then
            for n = 1, #chunk do
                pcall(events.RegisterUnitEvent, events, "UNIT_AURA", chunk[n])
            end
        end
        index = index + batch
    end
end

function Engine.BindRuntimeEvents()
    if Engine._runtimeBound then
        return
    end
    Engine._runtimeBound = true
    events:RegisterEvent("NAME_PLATE_UNIT_ADDED")
    events:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
    events:RegisterEvent("PLAYER_LEVEL_UP")
    events:RegisterEvent("PLAYER_TARGET_CHANGED")
    events:RegisterEvent("PLAYER_FOCUS_CHANGED")
    events:RegisterEvent("ENCOUNTER_START")
    events:RegisterEvent("ENCOUNTER_END")
    events:RegisterEvent("PLAYER_ENTERING_WORLD")
    local core = _G.XiusCore
    local coreAuraBound = false
    if type(core) == "table" and type(core.UseService) == "function" then
        local ac = core:UseService("AuraCache")
        if ac and ac.EnableNameplateAuras then
            pcall(ac.EnableNameplateAuras, ac)
            coreAuraBound = true
        end
    end
    if not coreAuraBound then
        BindAuraFallback()
    end
    safeRegisterUnitEvent(events, "UNIT_HEALTH")
    safeRegisterUnitEvent(events, "UNIT_MAXHEALTH")
    pcall(events.RegisterEvent, events, "UNIT_COMBAT")
    local okCast = events.RegisterUnitEvent
        and pcall(events.RegisterUnitEvent, events, "UNIT_SPELLCAST_SUCCEEDED", "player")
    if not okCast then
        pcall(events.RegisterEvent, events, "UNIT_SPELLCAST_SUCCEEDED")
    end
    if events.RegisterUnitEvent then
        pcall(events.RegisterUnitEvent, events, "UNIT_SPELLCAST_SENT", "player")
        pcall(events.RegisterUnitEvent, events, "UNIT_POWER_UPDATE", "player")
    else
        pcall(events.RegisterEvent, events, "UNIT_SPELLCAST_SENT")
        pcall(events.RegisterEvent, events, "UNIT_POWER_UPDATE")
    end
    if type(core) == "table" and type(core.RegisterCallback) == "function" then
        core:RegisterCallback("XIUS_COMBAT_ENTER", Engine, Engine.OnCombatEnter)
        core:RegisterCallback("XIUS_COMBAT_LEAVE", Engine, Engine.OnCombatLeave)
        if not Engine._auraCallback then
            Engine._auraCallback = function(_, unit)
                if not isSafeStr(unit) or (ns.UI and ns.UI.simActive) then
                    return
                end
                if unit == "target" or unit == "focus" then
                    if Engine.SampleUnit(unit, GetTime()) then
                        syncTicker()
                    end
                    if ns.UI and ns.UI.Paint then
                        ns.UI.Paint()
                    end
                    if barsEnabled() and ns.UI and ns.UI.PaintUnitBar then
                        ns.UI.PaintUnitBar(unit, GetTime())
                        syncTicker()
                    end
                end
                if platesEnabled() and Engine.plates[unit] and ns.UI and ns.UI.PaintNameplate then
                    ns.UI.PaintNameplate(unit, GetTime())
                    syncTicker()
                end
            end
        end
        if not Engine._targetCallback then
            Engine._targetCallback = function()
                if Engine.SampleUnit("target", GetTime()) then
                    syncTicker()
                end
            end
        end
        core:RegisterCallback("XIUS_UNIT_AURA_UPDATED", Engine, Engine._auraCallback)
        core:RegisterCallback("XIUS_TARGET_CHANGED", Engine, Engine._targetCallback)
    else
        events:RegisterEvent("PLAYER_REGEN_DISABLED")
        events:RegisterEvent("PLAYER_REGEN_ENABLED")
    end
end

function Engine.UnbindRuntimeEvents()
    if not Engine._runtimeBound then
        return
    end
    Engine._runtimeBound = false
    pcall(events.UnregisterEvent, events, "NAME_PLATE_UNIT_ADDED")
    pcall(events.UnregisterEvent, events, "NAME_PLATE_UNIT_REMOVED")
    pcall(events.UnregisterEvent, events, "PLAYER_LEVEL_UP")
    pcall(events.UnregisterEvent, events, "PLAYER_TARGET_CHANGED")
    pcall(events.UnregisterEvent, events, "PLAYER_FOCUS_CHANGED")
    pcall(events.UnregisterEvent, events, "ENCOUNTER_START")
    pcall(events.UnregisterEvent, events, "ENCOUNTER_END")
    pcall(events.UnregisterEvent, events, "PLAYER_ENTERING_WORLD")
    pcall(events.UnregisterEvent, events, "PLAYER_REGEN_DISABLED")
    pcall(events.UnregisterEvent, events, "PLAYER_REGEN_ENABLED")
    pcall(events.UnregisterEvent, events, "UNIT_AURA")
    pcall(events.UnregisterEvent, events, "UNIT_HEALTH")
    pcall(events.UnregisterEvent, events, "UNIT_MAXHEALTH")
    pcall(events.UnregisterEvent, events, "UNIT_COMBAT")
    pcall(events.UnregisterEvent, events, "UNIT_SPELLCAST_SUCCEEDED")
    pcall(events.UnregisterEvent, events, "UNIT_SPELLCAST_SENT")
    pcall(events.UnregisterEvent, events, "UNIT_POWER_UPDATE")
    local core = _G.XiusCore
    if type(core) == "table" and type(core.UseService) == "function" then
        local ac = core:UseService("AuraCache")
        if ac and ac.DisableNameplateAuras then
            pcall(ac.DisableNameplateAuras, ac)
        end
    end
    if type(core) == "table" and type(core.UnregisterCallback) == "function" then
        core:UnregisterCallback("XIUS_COMBAT_ENTER", Engine)
        core:UnregisterCallback("XIUS_COMBAT_LEAVE", Engine)
        core:UnregisterCallback("XIUS_UNIT_AURA_UPDATED", Engine)
        core:UnregisterCallback("XIUS_TARGET_CHANGED", Engine)
    end
end

function Engine.OnCombatEnter()
    Engine.inCombat = true
    if ns.UI and ns.UI.StopSimulation then
        ns.UI.StopSimulation(true)
    end
    -- Anchor combat start timestamp for any existing pre-combat baseline.
    local now = GetTime()
    for i = 1, #Engine.UNITS do
        local st = Engine.state[Engine.UNITS[i]]
        if st and st.baseFrac ~= nil and st.baseSeq == st.targetSeq then
            st.baseTime = now
        end
    end
    Engine.Kick()
end

function Engine.OnCombatLeave()
    Engine.inCombat = false
    for u in pairs(Engine.plateDoTs) do
        Engine.plateDoTs[u] = nil
    end
    Engine.ClearUnitDots("target")
    Engine.ClearUnitDots("focus")
    for i = 1, #Engine.UNITS do
        Engine.ResetUnit(Engine.UNITS[i], true)
    end
    Engine.Kick()
end

function Engine.OnLoaded()
end

function Engine.OnLogin()
    Engine.inCombat = (InCombatLockdown and InCombatLockdown()) and true or false
    Engine.playerGUID = readSafeGUID("player")
    Engine.SeedDotTicks()
    events:SetScript("OnEvent", onEvent)
    if not State.db or State.db.enabled ~= false then
        Engine.BindRuntimeEvents()
        if type(UnitExists) == "function" then
            for i = 1, 40 do
                local np = "nameplate" .. i
                if safeTruth(UnitExists, np) == true then
                    Engine.plates[np] = true
                end
            end
        end
        Engine.Kick()
    end
end

local function formatRawUnitVal(fn, unit)
    local ok, v = pcall(fn, unit)
    if not ok then
        return "err"
    end
    if isSafeNum(v) then
        return tostring(floor(v + 0.5))
    end
    if isSecretVal(v) then
        return "secret"
    end
    return tostring(v)
end

function Engine.DebugTarget()
    if not Fn.Print then
        return
    end
    if safeTruth(UnitExists, "target") ~= true then
        Fn.Print("Debug: no target selected.")
        return
    end
    local rawH = formatRawUnitVal(UnitHealth, "target")
    local rawM = formatRawUnitVal(UnitHealthMax, "target")
    local st = Engine.state.target
    local hasCurve = (C_CurveUtil and type(C_CurveUtil.CreateCurve) == "function"
        and type(UnitHealthPercent) == "function"
        and C_StringUtil and type(C_StringUtil.RoundToNearestString) == "function")
    local dpsStr = (st and isSafeNum(st.dps)) and format("%.1f", st.dps) or "0.0"
    local ttkStr = (st and st.mode == "protected" and st.secretTTKText ~= nil) and "curve-ok"
        or ((st and isSafeNum(st.ttk)) and format("%.1fs", st.ttk) or "nil")
    local now = GetTime()
    Engine.debugList = {}
    local liveDmg, liveCount, liveMax, livePct, liveCur = Engine.GetDoTInfo("target", now)
    local dotLines = Engine.debugList
    Engine.debugList = nil

    local hpPct, pctSrc = livePct, "UnitHealth"
    if not isSafeNum(hpPct) and ns.UI and ns.UI.ResolveUnitPct then
        hpPct, pctSrc = ns.UI.ResolveUnitPct("target", liveMax)
    end
    if not isSafeNum(hpPct) then
        hpPct, pctSrc = 1.0, "assumed-full"
    end
    local estCur = liveCur
    if not isSafeNum(estCur) and isSafeNum(liveMax) and isSafeNum(hpPct) then
        estCur = liveMax * hpPct
    end

    local shown, width, oMode = false, nil, "none"
    if ns.UI and ns.UI.GetOverlayDebug then
        shown, width, oMode = ns.UI.GetOverlayDebug("target")
    end

    Fn.Print(format("mode=%s | UnitHealth=%s/%s | dps=%s | ttk=%s | isItsDead=%s",
        tostring(st and st.mode or "none"),
        rawH, rawM,
        dpsStr, ttkStr,
        (st and st.mode == "protected" and st.secretAlertAlpha ~= nil) and "curve-dot" or tostring(st and st.isItsDead == true)))
    Fn.Print(format("activeDoTs=%d [%s]",
        liveCount or 0,
        (#dotLines > 0) and table.concat(dotLines, "; ") or "none"))
    Fn.Print(format("remainingDoTDamage=%d | estCurrentHP=%s | estMaxHP=%s | hpPct=%s (%s)",
        floor((liveDmg or 0) + 0.5),
        isSafeNum(estCur) and tostring(floor(estCur + 0.5)) or "n/a",
        isSafeNum(liveMax) and tostring(floor(liveMax + 0.5)) or "n/a",
        isSafeNum(hpPct) and format("%.1f%%", hpPct * 100) or "secret",
        tostring(pctSrc or "n/a")))
    Fn.Print(format("overlay:IsShown()=%s | overlay:GetWidth()=%s | paint=%s | enabled=%s | curveApi=%s",
        tostring(shown == true),
        isSafeNum(width) and format("%.1f", width) or "secret/n-a",
        tostring(oMode),
        tostring(barsEnabled()),
        tostring(hasCurve and true or false)))
    Fn.Print((ns.UI and ns.UI.DescribeBar) and ns.UI.DescribeBar("target") or "UI not ready")
end
