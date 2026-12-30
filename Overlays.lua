--[[
    Xius It's Dead — Overlays
    - Standalone UIParent TTK & "IT'S DEAD!" alert frame (with XiusCore Frame Mover).
    - Secret-safe rendering: supports both accessible numeric TTK and protected-health
      curve strings (passed directly to FontString:SetText) + curve-driven alert layer alpha
      (passed directly to Frame:SetAlpha) with zero secret comparisons or Lua errors.
    - Taint-free UIParent-owned DoT damage overlay painted on the Target/Focus health bars AND
      enemy nameplates (Blizzard + custom layouts), anchored leftward from the true health-fill tip,
      amber while ticking, pulsing crimson when fatal (strict IsForbidden guards).
    - Self-contained 10-second Simulate dry run (aborts automatically on PLAYER_REGEN_DISABLED).
]]

local addonName, ns = ...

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

---@secret-guard v is-secret
local function isSecretVal(v)
    return Fn.IsSecret(v)
end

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

local function packChildren(ok, ...)
    if not ok then
        return nil
    end
    return { ... }
end

-- Safe method/field probes: indexing Blizzard nameplate tables while tainted throws
-- "attempted to index a table that cannot be accessed while tainted".
local function readTableField(tbl, key)
    return tbl[key]
end

local function callIsForbidden(frame)
    local fn = frame.IsForbidden
    if type(fn) ~= "function" then
        return false
    end
    return fn(frame) and true or false
end

local function hasMethod(frame, name)
    if type(frame) ~= "table" then
        return false
    end
    local ok, fn = pcall(readTableField, frame, name)
    return ok and type(fn) == "function"
end

local function safeField(frame, key)
    if type(frame) ~= "table" or type(key) ~= "string" then
        return nil
    end
    local ok, value = pcall(readTableField, frame, key)
    if not ok then
        return nil
    end
    return value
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

local function isForbidden(frame)
    if type(frame) ~= "table" or isSecretVal(frame) or isSecretTable(frame) then
        return true
    end
    -- Entire frame.IsForbidden read must be inside pcall: tainted execution cannot
    -- index some Blizzard nameplate tables at all.
    local ok, forbidden = pcall(callIsForbidden, frame)
    return (not ok) or (not isSecretVal(forbidden) and forbidden == true)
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
    -- Secret IsShown: treat as visible in combat; only reject plain false.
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

    -- Alert layer sits centered on the badge so the mover highlight matches the visual.
    local alertLayer = CreateFrame("Frame", nil, badge)
    alertLayer:SetSize(118, 24)
    alertLayer:SetPoint("CENTER", badge, "CENTER", 0, 0)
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
    badge.lastStyleMode = nil
    badge.lastPulseOn = nil
    badge.execSoundKey = nil
    badge.anchorMode = nil
    badge._xidDragging = false
    badge:Hide()

    -- Freestanding movable object: native drag when Unlock Frames is on.
    -- XiusCore skips its StartMoving wiring when onUnlockChanged is provided,
    -- so the badge owns StartMoving / StopMoving itself.
    badge:SetMovable(true)
    badge:SetScript("OnDragStart", function(self)
        if not UI.moverUnlocked then
            return
        end
        if Fn.InCombat and Fn.InCombat() then
            return
        end
        self._xidDragging = true
        if self.StartMoving then
            self:StartMoving()
        end
    end)
    badge:SetScript("OnDragStop", function(self)
        if self.StopMovingOrSizing then
            self:StopMovingOrSizing()
        end
        self._xidDragging = false
        if self == UI.badges.target then
            UI.SavePositionFromFrame(self)
        elseif self == UI.badges.focus then
            UI.SaveFocusPositionFromFrame(self)
        end
    end)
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

-- Capture badge as absolute UIParent CENTER offsets (never health-bar relative).
local function captureAbsolutePos(badge)
    if type(badge) ~= "table" or isForbidden(badge) then
        return nil
    end
    local okL, left = pcall(badge.GetLeft, badge)
    local okB, bottom = pcall(badge.GetBottom, badge)
    local okW, width = pcall(badge.GetWidth, badge)
    local okH, height = pcall(badge.GetHeight, badge)
    local okS, scale = pcall(badge.GetEffectiveScale, badge)
    if not (okL and okB and isSafeNum(left) and isSafeNum(bottom)) then
        -- Fallback: GetPoint only when already relative to UIParent.
        local okP, pt, rel, rp, x, y = pcall(badge.GetPoint, badge, 1)
        if okP and type(pt) == "string" and (rel == nil or rel == UIParent)
            and isSafeNum(x) and isSafeNum(y) then
            if Fn and Fn.ValidatePos then
                return Fn.ValidatePos({
                    point = pt,
                    relativePoint = (type(rp) == "string" and rp) or pt,
                    x = x,
                    y = y,
                    userMoved = true,
                })
            end
        end
        return nil
    end
    local s = (okS and isSafeNum(scale) and scale > 0) and scale or 1
    local uiS = 1
    if UIParent.GetEffectiveScale then
        local okU, us = pcall(UIParent.GetEffectiveScale, UIParent)
        if okU and isSafeNum(us) and us > 0 then
            uiS = us
        end
    end
    local w = (okW and isSafeNum(width)) and width or 76
    local h = (okH and isSafeNum(height)) and height or 22
    local cx = (left + w * 0.5) * s / uiS
    local cy = (bottom + h * 0.5) * s / uiS
    local ux = (UIParent.GetWidth and UIParent:GetWidth() or 0) * 0.5
    local uy = (UIParent.GetHeight and UIParent:GetHeight() or 0) * 0.5
    if Fn and Fn.ValidatePos then
        return Fn.ValidatePos({
            point = "CENTER",
            relativePoint = "CENTER",
            x = floor(cx - ux + 0.5),
            y = floor(cy - uy + 0.5),
            userMoved = true,
        })
    end
    return nil
end

local function applySavedPos(badge, saved)
    if not badge or not saved then
        return false
    end
    badge:ClearAllPoints()
    badge:SetPoint(saved.point, UIParent, saved.relativePoint, saved.x, saved.y)
    badge.anchorMode = "saved"
    badge.anchorFrame = nil
    return true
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
-- Secret sizes still accept a shown StatusBar.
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
            or s:find("tempmax", 1, true) or s:find("healprediction", 1, true)
            or s:find("myheal", 1, true) or s:find("otherheal", 1, true)
            or s:find("overheal", 1, true)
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

local function isNonHealthBarLabel(s)
    if type(s) ~= "string" or isSecretVal(s) then
        return false
    end
    local lower = s:lower()
    return lower:find("cast", 1, true) or lower:find("power", 1, true)
        or lower:find("mana", 1, true) or lower:find("energy", 1, true)
        or lower:find("rage", 1, true)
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
        if okN and isNonHealthBarLabel(n) then
            return false
        end
    end
    if hasMethod(bar, "GetParentKey") then
        local okK, k = pcall(bar.GetParentKey, bar)
        if okK and isNonHealthBarLabel(k) then
            return false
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
    local kids = packChildren(pcall(frame.GetChildren, frame))
    if type(kids) ~= "table" then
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

-- Known Blizzard / modern unit-frame bars: accept if they are a StatusBar and not
-- forbidden. Do NOT require IsShown/alpha — Forever often secretes those in combat,
-- and the reliable Forever DoT marker uses the known path without a visibility gate.
local function isKnownHealthBar(bar)
    if type(bar) ~= "table" or isForbidden(bar) or isOverlayBar(bar) then
        return false
    end
    return isStatusBar(bar)
end

-- Deep-search / auto-found bars still need a visibility check so we do not paint
-- on a hidden absorb strip.
local function isUsableHealthBar(bar)
    if not isKnownHealthBar(bar) then
        return false
    end
    return barShown(bar)
end

local function resolveModernUnitHealthBar(unitFrame, legacyGlobal)
    if type(unitFrame) == "table" and not isForbidden(unitFrame) then
        local content = safeField(unitFrame, "TargetFrameContent")
        if type(content) == "table" and not isForbidden(content) then
            local main = safeField(content, "TargetFrameContentMain")
            if type(main) == "table" and not isForbidden(main) then
                local hbc = safeField(main, "HealthBarsContainer")
                local hbcBar = type(hbc) == "table" and safeField(hbc, "HealthBar") or nil
                if isKnownHealthBar(hbcBar) then
                    return hbcBar
                end
                local mainBar = safeField(main, "HealthBar")
                if isKnownHealthBar(mainBar) then
                    return mainBar
                end
            end
        end
        local ufBar = safeField(unitFrame, "healthbar")
        if isKnownHealthBar(ufBar) then
            return ufBar
        end
        ufBar = safeField(unitFrame, "HealthBar")
        if isKnownHealthBar(ufBar) then
            return ufBar
        end
    end
    if isKnownHealthBar(legacyGlobal) then
        return legacyGlobal
    end
    if type(unitFrame) == "table" and not isForbidden(unitFrame) then
        return firstStatusBar(unitFrame, 4)
    end
    return nil
end

local function getUnitHealthBarAnchor(unit)
    if unit == "target" then
        return resolveModernUnitHealthBar(_G.TargetFrame, _G.TargetFrameHealthBar)
            or (isKnownHealthBar(_G.TargetFrameHealthBar) and _G.TargetFrameHealthBar)
            or nil
    elseif unit == "focus" then
        return resolveModernUnitHealthBar(_G.FocusFrame, _G.FocusFrameHealthBar)
            or (isKnownHealthBar(_G.FocusFrameHealthBar) and _G.FocusFrameHealthBar)
            or nil
    end
    return nil
end

local function getBadgeHealthBar(unit)
    if unit == "target" then
        if isKnownHealthBar(_G.TargetFrameHealthBar) then
            return _G.TargetFrameHealthBar
        end
        return getUnitHealthBarAnchor("target")
    elseif unit == "focus" then
        if isKnownHealthBar(_G.FocusFrameHealthBar) then
            return _G.FocusFrameHealthBar
        end
        return getUnitHealthBarAnchor("focus")
    end
    return nil
end

-- Classic TargetFrame: portrait is on the RIGHT; health/mana sit to its left.
-- Anchoring beside the portrait keeps the badge on the target chrome (not out
-- in empty space, and not down on the pet/player frame under it).
local function getBadgePortrait(unit)
    local frame, globalPortrait
    if unit == "target" then
        frame, globalPortrait = _G.TargetFrame, _G.TargetFramePortrait
    elseif unit == "focus" then
        frame, globalPortrait = _G.FocusFrame, _G.FocusFramePortrait
    else
        return nil
    end
    if type(globalPortrait) == "table" and not isForbidden(globalPortrait) then
        return globalPortrait
    end
    if type(frame) ~= "table" or isForbidden(frame) then
        return nil
    end
    local p = safeField(frame, "portrait")
    if type(p) == "table" and not isForbidden(p) then
        return p
    end
    local container = safeField(frame, "TargetFrameContainer")
    if type(container) == "table" then
        p = safeField(container, "Portrait")
        if type(p) == "table" and not isForbidden(p) then
            return p
        end
    end
    return nil
end

local function placeDefaultBesideHealth(badge, unit)
    local healthBar = getBadgeHealthBar(unit)
    if healthBar then
        badge:ClearAllPoints()
        if pcall(badge.SetPoint, badge, "RIGHT", healthBar, "LEFT", -2, 0) then
            badge.anchorMode = "healthbar"
            badge.anchorFrame = healthBar
            return true
        end
    end
    local portrait = getBadgePortrait(unit)
    if portrait then
        badge:ClearAllPoints()
        if pcall(badge.SetPoint, badge, "RIGHT", portrait, "LEFT", -4, 8) then
            badge.anchorMode = "portrait"
            badge.anchorFrame = portrait
            return true
        end
    end
    local unitFrame = (unit == "target") and _G.TargetFrame or (unit == "focus" and _G.FocusFrame) or nil
    if type(unitFrame) == "table" and not isForbidden(unitFrame) then
        badge:ClearAllPoints()
        if pcall(badge.SetPoint, badge, "RIGHT", unitFrame, "LEFT", -2, 8) then
            badge.anchorMode = "unitframe"
            badge.anchorFrame = unitFrame
            return true
        end
    end
    badge:ClearAllPoints()
    if unit == "focus" then
        badge:SetPoint("CENTER", UIParent, "CENTER", -160, -172)
    else
        badge:SetPoint("CENTER", UIParent, "CENTER", -160, -140)
    end
    badge.anchorMode = "fallback"
    badge.anchorFrame = nil
    return true
end

-- Freestanding movable badge. Once the user places it (userMoved), paint never
-- re-binds it to the health bar. Reset clears saved coords and snaps beside the bar.
local function anchorBadge(badge, unit, force)
    if not badge then
        return false
    end
    if badge._xidDragging then
        return true
    end
    if UI.moverUnlocked and not force then
        return true
    end

    local saved = getSavedPos(unit)
    if saved and saved.userMoved == true then
        if force or badge.anchorMode ~= "saved" then
            return applySavedPos(badge, saved)
        end
        return true
    end

    local hb = getBadgeHealthBar(unit)
    if force or badge.anchorMode ~= "healthbar" or badge.anchorFrame ~= hb then
        return placeDefaultBesideHealth(badge, unit)
    end
    return true
end

function UI.SavePositionFromFrame(badge)
    local db = State.db
    if not db then
        return
    end
    local valid = captureAbsolutePos(badge)
    if valid then
        db.pos = valid
        if badge then
            badge.anchorMode = "saved"
        end
        local xui = _G.XiusUI or _G.XiusCore
        if xui and xui.Movers and xui.Movers.SyncSavedPosition then
            pcall(xui.Movers.SyncSavedPosition, xui.Movers, "XiusItsDead",
                valid.point, valid.relativePoint, valid.x, valid.y)
        end
    end
end

function UI.SaveFocusPositionFromFrame(badge)
    local db = State.db
    if not db then
        return
    end
    local valid = captureAbsolutePos(badge)
    if valid then
        db.focusPos = valid
        if badge then
            badge.anchorMode = "saved"
        end
    end
end

function UI.SavePosition(point, relativePoint, x, y)
    local badge = UI.badges.target
    if badge then
        local live = captureAbsolutePos(badge)
        if live then
            local db = State.db
            if db then
                db.pos = live
                badge.anchorMode = "saved"
            end
            local xui = _G.XiusUI or _G.XiusCore
            if xui and xui.Movers and xui.Movers.SyncSavedPosition then
                pcall(xui.Movers.SyncSavedPosition, xui.Movers, "XiusItsDead",
                    live.point, live.relativePoint, live.x, live.y)
            end
            return
        end
    end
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
        badge.anchorFrame = nil
        placeDefaultBesideHealth(badge, "target")
    end
    local focusBadge = UI.badges.focus
    if focusBadge then
        focusBadge.anchorMode = nil
        focusBadge.anchorFrame = nil
        placeDefaultBesideHealth(focusBadge, "focus")
    end
    if not quiet and Fn.Print then
        Fn.Print("Frame position reset. Unlock Frames to drag it anywhere.")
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
        if badge.RegisterForDrag then
            badge:RegisterForDrag("LeftButton")
        end
        if not getSavedPos("target") then
            anchorBadge(badge, "target", true)
        end
        local focusBadge = UI.badges.focus
        if focusBadge then
            focusBadge:EnableMouse(true)
            focusBadge:SetMovable(true)
            if focusBadge.RegisterForDrag then
                focusBadge:RegisterForDrag("LeftButton")
            end
        end
    else
        badge:EnableMouse(false)
        if badge.RegisterForDrag then
            badge:RegisterForDrag()
        end
        local focusBadge = UI.badges.focus
        if focusBadge then
            focusBadge:EnableMouse(false)
            if focusBadge.RegisterForDrag then
                focusBadge:RegisterForDrag()
            end
        end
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
        function(u)
            UI.OnMoverUnlock(u)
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
    local baseLabel = showTTK and ("TTK " .. ttkStr) or ""
    local baseChanged = (badge.lastLabel ~= baseLabel)
    if baseChanged then
        badge.lastLabel = baseLabel
        badge.text:SetText(baseLabel)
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
        local alertChanged = (badge.lastAlertLabel ~= alertLabel)
        if alertChanged then
            badge.lastAlertLabel = alertLabel
            badge.alertText:SetText(alertLabel)
        end
        if alertChanged or badge.lastStyleMode ~= "alert" then
            badge.lastStyleMode = "alert"
            local okW, tw = pcall(badge.alertText.GetStringWidth, badge.alertText)
            local aw = (okW and isSafeNum(tw)) and max(102, floor(tw + 16)) or 114
            -- Badge owns the visual size so Unlock Frames highlight matches IT'S DEAD.
            badge:SetSize(aw, 22)
            badge.alertLayer:ClearAllPoints()
            badge.alertLayer:SetAllPoints(badge)
            badge.alertLayer:SetAlpha(1)
            badge.alertLayer:Show()
            badge.bg:Hide()
            for i = 1, #badge.edges do
                badge.edges[i]:Hide()
            end
            badge.text:SetAlpha(0)
        end
        setAlertPulse(badge, pulseOn)
    else
        setAlertPulse(badge, false)
        local targetMode = showTTK and "ttk_show" or "ttk_hide"
        if baseChanged or badge.lastStyleMode ~= targetMode then
            badge.lastStyleMode = targetMode
            badge.alertLayer:Hide()
            badge.text:SetAlpha(1)
            badge.bg:SetShown(showTTK)
            for i = 1, #badge.edges do
                badge.edges[i]:SetShown(showTTK)
            end
            local okW, tw = pcall(badge.text.GetStringWidth, badge.text)
            local w = (okW and isSafeNum(tw)) and max(58, floor(tw + 14)) or 70
            badge:SetSize(w, 20)
        end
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

-- Renders protected-health secret TTK string + curve-driven alert layer alpha safely.
local function applyProtectedStyle(badge, st)
    local db = State.db
    local showTTK = (not db) or (db.ShowTTK ~= false)
    local showAlert = (not db) or (db.ShowAlert ~= false)
    local pulseOn = (not db) or (db.ExecutePulse ~= false)

    -- Never compare secret strings or do math on secret GetStringWidth().
    badge.lastLabel = nil
    badge.lastAlertLabel = nil
    badge.lastStyleMode = nil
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
        badge.text:SetAlpha(1)
        badge.bg:SetShown(showTTK)
        for i = 1, #badge.edges do
            badge.edges[i]:SetShown(showTTK)
        end
        badge:SetSize(82, 20)
        badge.alertLayer:ClearAllPoints()
        badge.alertLayer:SetPoint("CENTER", badge, "CENTER", 0, 0)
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
        badge.text:SetAlpha(1)
        badge.bg:SetShown(showTTK)
        for i = 1, #badge.edges do
            badge.edges[i]:SetShown(showTTK)
        end
        badge:SetSize(78, 20)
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
    sb:SetStatusBarColor(1.0, 0.72, 0.12, 0.85)
    if sb.SetReverseFill then
        sb:SetReverseFill(false)
    end

    local span = sb:GetStatusBarTexture()

    local fill = sb:CreateTexture(nil, "OVERLAY", nil, 1)
    coverSpan(fill, span)
    fill:SetTexture(WHITE)
    fill:SetVertexColor(1.0, 0.72, 0.12, 0.85)
    fill:Hide()

    local stripe = sb:CreateTexture(nil, "OVERLAY", nil, 2)
    coverSpan(stripe, span)
    stripe:SetTexture(STRIPES, "REPEAT", "REPEAT")
    stripe:SetVertexColor(0.55, 0.28, 0.0, 0.35)

    local crimson = sb:CreateTexture(nil, "OVERLAY", nil, 3)
    coverSpan(crimson, span)
    crimson:SetTexture(WHITE)
    crimson:SetVertexColor(0.95, 0.15, 0.25, 0.90)
    crimson:SetAlpha(0)

    local edge = sb:CreateTexture(nil, "OVERLAY", nil, 4)
    edge:SetTexture(WHITE)
    edge:SetWidth(2)
    if span then
        edge:SetPoint("TOPRIGHT", span, "TOPRIGHT", 1, 0)
        edge:SetPoint("BOTTOMRIGHT", span, "BOTTOMRIGHT", 1, 0)
    else
        edge:SetPoint("TOPRIGHT", sb, "TOPRIGHT", 0, 0)
        edge:SetPoint("BOTTOMRIGHT", sb, "BOTTOMRIGHT", 0, 0)
    end
    edge:SetVertexColor(1.0, 0.96, 0.72, 0.98)

    local lethal = CreateFrame("StatusBar", nil, bar)
    lethal:EnableMouse(false)
    lethal:SetAllPoints(bar)
    lethal:SetMinMaxValues(0, 1)
    lethal:SetValue(0)
    lethal:SetStatusBarTexture(WHITE)
    lethal:SetStatusBarColor(0, 0, 0, 0)
    lethal:Hide()

    bar.xiusOverlay = true
    sb.xiusOverlay = true
    lethal.xiusOverlay = true
    bar.sb = sb
    bar.span = span
    bar.fill = fill
    bar.stripe = stripe
    bar.crimson = crimson
    bar.edge = edge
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
            local kids = packChildren(pcall(frame.GetChildren, frame))
            if type(kids) == "table" then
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
-- When a plate addon parks its unitFrame on UIParent (not under the Blizzard plate),
-- the host must be that unitFrame or the fill draws under the custom bar.
local function lookupPlateBar(plate)
    if type(plate) ~= "table" or isForbidden(plate) then
        return nil, nil, false
    end
    local blizzardUF = safeField(plate, "UnitFrame")
    local altUF = safeField(plate, "unitFrame")
    -- Custom unitFrame (not Blizzard's): parent overlay to it and match its strata.
    if type(altUF) == "table" and altUF ~= blizzardUF and not isForbidden(altUF) then
        local hb = barFromFrame(altUF) or firstStatusBar(altUF, 2)
        if hb then
            return hb, altUF, true
        end
    end
    local hb = barFromFrame(blizzardUF)
    if hb and barShown(hb) then
        return hb, plate, false
    end
    hb = barFromFrame(plate)
    if hb and barShown(hb) then
        return hb, plate, false
    end
    -- Side-attached custom plate visual hanging off the Blizzard plate / WorldFrame.
    local tp = safeField(plate, "TPFrame")
    if type(tp) == "table" and not isForbidden(tp) then
        hb = barFromFrame(tp)
        if hb then
            return hb, plate, true
        end
    end
    local found = searchHealthBar(plate, 4)
    if found then
        return found, plate, true
    end
    if type(blizzardUF) == "table" then
        hb = firstStatusBar(blizzardUF, 2)
        if hb then
            return hb, plate, false
        end
        -- Hidden Blizzard bar still usable as last resort (scale/points).
        hb = barFromFrame(blizzardUF)
        if hb then
            return hb, plate, false
        end
    end
    hb = firstStatusBar(plate, 2)
    if hb then
        return hb, plate, true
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
    -- Custom hosts may live on UIParent, so do not require isUnderPlate for matchStrata bars.
    local cacheOk = entry and entry.plate == plate and type(entry.hb) == "table"
        and not isForbidden(entry.hb)
        and (entry.matchStrata or isUnderPlate(entry.hb, plate))
        and (entry.matchStrata or barShown(entry.hb) or isKnownHealthBar(entry.hb))
    local age = entry and isSafeNum(entry.at) and (now - entry.at) or 999
    if entry and cacheOk and age < UI.PLATE_RESCAN then
        return entry.hb, entry.host or plate, entry.matchStrata and true or false
    end
    -- Soft re-scan: keep cache if still valid but older than interval (delayed custom bars).
    local hb, host, matchStrata = lookupPlateBar(plate)
    if not hb and entry and cacheOk then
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
    local sb = bar.sb
    local edge = bar.edge
    if fatal == nil and secretAlpha ~= nil then
        if sb and sb.SetStatusBarColor then
            pcall(sb.SetStatusBarColor, sb, 1.0, 0.72, 0.12, 0.85)
        end
        if edge then
            edge:SetVertexColor(1.0, 0.96, 0.72, 0.98)
        end
        if pcall(crimson.SetAlpha, crimson, secretAlpha) then
            bar.isFatal = "curve"
            if bar.pulse and not bar.pulse:IsPlaying() then
                bar.pulse:Play()
            end
            return
        end
    end
    fatal = (fatal == true)
    if sb and sb.SetStatusBarColor then
        if fatal then
            pcall(sb.SetStatusBarColor, sb, 0.95, 0.15, 0.25, 0.90)
        else
            pcall(sb.SetStatusBarColor, sb, 1.0, 0.72, 0.12, 0.85)
        end
    end
    if edge then
        if fatal then
            edge:SetVertexColor(1.0, 0.35, 0.40, 1.0)
        else
            edge:SetVertexColor(1.0, 0.96, 0.72, 0.98)
        end
    end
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
    pcall(sb.SetFrameLevel, sb, level + 1)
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
        pcall(lethal.SetFrameLevel, lethal, level + 2)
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
    if bar.fill then
        bar.fill:Hide()
    end
    if bar.stripe then
        bar.stripe:Show()
    end
    if bar.edge then
        bar.edge:Show()
    end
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
    local plateOpts = UI._plateOpts
    if not plateOpts then
        plateOpts = { isPlate = true }
        UI._plateOpts = plateOpts
    end
    plateOpts.parent = host
    plateOpts.matchStrata = matchStrata
    return renderOverlay(UI.plateBars, unit, hb, host, dotDmg, scaleMax, scaleCur, fatal, nil, plateOpts)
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
    if not overlaysAllowed() or not Engine or not Engine.GetDoTInfo or (unit == "focus" and (not db or db.trackFocus ~= true)) then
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
    local unitOpts = UI._unitOpts
    if not unitOpts then
        unitOpts = { parent = UIParent, isPlate = false }
        UI._unitOpts = unitOpts
    end
    return renderOverlay(UI.frameBars, unit, hb, hostFrame, dotDmg, scaleMax, scaleCur, fatal, secretAlpha, unitOpts)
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
    return (okS and not isSecretVal(shown) and shown == true), width, bar.mode or "none"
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

local function simOnUpdate(_, dt)
    if not UI.simActive then
        simDriver:SetScript("OnUpdate", nil)
        simDriver:Hide()
        return
    end
    if Fn.InCombat and Fn.InCombat() then
        UI.StopSimulation(true)
        return
    end
    if dt ~= nil then
        if isSecretVal(dt) or type(dt) ~= "number" then
            return
        end
        UI._simAcc = (UI._simAcc or 0) + dt
        if UI._simAcc < 0.05 then
            return
        end
        UI._simAcc = 0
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
            local simUnitOpts = UI._simUnitOpts
            if not simUnitOpts then
                simUnitOpts = { parent = UIParent, isPlate = false }
                UI._simUnitOpts = simUnitOpts
            end
            renderOverlay(UI.frameBars, "target", hb, _G.TargetFrame, simDotRem, 100, simPct, isItsDead, nil, simUnitOpts)
        else
            releaseBar(UI.frameBars, "target")
        end
        local phb, phost, pMatch = resolvePlateHealthBar("target")
        if phb then
            local simPlateOpts = UI._simPlateOpts
            if not simPlateOpts then
                simPlateOpts = { isPlate = true }
                UI._simPlateOpts = simPlateOpts
            end
            simPlateOpts.parent = phost
            simPlateOpts.matchStrata = pMatch
            renderOverlay(UI.plateBars, "target", phb, phost, simDotRem, 100, simPct, isItsDead, nil, simPlateOpts)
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
    if Fn.InCombat and Fn.InCombat() then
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
