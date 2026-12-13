--[[
    Xius It's Dead — Overlays (Forever 16001)
    - Standalone UIParent TTK & "IT'S DEAD!" alert frame (with XiusCore Frame Mover).
    - Secret-safe rendering: supports both accessible numeric TTK and 16001 protected-health
      curve strings (passed directly to FontString:SetText) + curve-driven alert layer alpha
      (passed directly to Frame:SetAlpha) with zero secret comparisons or Lua errors.
    - Taint-free UIParent-owned DoT damage overlay painted on the Target/Focus health bars AND
      enemy nameplates (Blizzard + custom layouts), anchored leftward from the true health-fill tip,
      amber while ticking, pulsing crimson when fatal (strict IsForbidden guards).
    - Self-contained 10-second Simulate dry run (aborts automatically on PLAYER_REGEN_DISABLED).
]]

local _, ns = ...

local type = type
local pairs = pairs
local pcall = pcall
local floor = math.floor
local max = math.max
local min = math.min
local format = string.format
local tostring = tostring
local tremove = table.remove
local GetTime = GetTime
local CreateFrame = CreateFrame
local UIParent = UIParent
local PlaySound = PlaySound
local UnitGUID = UnitGUID
local UnitExists = UnitExists
local InCombatLockdown = InCombatLockdown

local State = ns.State
local Const = ns.Const
local Fn = ns.Fn
local Engine = ns.Engine

ns.UI = ns.UI or {}
local UI = ns.UI

local WHITE = (Const and Const.WHITE) or "Interface\\Buttons\\WHITE8X8"
local STRIPES = (Const and Const.STRIPES) or WHITE
local STATUS_TEX = "Interface\\TargetingFrame\\UI-StatusBar"

UI.badges = UI.badges or {}
UI.plateBars = UI.plateBars or {}
UI.platePool = UI.platePool or {}
UI.moverUnlocked = false
UI.moverRegistered = false
UI.simActive = false
UI.simStart = 0
UI.simDuration = 10.0
UI.simDotDuration = 12.0

local simDriver = CreateFrame("Frame")
simDriver:Hide()

local function isSecretVal(v)
    if v == nil then
        return false
    end
    if type(issecretvalue) == "function" then
        local ok, sec = pcall(issecretvalue, v)
        if not ok or sec == true then
            return true
        end
    end
    if type(canaccessvalue) == "function" then
        local ok, can = pcall(canaccessvalue, v)
        if not ok or can ~= true then
            return true
        end
    end
    return false
end

local function isSecretTable(t)
    if type(t) ~= "table" then
        return false
    end
    if type(issecrettable) == "function" then
        local ok, sec = pcall(issecrettable, t)
        if not ok or sec == true then
            return true
        end
    end
    return false
end

-- Safe method/field probes: indexing Blizzard nameplate tables while tainted throws
-- "attempted to index a table that cannot be accessed while tainted".
local function hasMethod(frame, name)
    if type(frame) ~= "table" then
        return false
    end
    local ok, fn = pcall(function()
        return frame[name]
    end)
    return ok and type(fn) == "function"
end

local function safeField(frame, key)
    if type(frame) ~= "table" or type(key) ~= "string" then
        return nil
    end
    local ok, value = pcall(function()
        return frame[key]
    end)
    if not ok then
        return nil
    end
    return value
end

local function isSafeNum(v)
    if isSecretVal(v) or type(v) ~= "number" then
        return false
    end
    if v ~= v or v > 1e300 or v < -1e300 then
        return false
    end
    return true
end

local function isForbidden(frame)
    if type(frame) ~= "table" or isSecretVal(frame) or isSecretTable(frame) then
        return true
    end
    -- Entire frame.IsForbidden read must be inside pcall: tainted execution cannot
    -- index some Blizzard nameplate tables at all (Forever 16001).
    local ok, forbidden = pcall(function()
        local fn = frame.IsForbidden
        if type(fn) ~= "function" then
            return false
        end
        return fn(frame) and true or false
    end)
    return (not ok) or forbidden == true
end

local function isSafeShown(frame)
    if isForbidden(frame) then
        return false
    end
    if not hasMethod(frame, "IsShown") then
        return true
    end
    local okV, shown = pcall(frame.IsShown, frame)
    if not okV then
        return false
    end
    -- Secret IsShown: treat as visible (16001 combat); only reject plain false.
    if not isSecretVal(shown) and shown ~= true then
        return false
    end
    return true
end

function UI.FormatTTK(seconds, showTenths)
    if not isSafeNum(seconds) or seconds < 0 then
        return "--"
    end
    if seconds >= 3600 then
        return format("%dh %02dm", floor(seconds / 3600), floor((seconds % 3600) / 60))
    end
    if showTenths and seconds < 60 then
        return format("%.1fs", seconds)
    end
    local s = floor(seconds + 0.5)
    if s < 60 then
        return tostring(s) .. "s"
    end
    return format("%d:%02d", floor(s / 60), s % 60)
end

-- Texture fill + 4 edge lines on UIParent-owned frames with constant SetSize.
local function paintSolidChrome(frame, br, bg, bb, ba, fr, fg, fb, fa)
    if not frame._xidFill then
        local fill = frame:CreateTexture(nil, "BACKGROUND")
        fill:SetAllPoints()
        fill:SetTexture(WHITE)
        frame._xidFill = fill
        local function edge(pointA, pointB, isHoriz)
            local line = frame:CreateTexture(nil, "BORDER")
            line:SetTexture(WHITE)
            line:SetPoint(pointA, frame, pointA, 0, 0)
            line:SetPoint(pointB, frame, pointB, 0, 0)
            if isHoriz then
                line:SetHeight(1)
            else
                line:SetWidth(1)
            end
            return line
        end
        frame._xidEdges = {
            top = edge("TOPLEFT", "TOPRIGHT", true),
            bottom = edge("BOTTOMLEFT", "BOTTOMRIGHT", true),
            left = edge("TOPLEFT", "BOTTOMLEFT", false),
            right = edge("TOPRIGHT", "BOTTOMRIGHT", false),
        }
    end
    frame._xidFill:SetVertexColor(fr or 0.06, fg or 0.06, fb or 0.08, fa or 0.82)
    local er, eg, eb, ea = br or 0.86, bg or 0.72, bb or 0.34, ba or 0.95
    local edges = frame._xidEdges
    edges.top:SetVertexColor(er, eg, eb, ea)
    edges.bottom:SetVertexColor(er, eg, eb, ea)
    edges.left:SetVertexColor(er, eg, eb, ea)
    edges.right:SetVertexColor(er, eg, eb, ea)
end

-- Standalone TTK badge: plain Frame + texture chrome on UIParent, with constant SetSize
-- and a single-point health-bar anchor (never opposing anchors / SetAllPoints to Blizzard).
function UI.CreateBadge(name)
    local badge = CreateFrame("Frame", name, UIParent)
    badge:SetSize(76, 22)
    badge:SetFrameStrata("HIGH")
    badge:SetFrameLevel(30)
    badge:SetClampedToScreen(true)
    badge:EnableMouse(false)
    if badge.SetDontSavePosition then
        pcall(badge.SetDontSavePosition, badge, true)
    end
    if badge.SetUserPlaced then
        pcall(badge.SetUserPlaced, badge, false)
    end

    paintSolidChrome(badge, 0.86, 0.72, 0.34, 0.95, 0.06, 0.06, 0.08, 0.82)

    local text = badge:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    local fontPath = text:GetFont()
    if fontPath then
        text:SetFont(fontPath, 11, "")
    end
    text:SetShadowColor(0, 0, 0, 1)
    text:SetShadowOffset(1, -1)
    text:SetPoint("CENTER", badge, "CENTER", 0, 0)
    text:SetJustifyH("CENTER")
    text:SetTextColor(1.0, 0.82, 0.0, 1.0)
    text:SetText("TTK --")

    -- Alert layer: plain frame + textures only (explicit SetSize, single-point anchor).
    local alertLayer = CreateFrame("Frame", nil, badge)
    alertLayer:SetSize(118, 24)
    alertLayer:SetPoint("RIGHT", badge, "RIGHT", 0, 0)
    alertLayer:SetFrameLevel(badge:GetFrameLevel() + 2)
    alertLayer:EnableMouse(false)
    paintSolidChrome(alertLayer, 1.0, 0.25, 0.25, 1.0, 0.20, 0.03, 0.05, 0.94)

    local glow = alertLayer:CreateTexture(nil, "ARTWORK")
    glow:SetTexture(WHITE)
    glow:SetBlendMode("ADD")
    glow:SetPoint("TOPLEFT", alertLayer, "TOPLEFT", 3, -3)
    glow:SetPoint("BOTTOMRIGHT", alertLayer, "BOTTOMRIGHT", -3, 3)
    glow:SetVertexColor(0.95, 0.14, 0.16, 0.38)
    glow:Hide()

    local pulse
    if glow.CreateAnimationGroup then
        pulse = glow:CreateAnimationGroup()
        pulse:SetLooping("REPEAT")
        local p1 = pulse:CreateAnimation("Alpha")
        p1:SetFromAlpha(0.10)
        p1:SetToAlpha(0.46)
        p1:SetDuration(0.38)
        p1:SetOrder(1)
        local p2 = pulse:CreateAnimation("Alpha")
        p2:SetFromAlpha(0.46)
        p2:SetToAlpha(0.10)
        p2:SetDuration(0.38)
        p2:SetOrder(2)
    end

    local alertText = alertLayer:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    if fontPath then
        alertText:SetFont(fontPath, 11, "")
    end
    alertText:SetShadowColor(0, 0, 0, 1)
    alertText:SetShadowOffset(1, -1)
    alertText:SetPoint("CENTER", alertLayer, "CENTER", 0, 0)
    alertText:SetJustifyH("CENTER")
    alertText:SetTextColor(1.0, 0.98, 0.92, 1.0)
    alertText:SetText("IT'S DEAD!")
    alertLayer:Hide()

    local e = badge._xidEdges
    badge.bg = badge._xidFill
    badge.edges = e and { e.top, e.bottom, e.left, e.right } or {}
    badge.text = text
    badge.alertLayer = alertLayer
    badge.alertText = alertText
    badge.glow = glow
    badge.pulse = pulse
    badge.lastLabel = nil
    badge.lastAlertLabel = nil
    badge.lastPulseOn = nil
    badge.execSoundKey = nil
    badge.anchorMode = nil
    badge:Hide()
    return badge
end

local function ensureBadge(unit)
    local badge = UI.badges[unit]
    if not badge then
        local fname = (unit == "target" and "XiusItsDeadFrame")
            or (unit == "focus" and "XiusItsDeadTTKFocus")
            or nil
        badge = UI.CreateBadge(fname)
        UI.badges[unit] = badge
    end
    return badge
end

local function getSavedPos(unit)
    local db = State.db
    if not db then
        return nil
    end
    local raw = (unit == "focus") and db.focusPos or db.pos
    if Fn and Fn.ValidatePos then
        return Fn.ValidatePos(raw)
    end
    return nil
end

local function measureWidth(hb)
    if isForbidden(hb) then
        return nil
    end
    local ok, w = pcall(hb.GetWidth, hb)
    if ok and isSafeNum(w) and w > 4 then
        return w
    end
    local okL, l = pcall(hb.GetLeft, hb)
    local okR, r = pcall(hb.GetRight, hb)
    if okL and okR and isSafeNum(l) and isSafeNum(r) and (r - l) > 4 then
        return r - l
    end
    return nil
end

local function measureHeight(hb)
    if isForbidden(hb) then
        return nil
    end
    local ok, h = pcall(hb.GetHeight, hb)
    if ok and isSafeNum(h) and h > 2 then
        return h
    end
    local okT, t = pcall(hb.GetTop, hb)
    local okB, b = pcall(hb.GetBottom, hb)
    if okT and okB and isSafeNum(t) and isSafeNum(b) and (t - b) > 2 then
        return t - b
    end
    return nil
end

local function isStatusBar(f)
    if type(f) ~= "table" or isForbidden(f) or not hasMethod(f, "GetObjectType") then
        return false
    end
    local ok, kind = pcall(f.GetObjectType, f)
    return ok and kind == "StatusBar"
end

-- Prefer a filling health StatusBar: width > 20, height >= 4 when measurable.
-- Secret sizes still accept a shown StatusBar (16001 combat).
local function barShown(bar)
    if not isSafeShown(bar) then
        return false
    end
    if hasMethod(bar, "GetEffectiveAlpha") then
        local okA, a = pcall(bar.GetEffectiveAlpha, bar)
        if okA and isSafeNum(a) and a <= 0 then
            return false
        end
    end
    return true
end

-- Absorb, heal-prediction, and temp-max bars sit beside the real health bar and
-- are often invisible. Painting on one of them looks like the overlay never shows.
local function isOverlayBar(bar)
    if type(bar) ~= "table" or isForbidden(bar) then
        return false
    end
    local function bad(s)
        if type(s) ~= "string" or isSecretVal(s) then
            return false
        end
        s = s:lower()
        return s:find("absorb", 1, true) or s:find("prediction", 1, true)
            or s:find("tempmax", 1, true) or s:find("heal", 1, true)
    end
    if hasMethod(bar, "GetName") then
        local ok, n = pcall(bar.GetName, bar)
        if ok and bad(n) then
            return true
        end
    end
    if hasMethod(bar, "GetParentKey") then
        local ok, k = pcall(bar.GetParentKey, bar)
        if ok and bad(k) then
            return true
        end
    end
    return false
end

local function isLikelyHealthBar(bar)
    if type(bar) ~= "table" or isForbidden(bar) or not isStatusBar(bar)
        or isOverlayBar(bar) or not barShown(bar) then
        return false
    end
    local w = measureWidth(bar)
    local h = measureHeight(bar)
    if isSafeNum(w) and w <= 20 then
        return false
    end
    if isSafeNum(h) and h < 4 then
        return false
    end
    -- Exclude tall thin power/cast lookalikes when both dims are readable.
    if isSafeNum(w) and isSafeNum(h) and h > (w * 0.55) then
        return false
    end
    if hasMethod(bar, "GetName") then
        local okN, n = pcall(bar.GetName, bar)
        if okN and type(n) == "string" and not isSecretVal(n) then
            local lower = n:lower()
            if lower:find("cast", 1, true) or lower:find("power", 1, true)
                or lower:find("mana", 1, true) or lower:find("energy", 1, true)
                or lower:find("rage", 1, true) then
                return false
            end
        end
    end
    return true
end

-- Traverse children to locate the deepest visible filling health StatusBar
-- (width > 20, height >= 4, excluding castbars/powerbars).
local function firstStatusBar(frame, depth)
    if type(frame) ~= "table" or isForbidden(frame) or not hasMethod(frame, "GetChildren") then
        return nil
    end
    local okC, kids = pcall(function()
        return { frame:GetChildren() }
    end)
    if not okC or type(kids) ~= "table" then
        return nil
    end
    if depth and depth > 1 then
        for i = 1, #kids do
            local kid = kids[i]
            if not isForbidden(kid) then
                local deeper = firstStatusBar(kid, depth - 1)
                if deeper then
                    return deeper
                end
            end
        end
    end
    for i = 1, #kids do
        local kid = kids[i]
        if not isForbidden(kid) and isLikelyHealthBar(kid) then
            return kid
        end
    end
    return nil
end

-- Width/height may be secret in 16001 combat, so a shown StatusBar is enough here;
-- renderOverlay falls back to 119x12 when the bar can't be measured.
local function isUsableHealthBar(bar)
    if type(bar) ~= "table" or not barShown(bar) then
        return false
    end
    return isStatusBar(bar) or measureWidth(bar) ~= nil
end

local function resolveModernUnitHealthBar(unitFrame, legacyGlobal)
    if type(unitFrame) == "table" and not isForbidden(unitFrame) then
        local content = safeField(unitFrame, "TargetFrameContent")
        if type(content) == "table" and not isForbidden(content) then
            local main = safeField(content, "TargetFrameContentMain")
            if type(main) == "table" and not isForbidden(main) then
                local hbc = safeField(main, "HealthBarsContainer")
                local hbcBar = type(hbc) == "table" and safeField(hbc, "HealthBar") or nil
                if type(hbc) == "table" and not isForbidden(hbc) and isUsableHealthBar(hbcBar) then
                    return hbcBar
                end
                local mainBar = safeField(main, "HealthBar")
                if isUsableHealthBar(mainBar) then
                    return mainBar
                end
            end
        end
        local ufBar = safeField(unitFrame, "healthbar")
        if isUsableHealthBar(ufBar) then
            return ufBar
        end
        ufBar = safeField(unitFrame, "HealthBar")
        if isUsableHealthBar(ufBar) then
            return ufBar
        end
    end
    if isUsableHealthBar(legacyGlobal) then
        return legacyGlobal
    end
    if type(unitFrame) == "table" and not isForbidden(unitFrame) and isSafeShown(unitFrame) then
        return firstStatusBar(unitFrame, 4)
    end
    return nil
end

local function getUnitHealthBarAnchor(unit)
    if unit == "target" then
        return resolveModernUnitHealthBar(_G.TargetFrame, _G.TargetFrameHealthBar)
    elseif unit == "focus" then
        return resolveModernUnitHealthBar(_G.FocusFrame, _G.FocusFrameHealthBar)
    end
    return nil
end

local function anchorBadge(badge, unit, force)
    local saved = getSavedPos(unit)
    if saved and saved.userMoved == true then
        if force or badge.anchorMode ~= "saved" then
            badge:ClearAllPoints()
            badge:SetPoint(saved.point, UIParent, saved.relativePoint, saved.x, saved.y)
            badge.anchorMode = "saved"
        end
        return true
    end

    -- Default: flush left of TargetFrameHealthBar (RIGHT -> TargetFrameHealthBar, LEFT, -6, 0).
    local healthBar = getUnitHealthBarAnchor(unit)
    if healthBar then
        if force or badge.anchorMode ~= "healthbar" then
            badge:ClearAllPoints()
            if pcall(badge.SetPoint, badge, "RIGHT", healthBar, "LEFT", -6, 0) then
                badge.anchorMode = "healthbar"
                return true
            end
        else
            return true
        end
    end

    -- Fallback: flush left of TargetFrame / FocusFrame (RIGHT -> TargetFrame, LEFT, -4, -4).
    local unitFrame = (unit == "target") and _G.TargetFrame or (unit == "focus" and _G.FocusFrame) or nil
    if isSafeShown(unitFrame) then
        if force or badge.anchorMode ~= "unitframe" then
            badge:ClearAllPoints()
            if pcall(badge.SetPoint, badge, "RIGHT", unitFrame, "LEFT", -4, -4) then
                badge.anchorMode = "unitframe"
                return true
            end
        else
            return true
        end
    end

    if force or badge.anchorMode ~= "fallback" then
        badge:ClearAllPoints()
        if unit == "focus" then
            badge:SetPoint("CENTER", UIParent, "CENTER", -160, -172)
        else
            badge:SetPoint("CENTER", UIParent, "CENTER", -160, -140)
        end
        badge.anchorMode = "fallback"
    end
    return true
end

function UI.SavePosition(point, relativePoint, x, y)
    local db = State.db
    if not db then
        return
    end
    local valid = Fn and Fn.ValidatePos and Fn.ValidatePos({
        point = point,
        relativePoint = relativePoint,
        x = x,
        y = y,
        userMoved = true,
    })
    if valid then
        db.pos = valid
        local badge = UI.badges.target
        if badge then
            badge.anchorMode = "saved"
        end
    end
end

function UI.ResetPosition(quiet)
    local db = State.db
    if db then
        db.pos = nil
        db.focusPos = nil
    end
    local xui = _G.XiusUI or _G.XiusCore
    if xui and xui.Movers and xui.Movers.ClearSavedPosition then
        pcall(xui.Movers.ClearSavedPosition, xui.Movers, "XiusItsDead")
    end
    local badge = UI.badges.target
    if badge then
        badge.anchorMode = nil
        anchorBadge(badge, "target", true)
    end
    local focusBadge = UI.badges.focus
    if focusBadge then
        focusBadge.anchorMode = nil
        anchorBadge(focusBadge, "focus", true)
    end
    if not quiet and Fn.Print then
        Fn.Print("Frame position reset to default.")
    end
end

function UI.ApplyPositions()
    local badge = UI.badges.target
    if badge then
        badge.anchorMode = nil
        anchorBadge(badge, "target", true)
    end
    local focusBadge = UI.badges.focus
    if focusBadge then
        focusBadge.anchorMode = nil
        anchorBadge(focusBadge, "focus", true)
    end
end

function UI.OnMoverUnlock(unlocked)
    UI.moverUnlocked = unlocked and true or false
    local badge = ensureBadge("target")
    if UI.moverUnlocked then
        badge:EnableMouse(true)
        badge:SetMovable(true)
        if not getSavedPos("target") then
            anchorBadge(badge, "target", true)
        end
    else
        badge:EnableMouse(false)
    end
    UI.Paint()
end

function UI.RegisterMover()
    if UI.moverRegistered then
        return true
    end
    local xui = _G.XiusUI or _G.XiusCore
    if type(xui) ~= "table" or type(xui.RegisterMover) ~= "function" then
        return false
    end
    local badge = ensureBadge("target")
    anchorBadge(badge, "target", true)
    local ok = pcall(
        xui.RegisterMover,
        xui,
        "XiusItsDead",
        badge,
        "It's Dead (TTK)",
        function(unlocked)
            UI.OnMoverUnlock(unlocked)
        end,
        function()
            UI.ResetPosition(false)
        end,
        function(_, pt, relPt, x, y)
            UI.SavePosition(pt, relPt, x, y)
        end
    )
    if ok then
        UI.moverRegistered = true
        if xui.framesUnlocked then
            UI.OnMoverUnlock(true)
        end
    end
    return ok
end

local function setAlertPulse(badge, wantPulse)
    if wantPulse then
        badge.glow:Show()
        if badge.pulse and not badge.pulse:IsPlaying() then
            badge.pulse:Play()
        end
    else
        if badge.pulse and badge.pulse:IsPlaying() then
            badge.pulse:Stop()
        end
        badge.glow:Hide()
    end
end

local function applyAccessibleStyle(badge, secs, pct, inAlert, unit, isPreview, showTenths)
    local db = State.db
    local showTTK = (not db) or (db.ShowTTK ~= false)
    local showAlert = (not db) or (db.ShowAlert ~= false)
    local pulseOn = (not db) or (db.ExecutePulse ~= false)
    local alertActive = (inAlert == true) and showAlert

    local ttkStr = UI.FormatTTK(secs, showTenths)
    badge.bg:SetShown(showTTK)
    for i = 1, #badge.edges do
        badge.edges[i]:SetShown(showTTK)
    end
    local baseLabel = showTTK and ("TTK " .. ttkStr) or ""
    if badge.lastLabel ~= baseLabel then
        badge.lastLabel = baseLabel
        badge.text:SetText(baseLabel)
        local okW, tw = pcall(badge.text.GetStringWidth, badge.text)
        local w = (okW and isSafeNum(tw)) and max(58, floor(tw + 14)) or 70
        badge:SetSize(w, 20)
    end

    if alertActive then
        local alertLabel
        if isSafeNum(secs) then
            alertLabel = "IT'S DEAD! " .. ttkStr
        elseif isSafeNum(pct) and pct > 0 then
            alertLabel = "IT'S DEAD! " .. tostring(floor(pct * 100 + 0.5)) .. "%"
        else
            alertLabel = "IT'S DEAD!"
        end
        if badge.lastAlertLabel ~= alertLabel then
            badge.lastAlertLabel = alertLabel
            badge.alertText:SetText(alertLabel)
            local okW, tw = pcall(badge.alertText.GetStringWidth, badge.alertText)
            local aw = (okW and isSafeNum(tw)) and max(102, floor(tw + 16)) or 114
            badge.alertLayer:SetSize(aw, 22)
        end
        badge.alertLayer:SetAlpha(1)
        badge.alertLayer:Show()
        setAlertPulse(badge, pulseOn)
    else
        setAlertPulse(badge, false)
        badge.alertLayer:Hide()
    end

    if alertActive and not isPreview and db and db.ExecuteSound == true and PlaySound then
        local soundKey = unit or "target"
        if UnitGUID then
            local okG, g = pcall(UnitGUID, soundKey)
            if okG and type(g) == "string" and not isSecretVal(g) then
                soundKey = g
            end
        end
        if badge.execSoundKey ~= soundKey then
            badge.execSoundKey = soundKey
            local sid = (SOUNDKIT and SOUNDKIT.MAP_PING) or 3175
            if not pcall(PlaySound, sid, "SFX") then
                pcall(PlaySound, sid)
            end
        end
    elseif not alertActive then
        badge.execSoundKey = nil
    end
end

-- Renders 16001 protected-health secret TTK string + curve-driven alert layer alpha safely.
local function applyProtectedStyle(badge, st)
    local db = State.db
    local showTTK = (not db) or (db.ShowTTK ~= false)
    local showAlert = (not db) or (db.ShowAlert ~= false)
    local pulseOn = (not db) or (db.ExecutePulse ~= false)

    -- Never compare secret strings or do math on secret GetStringWidth().
    badge.lastLabel = nil
    badge.lastAlertLabel = nil
    badge:SetSize(78, 20)
    badge.bg:SetShown(showTTK)
    for i = 1, #badge.edges do
        badge.edges[i]:SetShown(showTTK)
    end
    if showTTK and st.secretTTKText ~= nil then
        if not pcall(badge.text.SetText, badge.text, st.secretTTKText) then
            badge.text:SetText("TTK --")
        end
    elseif showTTK then
        badge.text:SetText("TTK --")
    else
        badge.text:SetText("")
    end

    if showAlert and st.hasActivePlayerDoT and st.secretAlertAlpha ~= nil then
        badge.alertLayer:SetSize(118, 22)
        if st.secretAlertText ~= nil then
            if not pcall(badge.alertText.SetText, badge.alertText, st.secretAlertText) then
                badge.alertText:SetText("IT'S DEAD!")
            end
        else
            badge.alertText:SetText("IT'S DEAD!")
        end
        local okA = pcall(badge.alertLayer.SetAlpha, badge.alertLayer, st.secretAlertAlpha)
        if okA then
            badge.alertLayer:Show()
            setAlertPulse(badge, pulseOn)
        else
            setAlertPulse(badge, false)
            badge.alertLayer:Hide()
        end
    else
        setAlertPulse(badge, false)
        badge.alertLayer:Hide()
    end
end

local function hideBadge(unit)
    local badge = UI.badges[unit]
    if not badge then
        return
    end
    setAlertPulse(badge, false)
    badge.alertLayer:Hide()
    badge.execSoundKey = nil
    badge:Hide()
end

---------------------------------------------------------------------------
-- Taint-Free UIParent-Owned DoT Damage Overlay Bars
-- One overlay frame per painted health bar (target / focus unit frames and
-- every enemy nameplate). Anchored leftward from the current health fill tip.
---------------------------------------------------------------------------

UI.frameBars = UI.frameBars or {}
UI.plateHosts = UI.plateHosts or {}

local FALLBACK_W = 119
local FALLBACK_H = 12
local FALLBACK_PLATE_W = 110
local FALLBACK_PLATE_H = 10

local function makePulse(region)
    if not region.CreateAnimationGroup then
        return nil
    end
    local pulse = region:CreateAnimationGroup()
    pulse:SetLooping("REPEAT")
    local p1 = pulse:CreateAnimation("Alpha")
    p1:SetFromAlpha(0.45)
    p1:SetToAlpha(1.0)
    p1:SetDuration(0.35)
    p1:SetOrder(1)
    local p2 = pulse:CreateAnimation("Alpha")
    p2:SetFromAlpha(1.0)
    p2:SetToAlpha(0.45)
    p2:SetDuration(0.35)
    p2:SetOrder(2)
    return pulse
end

-- DoT remaining marker: StatusBar with SetMinMaxValues(0, UnitHealthMax) — max may be
-- secret; StatusBars compare in C++. SetValue(remainingDoTDamage) is plain.
-- Target overlays live on UIParent (SetAllPoints health bar). Nameplate overlays are
-- reparented onto the plate host so they move/scale/hide with the plate.
UI.STRATA_RANK = {
    BACKGROUND = 1, LOW = 2, MEDIUM = 3, HIGH = 4,
    DIALOG = 5, FULLSCREEN = 6, FULLSCREEN_DIALOG = 7, TOOLTIP = 8,
}
UI.FLOOR_STRATA = "MEDIUM"
UI.FLOOR_LEVEL = 1000
UI.FALLBACK_PLATE_LEVEL = 200

-- Invisible StatusBar sizes the fill span in C++ (secret max OK). Visible amber /
-- stripes / crimson are sibling textures covering that span — same pattern as the
-- Forever DoT marker so the green health fill cannot bury the paint.
local function coverSpan(texture, span)
    texture:ClearAllPoints()
    if span then
        texture:SetPoint("TOPLEFT", span, "TOPLEFT")
        texture:SetPoint("BOTTOMRIGHT", span, "BOTTOMRIGHT")
    else
        texture:SetAllPoints()
    end
end

local function createBar()
    -- Plain clip container (no BackdropTemplate) matched to the health bar rect.
    local bar = CreateFrame("Frame", nil, UIParent)
    bar:EnableMouse(false)
    if bar.SetClipsChildren then
        bar:SetClipsChildren(true)
    end

    -- Inner StatusBar anchored strictly at far-left (0) edge, growing rightward.
    local sb = CreateFrame("StatusBar", nil, bar)
    sb:EnableMouse(false)
    sb:SetMinMaxValues(0, 1)
    sb:SetValue(0)
    sb:SetStatusBarTexture(WHITE)
    sb:SetStatusBarColor(0, 0, 0, 0)
    if sb.SetReverseFill then
        sb:SetReverseFill(false)
    end

    local span = sb:GetStatusBarTexture()

    local fill = sb:CreateTexture(nil, "OVERLAY", nil, 1)
    coverSpan(fill, span)
    fill:SetTexture(WHITE)
    fill:SetVertexColor(1.0, 0.72, 0.12, 0.85)

    local stripe = sb:CreateTexture(nil, "OVERLAY", nil, 2)
    coverSpan(stripe, span)
    stripe:SetTexture(STRIPES, "REPEAT", "REPEAT")
    stripe:SetVertexColor(0.55, 0.28, 0.0, 0.35)

    local crimson = sb:CreateTexture(nil, "OVERLAY", nil, 3)
    coverSpan(crimson, span)
    crimson:SetTexture(WHITE)
    crimson:SetVertexColor(0.95, 0.15, 0.25, 0.90)
    crimson:SetAlpha(0)

    local lethal = CreateFrame("StatusBar", nil, bar)
    lethal:EnableMouse(false)
    lethal:SetAllPoints(bar)
    lethal:SetMinMaxValues(0, 1)
    lethal:SetValue(0)
    lethal:SetStatusBarTexture(WHITE)
    lethal:SetStatusBarColor(0, 0, 0, 0)
    lethal:Hide()

    bar.sb = sb
    bar.span = span
    bar.fill = fill
    bar.stripe = stripe
    bar.crimson = crimson
    bar.lethal = lethal
    bar.pulse = makePulse(crimson)
    bar.isFatal = nil
    bar.xidScale = nil
    bar.xidLevel = nil
    bar.xidStrata = nil
    bar.xidParent = UIParent
    bar.sliceW = 0
    bar.mode = "none"
    bar:Hide()
    return bar
end

local function setBarParent(bar, parent)
    parent = parent or UIParent
    if bar.xidParent == parent then
        return
    end
    pcall(bar.SetParent, bar, parent)
    bar.xidParent = parent
    bar.xidScale = nil
    bar.xidLevel = nil
    bar.xidStrata = nil
end

local function acquireBar(store, key)
    local bar = store[key]
    if not bar then
        bar = tremove(UI.platePool) or createBar()
        store[key] = bar
    end
    return bar
end

local function releaseBar(store, key)
    local bar = store[key]
    if not bar then
        return
    end
    if bar.pulse and bar.pulse:IsPlaying() then
        bar.pulse:Stop()
    end
    if bar.crimson then
        bar.crimson:SetAlpha(0)
    end
    if bar.lethal then
        bar.lethal:Hide()
    end
    bar:SetAlpha(1)
    bar:ClearAllPoints()
    bar:Hide()
    setBarParent(bar, UIParent)
    bar.isFatal = nil
    bar.sliceW = 0
    bar.mode = "none"
    store[key] = nil
    UI.platePool[#UI.platePool + 1] = bar
end

-- Highest shown strata/level under the unit frame. Blizzard re-layers the target
-- frame after addons load, so a level chosen once ends up under the health art.
local function topShownLayer(root)
    local topStrata, topLevel, visited = "BACKGROUND", 0, 0
    local function visit(frame, depth)
        if type(frame) ~= "table" then
            return
        end
        if depth > 0 then
            local okShown, shown = pcall(frame.IsShown, frame)
            if okShown and not isSecretVal(shown) and shown == false then
                return
            end
        end
        if isForbidden(frame) then
            return
        end
        visited = visited + 1
        if visited > 300 then
            return
        end
        local okS, strata = pcall(frame.GetFrameStrata, frame)
        local okL, level = pcall(frame.GetFrameLevel, frame)
        if okS and okL and type(strata) == "string" and not isSecretVal(strata) and isSafeNum(level) then
            local rank = UI.STRATA_RANK[strata] or 0
            local topRank = UI.STRATA_RANK[topStrata] or 0
            if rank > topRank or (rank == topRank and level > topLevel) then
                topStrata, topLevel = strata, level
            end
        end
        if depth < 6 and hasMethod(frame, "GetChildren") then
            local okC, kids = pcall(function()
                return { frame:GetChildren() }
            end)
            if okC and type(kids) == "table" then
                for i = 1, #kids do
                    if visited > 300 then
                        break
                    end
                    visit(kids[i], depth + 1)
                end
            end
        end
    end
    visit(root, 0)
    return topStrata, topLevel
end

UI.layerCache = UI.layerCache or { at = -1, root = nil, strata = "MEDIUM", level = 1002 }

-- Blizzard unit frames need a MEDIUM/1000 floor so the marker stays above Forever's
-- re-layered health art. The walk is throttled to once a second.
local function resolveUnitLayer(hb, hostFrame)
    local root = hostFrame or hb
    local now = GetTime()
    local cache = UI.layerCache
    if cache.root ~= root or not isSafeNum(cache.at) or (now - cache.at) >= 1 then
        local strata, level = topShownLayer(root)
        local rank = UI.STRATA_RANK[strata] or 0
        local floorRank = UI.STRATA_RANK[UI.FLOOR_STRATA] or 3
        local blizzard = (hostFrame == _G.TargetFrame or hostFrame == _G.FocusFrame)
        if blizzard and (rank < floorRank or (rank == floorRank and level < UI.FLOOR_LEVEL)) then
            strata, level = UI.FLOOR_STRATA, UI.FLOOR_LEVEL
        end
        cache.root = root
        cache.at = now
        cache.strata = strata
        cache.level = level + 2
    end
    return cache.strata, cache.level
end

local function resolvePlateLayer(hb, host, matchStrata)
    local strata = "MEDIUM"
    local level = UI.FALLBACK_PLATE_LEVEL
    local strataOf = (matchStrata and hb) or host or hb
    if type(strataOf) == "table" then
        local okS, s = pcall(strataOf.GetFrameStrata, strataOf)
        if okS and type(s) == "string" and not isSecretVal(s) then
            strata = s
        end
    end
    local okL, l = pcall(hb.GetFrameLevel, hb)
    if okL and isSafeNum(l) then
        level = l + 2
    end
    return strata, level
end

function UI.ReleaseNameplate(unit)
    releaseBar(UI.plateBars, unit)
    UI.plateHosts[unit] = nil
end

function UI.HideAllNameplates()
    for unit in pairs(UI.plateBars) do
        releaseBar(UI.plateBars, unit)
    end
    for unit in pairs(UI.plateHosts) do
        UI.plateHosts[unit] = nil
    end
end

function UI.HideAllBars()
    UI.HideAllNameplates()
    for unit in pairs(UI.frameBars) do
        releaseBar(UI.frameBars, unit)
    end
end

-- Health bar discovery for nameplates (Blizzard + custom StatusBar layouts).
-- Structural only: unitFrame.healthBar / UnitFrame.healthBar / recursive StatusBar.
local function barFromFrame(f)
    if type(f) ~= "table" or isForbidden(f) then
        return nil
    end
    local c = safeField(f, "healthBar") or safeField(f, "HealthBar") or safeField(f, "health")
    if isLikelyHealthBar(c) then
        return c
    end
    local hbc = safeField(f, "HealthBarsContainer")
    if type(hbc) == "table" and not isForbidden(hbc) then
        c = safeField(hbc, "healthBar") or safeField(hbc, "HealthBar")
        if isLikelyHealthBar(c) then
            return c
        end
    end
    local visual = safeField(f, "visual")
    if type(visual) == "table" and not isForbidden(visual) then
        c = safeField(visual, "Healthbar") or safeField(visual, "healthbar") or safeField(visual, "HealthBar")
        if isLikelyHealthBar(c) then
            return c
        end
    end
    return nil
end

local function isUnderPlate(frame, plate)
    local current = frame
    for _ = 1, 12 do
        if type(current) ~= "table" or isForbidden(current) or not hasMethod(current, "GetParent") then
            return false
        end
        local ok, parent = pcall(current.GetParent, current)
        if not ok or parent == nil then
            return false
        end
        if parent == plate then
            return true
        end
        current = parent
    end
    return false
end

-- Breadth-first search for a shown StatusBar under a key whose name contains "health".
-- Skips forbidden frames; used when Blizzard's UnitFrame.healthBar is hidden by a plate addon.
local function searchHealthBar(root, maxDepth)
    if type(root) ~= "table" or isForbidden(root) then
        return nil
    end
    maxDepth = maxDepth or 4
    local rootUF = safeField(root, "UnitFrame")
    local blizzardBar = type(rootUF) == "table" and safeField(rootUF, "healthBar") or nil
    local queue = { root }
    local depth = { [root] = 0 }
    local seen = { [root] = true }
    local head = 1
    while queue[head] do
        local node = queue[head]
        head = head + 1
        if not isForbidden(node) then
            local d = depth[node] or 0
            local ok, iter = pcall(function()
                local list = {}
                local count = 0
                for k, v in pairs(node) do
                    count = count + 1
                    if count > 200 then
                        return list
                    end
                    if type(k) == "string" and type(v) == "table" then
                        list[#list + 1] = { k, v }
                    end
                end
                return list
            end)
            if ok and type(iter) == "table" then
                for i = 1, #iter do
                    local key, value = iter[i][1], iter[i][2]
                    local keyLower = key:lower()
                    if keyLower:find("health", 1, true) and value ~= blizzardBar
                        and not isForbidden(value) and isLikelyHealthBar(value)
                        and isUnderPlate(value, root) then
                        return value
                    end
                    if d < maxDepth and not seen[value] and value ~= rootUF
                        and not isForbidden(value) and not isStatusBar(value) then
                        seen[value] = true
                        depth[value] = d + 1
                        queue[#queue + 1] = value
                    end
                end
            end
        end
    end
    return nil
end

-- Returns healthBar, hostFrame (widgets parent), matchStrata.
-- matchStrata=true for custom/auto bars that may sit in their own frame strata.
local function lookupPlateBar(plate)
    if type(plate) ~= "table" or isForbidden(plate) then
        return nil, nil, false
    end
    local host = plate
    local uf = safeField(plate, "unitFrame") or safeField(plate, "UnitFrame")
    local hb = barFromFrame(uf)
    if hb then
        return hb, host, false
    end
    hb = barFromFrame(plate)
    if hb then
        return hb, host, false
    end
    -- Side-attached custom plate visual hanging off the Blizzard plate.
    local tp = safeField(plate, "TPFrame")
    if type(tp) == "table" then
        hb = barFromFrame(tp)
        if hb then
            return hb, host, true
        end
    end
    local found = searchHealthBar(plate, 4)
    if found then
        return found, host, true
    end
    if type(uf) == "table" then
        hb = firstStatusBar(uf, 2)
        if hb then
            return hb, host, false
        end
    end
    hb = firstStatusBar(plate, 2)
    if hb then
        return hb, host, true
    end
    return nil, nil, false
end

UI.PLATE_RESCAN = 1.0

-- Returns hb, host, matchStrata. Re-scans periodically for delayed custom plate construction.
local function resolvePlateHealthBar(unit)
    if not C_NamePlate or not C_NamePlate.GetNamePlateForUnit then
        return nil, nil, false
    end
    local okP, plate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
    if not okP or type(plate) ~= "table" or isForbidden(plate) then
        UI.plateHosts[unit] = nil
        return nil, nil, false
    end
    local now = GetTime()
    local entry = UI.plateHosts[unit]
    local cacheOk = entry and entry.plate == plate and type(entry.hb) == "table"
        and barShown(entry.hb) and isUnderPlate(entry.hb, plate)
    local age = entry and isSafeNum(entry.at) and (now - entry.at) or 999
    if cacheOk and age < UI.PLATE_RESCAN then
        return entry.hb, entry.host or plate, entry.matchStrata and true or false
    end
    -- Soft re-scan: keep cache if still valid but older than interval (delayed custom bars).
    local hb, host, matchStrata = lookupPlateBar(plate)
    if not hb and cacheOk then
        return entry.hb, entry.host or plate, entry.matchStrata and true or false
    end
    if hb then
        if not entry then
            entry = {}
            UI.plateHosts[unit] = entry
        end
        entry.plate = plate
        entry.hb = hb
        entry.host = host or plate
        entry.matchStrata = matchStrata and true or false
        entry.at = now
        return entry.hb, entry.host, entry.matchStrata
    end
    UI.plateHosts[unit] = nil
    return nil, nil, false
end

local function readActualUnitPct(unit)
    if not UnitHealth or not UnitHealthMax then
        return 1
    end
    local okC, cur = pcall(UnitHealth, unit)
    local okM, maxH = pcall(UnitHealthMax, unit)
    if okC and okM and isSafeNum(cur) and isSafeNum(maxH) and maxH > 0 then
        return min(1, max(0, cur / maxH))
    end
    return 1
end

-- "35%", "7,036 / 20,100", "7,036", "12.3K / 15K" -> 0..1 (nil when unreadable or secret).
-- Absolute HP like "7,036" is converted with estMaxHP when provided.
local function parseHealthText(s, estMaxHP)
    if type(s) ~= "string" or isSecretVal(s) or s == "" then
        return nil
    end
    local clean = s:gsub(",", "")
    local p = tonumber(clean:match("(%d+%.?%d*)%%") or "")
    if p and p >= 0 and p <= 100 then
        return p / 100
    end
    local mul = UI.HEALTH_TEXT_MUL
    local a, ua, b, ub = clean:match("([%d%.]+)%s*([kKmM]?)%s*/%s*([%d%.]+)%s*([kKmM]?)")
    a, b = tonumber(a or ""), tonumber(b or "")
    if a and b and b > 0 then
        a = a * (mul[ua] or 1)
        b = b * (mul[ub] or 1)
        if a <= b then
            return a / b
        end
    end
    if isSafeNum(estMaxHP) and estMaxHP > 0 then
        local only, ou = clean:match("^%s*([%d%.]+)%s*([kKmM]?)%s*$")
        only = tonumber(only or "")
        if only and only > 0 then
            only = only * (mul[ou] or 1)
            if only <= estMaxHP * 1.05 then
                return min(1, max(0, only / estMaxHP))
            end
        end
    end
    return nil
end

local function textPctFrom(holder, estMaxHP)
    if type(holder) ~= "table" or isForbidden(holder) then
        return nil
    end
    local keys = UI.HEALTH_TEXT_KEYS
    for i = 1, #keys do
        local fs = safeField(holder, keys[i])
        if type(fs) == "table" and not isForbidden(fs) and hasMethod(fs, "GetText") then
            local ok, txt = pcall(fs.GetText, fs)
            if ok then
                local p = parseHealthText(txt, estMaxHP)
                if p then
                    return p
                end
            end
        end
    end
    return nil
end
UI.HEALTH_TEXT_KEYS = { "TextString", "HealthBarText", "RightText", "LeftText", "text" }
UI.HEALTH_TEXT_MUL = { k = 1e3, K = 1e3, m = 1e6, M = 1e6 }

-- Strict non-secret hpPct chain for a health bar (no secret arithmetic):
--   1. GetValue / GetMinMaxValues when readable
--   2. TextString parse ("35%", "7,036 / max", or "7,036" vs estMaxHP)
-- Never touches StatusBarTexture or returns a value derived from secret inputs.
function UI.ReadBarPct(hb, estMaxHP)
    if type(hb) ~= "table" or isForbidden(hb) then
        return nil, nil
    end
    if hasMethod(hb, "GetValue") and hasMethod(hb, "GetMinMaxValues") then
        local okV, v = pcall(hb.GetValue, hb)
        local okM, lo, hi = pcall(hb.GetMinMaxValues, hb)
        if okV and okM and isSafeNum(v) and isSafeNum(lo) and isSafeNum(hi) and hi > lo then
            return min(1, max(0, (v - lo) / (hi - lo))), "bar-value"
        end
    end
    local p = textPctFrom(hb, estMaxHP)
    if not p and hasMethod(hb, "GetParent") then
        local okP, parent = pcall(hb.GetParent, hb)
        if okP then
            p = textPctFrom(parent, estMaxHP)
        end
    end
    if p then
        return p, "bar-text"
    end
    return nil, nil
end

-- UIParent-parented overlays must match the health bar's effective scale.
-- Plate-hosted overlays inherit the plate scale and stay at 1.
local function matchScale(bar, hb, parent)
    if parent and parent ~= UIParent then
        if bar.xidScale ~= 1 then
            bar:SetScale(1)
            bar.xidScale = 1
        end
        return
    end
    local okE, hbScale = pcall(hb.GetEffectiveScale, hb)
    local okP, parentScale = pcall(UIParent.GetEffectiveScale, UIParent)
    if okE and okP and isSafeNum(hbScale) and isSafeNum(parentScale) and hbScale > 0 and parentScale > 0 then
        local want = hbScale / parentScale
        if bar.xidScale ~= want then
            bar:SetScale(want)
            bar.xidScale = want
        end
    end
end

-- Amber while ticking; pulsing crimson when remaining DoT damage >= current HP.
--   fatal == true/false : known result
--   fatal == nil        : secretAlpha (C++ curve) drives crimson alpha
local function applyBarStyle(bar, fatal, secretAlpha)
    local crimson = bar.crimson
    if fatal == nil and secretAlpha ~= nil then
        if pcall(crimson.SetAlpha, crimson, secretAlpha) then
            bar.isFatal = "curve"
            if bar.pulse and not bar.pulse:IsPlaying() then
                bar.pulse:Play()
            end
            return
        end
    end
    fatal = (fatal == true)
    if bar.isFatal == fatal then
        return
    end
    bar.isFatal = fatal
    crimson:SetAlpha(fatal and 1 or 0)
    if fatal then
        if bar.pulse and not bar.pulse:IsPlaying() then
            bar.pulse:Play()
        end
    elseif bar.pulse and bar.pulse:IsPlaying() then
        bar.pulse:Stop()
    end
end

-- Paints remaining DoT damage via a StatusBar scaled to the unit's max HP.
--   scaleMax : UnitHealthMax (may be secret) or a plain estimated max — NEVER arithmeticked in Lua
--   dotDmg   : plain remaining DoT damage
--   curHP    : UnitHealth (may be secret) for the lethal probe, or plain when known
--   opts.parent / opts.matchStrata / opts.isPlate — nameplate host parenting + strata match
-- StatusBars do the damage/maxHP and damage>=curHP compares in C++.
-- Layering is re-asserted every paint so unit-frame / plate redraws cannot bury the marker.
local function renderOverlay(store, key, hb, hostFrame, dotDmg, scaleMax, curHP, fatal, secretAlpha, opts)
    if type(hb) ~= "table" or isForbidden(hb) or not isSafeNum(dotDmg) or dotDmg <= 0 then
        releaseBar(store, key)
        return false
    end
    if scaleMax == nil then
        releaseBar(store, key)
        return false
    end
    -- Plain scale must be > 0; secret scale is passed through untouched.
    if isSafeNum(scaleMax) and scaleMax <= 0 then
        releaseBar(store, key)
        return false
    end

    opts = opts or {}
    local parent = opts.parent or UIParent
    if type(parent) ~= "table" or isForbidden(parent) then
        parent = UIParent
    end

    local bar = acquireBar(store, key)
    setBarParent(bar, parent)

    local strata, level
    if opts.isPlate then
        strata, level = resolvePlateLayer(hb, parent, opts.matchStrata)
    else
        strata, level = resolveUnitLayer(hb, hostFrame)
    end
    -- Always re-apply: plate addons and Forever re-layer health art every frame.
    pcall(bar.SetFrameStrata, bar, strata)
    pcall(bar.SetFrameLevel, bar, level)
    pcall(bar.SetAlpha, bar, 1)
    bar.xidStrata = strata
    bar.xidLevel = level

    matchScale(bar, hb, parent)

    -- Cover the whole health bar. The status bar scales the fill in C++ from
    -- max health (secret-safe) and remaining DoT damage. Never SetWidth: combat
    -- bar width is often secret, and a fallback width paints off the real bar.
    local sb = bar.sb or bar
    pcall(sb.SetFrameStrata, sb, strata)
    pcall(sb.SetFrameLevel, sb, level)
    pcall(sb.SetAlpha, sb, 1)
    if sb.SetReverseFill then
        pcall(sb.SetReverseFill, sb, false)
    end

    bar:ClearAllPoints()
    if not pcall(bar.SetAllPoints, bar, hb) then
        releaseBar(store, key)
        return false
    end
    sb:ClearAllPoints()
    if sb ~= bar and not pcall(sb.SetAllPoints, sb, bar) then
        releaseBar(store, key)
        return false
    end

    local okVal = pcall(sb.SetMinMaxValues, sb, 0, scaleMax) and pcall(sb.SetValue, sb, dotDmg)
    if not okVal then
        releaseBar(store, key)
        return false
    end
    if fatal == nil and isSafeNum(curHP) then
        fatal = dotDmg >= curHP
    end

    -- Lethal probe: max = current HP (secret OK), value = DoT damage (plain).
    local lethal = bar.lethal
    if lethal and curHP ~= nil then
        pcall(lethal.SetAllPoints, lethal, bar)
        pcall(lethal.SetFrameLevel, lethal, level + 1)
        pcall(lethal.SetMinMaxValues, lethal, 0, curHP)
        pcall(lethal.SetValue, lethal, dotDmg)
        lethal:Show()
        if fatal == nil and isSafeNum(curHP) then
            fatal = dotDmg >= curHP
        end
    elseif lethal then
        lethal:Hide()
    end

    local mode = isSafeNum(scaleMax) and "plain-scale" or "secret-scale"
    bar.sliceW = 0
    if bar.span and type(bar.span.GetWidth) == "function" then
        local okS, sw = pcall(bar.span.GetWidth, bar.span)
        if okS and isSafeNum(sw) then
            bar.sliceW = sw
        end
    end
    bar.mode = mode
    applyBarStyle(bar, fatal, secretAlpha)
    sb:Show()
    bar:Show()
    return true
end

local function overlaysAllowed()
    local db = State.db
    return db ~= nil and db.enabled ~= false and db.NameplateDotBar ~= false
end

function UI.PaintNameplate(unit, now)
    if UI.simActive then
        return false
    end
    if not overlaysAllowed() or not Engine or not Engine.GetDoTInfo then
        UI.ReleaseNameplate(unit)
        return false
    end
    local dotDmg, _, _, _, exactCur, scaleMax, scaleCur = Engine.GetDoTInfo(unit, now)
    if not dotDmg then
        releaseBar(UI.plateBars, unit)
        return false
    end
    local hb, host, matchStrata = resolvePlateHealthBar(unit)
    if not hb then
        releaseBar(UI.plateBars, unit)
        return false
    end
    local fatal = nil
    if exactCur ~= nil then
        fatal = dotDmg >= exactCur
    end
    return renderOverlay(UI.plateBars, unit, hb, host, dotDmg, scaleMax, scaleCur, fatal, nil, {
        parent = host,
        matchStrata = matchStrata,
        isPlate = true,
    })
end

function UI.PaintNameplates(now)
    if UI.simActive then
        return false
    end
    if not overlaysAllowed() or not Engine or not Engine.plates then
        UI.HideAllNameplates()
        return false
    end
    local any = false
    for unit in pairs(Engine.plates) do
        if UI.PaintNameplate(unit, now) then
            any = true
        end
    end
    for unit in pairs(UI.plateBars) do
        if not Engine.plates[unit] then
            UI.ReleaseNameplate(unit)
        end
    end
    return any
end

-- Target / Focus unit-frame health bar overlay (always works, even with nameplates off).
function UI.PaintUnitBar(unit, now)
    if UI.simActive then
        return false
    end
    local db = State.db
    if not overlaysAllowed() or not Engine or not Engine.GetDoTInfo or (unit == "focus" and db.trackFocus ~= true) then
        releaseBar(UI.frameBars, unit)
        return false
    end
    local dotDmg, _, _, _, exactCur, scaleMax, scaleCur = Engine.GetDoTInfo(unit, now)
    if not dotDmg then
        releaseBar(UI.frameBars, unit)
        return false
    end
    local hb = getUnitHealthBarAnchor(unit)
    if not hb then
        releaseBar(UI.frameBars, unit)
        return false
    end
    local fatal = nil
    if exactCur ~= nil then
        fatal = dotDmg >= exactCur
    end
    local secretAlpha = nil
    local st = Engine.GetUnitState and Engine.GetUnitState(unit)
    if st and st.mode == "protected" then
        secretAlpha = st.secretAlertAlpha
    end
    local hostFrame = (unit == "focus") and _G.FocusFrame or _G.TargetFrame
    return renderOverlay(UI.frameBars, unit, hb, hostFrame, dotDmg, scaleMax, scaleCur, fatal, secretAlpha, {
        parent = UIParent,
        isPlate = false,
    })
end

function UI.PaintUnitBars(now)
    local any = false
    if UI.PaintUnitBar("target", now) then
        any = true
    end
    if UI.PaintUnitBar("focus", now) then
        any = true
    end
    return any
end

-- /xdead debug helper: describes the health bar we paint on for `unit`.
function UI.DescribeBar(unit)
    local hb = getUnitHealthBarAnchor(unit)
    if not hb then
        return "bar=not found"
    end
    local okN, name = pcall(hb.GetName, hb)
    local w = measureWidth(hb)
    local h = measureHeight(hb)
    local p, src = UI.ReadBarPct(hb)
    return format("bar=%s | w=%s h=%s | barPct=%s (%s)",
        (okN and type(name) == "string" and not isSecretVal(name)) and name or "unnamed",
        w and format("%.0f", w) or ("secret->" .. FALLBACK_W),
        h and format("%.0f", h) or ("secret->" .. FALLBACK_H),
        p and format("%.1f%%", p * 100) or "secret",
        tostring(src or "n/a"))
end

-- /xdead debug: shown state, painted width and placement mode of the unit-frame overlay.
function UI.GetOverlayDebug(unit)
    local bar = UI.frameBars[unit]
    if not bar then
        return false, 0, "none"
    end
    local okS, shown = pcall(bar.IsShown, bar)
    local width = bar.sliceW
    local okW, w = pcall(bar.GetWidth, bar)
    if okW and isSafeNum(w) then
        width = w
    end
    return (okS and shown == true), width, bar.mode or "none"
end

-- Health fraction for `unit`:
--   1. non-secret UnitHealth / UnitHealthMax
--   2. health-bar GetValue / TextString
--   3. nil ("secret") — callers may fall back to 1.0
function UI.ResolveUnitPct(unit, estMaxHP)
    if Engine and Engine.ReadUnitHealth then
        local _, _, pct = Engine.ReadUnitHealth(unit)
        if isSafeNum(pct) then
            return pct, "UnitHealth"
        end
    end
    local hb = getUnitHealthBarAnchor(unit)
    if hb then
        local p, src = UI.ReadBarPct(hb, estMaxHP)
        if p then
            return p, src
        end
    end
    return nil, "secret"
end

---------------------------------------------------------------------------
-- Self-Contained 10-Second Simulation Dry Run (Aborts on Combat)
---------------------------------------------------------------------------

local function simOnUpdate()
    if not UI.simActive then
        simDriver:SetScript("OnUpdate", nil)
        simDriver:Hide()
        return
    end
    if InCombatLockdown and InCombatLockdown() then
        UI.StopSimulation(true)
        return
    end
    local elapsed = GetTime() - (UI.simStart or 0)
    if elapsed >= UI.simDuration then
        UI.StopSimulation(false)
        return
    end

    local simPct = max(0, 100 - elapsed * 10)
    local simTTK = max(0, UI.simDuration - elapsed)
    -- Simulated 12s DoT ticking 6%/sec: non-lethal until t=7.0s, then lethal
    -- (30% HP <= 30% remaining DoT damage -> crimson-gold pulse + IT'S DEAD!).
    local simDotRem = max(0, (UI.simDotDuration - elapsed) * 6)
    local isItsDead = (simDotRem > 0 and simDotRem >= simPct)

    local badge = ensureBadge("target")
    anchorBadge(badge, "target", false)
    applyAccessibleStyle(badge, simTTK, simPct / 100, isItsDead, "target", true, true)
    badge:Show()

    if overlaysAllowed() and UnitExists and UnitExists("target") then
        -- Percent-scale StatusBar: max=100, value=remaining DoT % of a full bar.
        local hb = getUnitHealthBarAnchor("target")
        if hb then
            renderOverlay(UI.frameBars, "target", hb, _G.TargetFrame, simDotRem, 100, simPct, isItsDead, nil, {
                parent = UIParent,
                isPlate = false,
            })
        else
            releaseBar(UI.frameBars, "target")
        end
        local phb, phost, pMatch = resolvePlateHealthBar("target")
        if phb then
            renderOverlay(UI.plateBars, "target", phb, phost, simDotRem, 100, simPct, isItsDead, nil, {
                parent = phost,
                matchStrata = pMatch,
                isPlate = true,
            })
        else
            releaseBar(UI.plateBars, "target")
        end
    else
        releaseBar(UI.frameBars, "target")
        releaseBar(UI.plateBars, "target")
    end
end

function UI.StopSimulation(fromCombat)
    if not UI.simActive then
        return
    end
    UI.simActive = false
    simDriver:SetScript("OnUpdate", nil)
    simDriver:Hide()
    releaseBar(UI.frameBars, "target")
    releaseBar(UI.plateBars, "target")
    UI.plateHosts.target = nil
    if Fn.Print and not fromCombat then
        Fn.Print("Simulation complete.")
    end
    UI.Paint()
    if Engine and Engine.Kick then
        Engine.Kick()
    end
end

function UI.StartSimulation()
    if InCombatLockdown and InCombatLockdown() then
        if Fn.Print then
            Fn.Print("Cannot run simulation while in combat.")
        end
        return
    end
    UI.simActive = true
    UI.simStart = GetTime()
    simDriver:Show()
    simDriver:SetScript("OnUpdate", simOnUpdate)
    if Fn.Print then
        if UnitExists and UnitExists("target") then
            Fn.Print("Simulating 10.0s TTK countdown & 12s DoT bar on your target (aborts automatically on combat).")
        else
            Fn.Print("Simulating TTK badge. Target any unit first to also see the DoT bar on its health bar.")
        end
    end
    simOnUpdate()
end

function UI.RunPlacementTest()
    UI.StartSimulation()
end

function UI.HideAll()
    UI.StopSimulation(true)
    hideBadge("target")
    hideBadge("focus")
    UI.HideAllBars()
end

local function paintUnit(unit)
    local db = State.db
    if not db or db.enabled == false then
        hideBadge(unit)
        return
    end
    local showTTK = db.ShowTTK ~= false
    local showAlert = db.ShowAlert ~= false
    if not showTTK and not showAlert then
        hideBadge(unit)
        return
    end
    if unit == "target" and db.trackTarget == false then
        hideBadge(unit)
        return
    end
    if unit == "focus" and db.trackFocus ~= true then
        hideBadge(unit)
        return
    end

    local st = Engine and Engine.GetUnitState and Engine.GetUnitState(unit)
    if not st or not st.valid then
        hideBadge(unit)
        return
    end

    local badge = ensureBadge(unit)
    anchorBadge(badge, unit, false)

    if st.mode == "protected" then
        applyProtectedStyle(badge, st)
        badge:Show()
        return
    end

    if not showTTK and not st.isItsDead then
        hideBadge(unit)
        return
    end
    applyAccessibleStyle(badge, st.ttk, st.pct, st.isItsDead == true, unit, false, false)
    badge:Show()
end

function UI.Paint()
    if UI.simActive then
        return
    end
    if UI.moverUnlocked then
        local badge = ensureBadge("target")
        anchorBadge(badge, "target", false)
        applyAccessibleStyle(badge, 3, 0.14, true, "target", true, false)
        badge:Show()
        return
    end
    paintUnit("target")
    paintUnit("focus")
end

function UI.RefreshAll()
    UI.Paint()
    if not UI.simActive then
        local now = GetTime()
        UI.PaintUnitBars(now)
        UI.PaintNameplates(now)
    end
end

function UI.SetPreview(hosts, state)
    local host = hosts and hosts.previewAnchor
    if not host or not state then
        hideBadge("preview")
        return
    end
    local badge = ensureBadge("preview")
    badge:ClearAllPoints()
    badge:SetPoint("CENTER", host, "CENTER", 0, 0)
    applyAccessibleStyle(badge, state.ttk or 12, state.pct or 0.45, state.alert == true, "preview", true, false)
    badge:Show()
end

function UI.OnLoaded()
    ensureBadge("target")
    UI.RegisterMover()
end

function UI.OnLogin()
    ensureBadge("target")
    UI.RegisterMover()
    UI.Paint()
end
