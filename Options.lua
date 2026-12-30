--[[
    Xius It's Dead — Options
    Clean XiusCore settings module for the standalone UIParent TTK badge.
]]

local addonName, ns = ...

local pcall = pcall
local type = type
local CreateFrame = CreateFrame
local UIParent = UIParent

local State = ns.State
local Const = ns.Const
local Fn = ns.Fn

ns.Options = ns.Options or {}
local Options = ns.Options

local fallbackFrame

local SUB_TABS = {
    { id = "general", text = "It's Dead" },
    { id = "plates", text = "Plates" },
    { id = "simulate", text = "Simulate & Reset" },
}

local function DB()
    return State.db or ns.db
end

local function SettingsLib()
    return _G.XiusCoreSettingsLib or _G.XiusUISettingsLib
end

local function CoreLoaded()
    if _G.XiusCore and _G.XiusCore.isCore then
        return true
    end
    if SettingsLib() then
        return true
    end
    if C_AddOns and C_AddOns.IsAddOnLoaded then
        local ok, loaded = pcall(C_AddOns.IsAddOnLoaded, "XiusCore")
        if ok and loaded then
            return true
        end
    end
    return false
end

local function Apply()
    if Fn.NotifyEnabled then
        Fn.NotifyEnabled()
    elseif ns.UI and ns.UI.RefreshAll then
        ns.UI.RefreshAll()
    end
end

local function RefreshPage()
    local Lib = SettingsLib()
    local function Go()
        if Lib and Lib.ShowPage and Lib.page == "ItsDead" and Lib.frame and Lib.frame:IsShown() then
            Lib:ShowPage("ItsDead", true)
        elseif Lib and Lib.RefreshPage then
            Lib:RefreshPage()
        end
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(0, Go)
    else
        Go()
    end
end

local function BuildGeneral(api, db)
    api:AddSection("Enable")
    api:AddCheckbox("Enable Xius It's Dead", function()
        return db.enabled ~= false
    end, function(value)
        db.enabled = value and true or false
        Apply()
    end, "Master switch for the lightweight 4 Hz Time-to-Kill badge.")

    api:AddSection("Tracked Units")
    api:AddCheckbox("Target TTK", function()
        return db.trackTarget ~= false
    end, function(value)
        db.trackTarget = value and true or false
        Apply()
    end, "Show a standalone TTK badge beside TargetFrame when target health is readable.")
    api:AddCheckbox("Focus TTK", function()
        return db.trackFocus == true
    end, function(value)
        db.trackFocus = value and true or false
        Apply()
    end, "Optional standalone TTK badge beside FocusFrame.")
    api:AddCheckbox("Health Bar / Nameplate DoT Overlay", function()
        return db.NameplateDotBar ~= false
    end, function(value)
        db.NameplateDotBar = value and true or false
        Apply()
    end, "Paints your remaining DoT damage as an amber StatusBar over the Target/Focus health bar and enemy nameplates, scaled to max HP (works with secret health). Pulses crimson when DoTs will finish the kill. Turning this off hides both.")
    api:AddSection("Time-to-Kill (TTK) & 'It's Dead!' Alert")
    api:AddCheckbox("Show Time-to-Kill (TTK) readout", function()
        return db.ShowTTK ~= false
    end, function(value)
        db.ShowTTK = value and true or false
        Apply()
    end, "Keeps the TTK frame visible whenever a valid attackable target is selected. Uses a 12 second health window and linear-regression DPS. Heals and a full health bar reset the window. DoT ticks are already in the health samples, so they are not added a second time.")
    api:AddCheckbox("Show 'IT'S DEAD!' lethal DoT alert", function()
        return db.ShowAlert ~= false
    end, function(value)
        db.ShowAlert = value and true or false
        Apply()
    end, "Switches the badge to crimson 'IT'S DEAD!' strictly when your active player DoTs on the target will finish it off (never triggers on pure melee/direct-damage kills).")
    api:AddCheckbox("Lethal DoT crimson pulse", function()
        return db.ExecutePulse ~= false
    end, function(value)
        db.ExecutePulse = value and true or false
        Apply()
    end, "Pulses the frame crimson while your active DoTs are lethal.")
    api:AddCheckbox("Lethal DoT audio cue", function()
        return db.ExecuteSound == true
    end, function(value)
        db.ExecuteSound = value and true or false
        Apply()
    end, "Plays a subtle ping once per target when your active DoTs become lethal.")
    api:AddSection("Death Recap")
    api:AddCheckbox("Show Death Recap on death", function()
        return db.showDeathRecap ~= false
    end, function(value)
        db.showDeathRecap = value and true or false
        if not db.showDeathRecap and ns.DeathRecap and ns.DeathRecap.Hide then
            ns.DeathRecap.Hide()
        end
    end, "When you die, shows which class defensives, healthstones, and healing potions were ready.")
    api:AddButtonRow("Preview the Death Recap panel with your current cooldowns", "Preview", function()
        if ns.DeathRecap and ns.DeathRecap.Show then
            ns.DeathRecap.Show(ns.DeathRecap.Snapshot())
        end
    end, "Opens the Death Recap panel now so you can check the Defensives Ready row. Type /xdead recap for the same preview.")
end

local function BuildSimulateTab(api)
    api:AddSection("Simulation")
    api:AddButtonRow("Run 10-second TTK + Health Bar DoT dry run (select a target first)", "Simulate", function()
        if ns.UI and ns.UI.StartSimulation then
            ns.UI.StartSimulation()
        end
    end, "Counts down 10.0s to 0.0s with a 12s DoT and triggers crimson 'IT'S DEAD!' when simulated DoTs become lethal. Aborts in combat.")

    api:AddSection("Position & Defaults")
    api:AddButtonRow("Reset movable TTK frame to default", "Reset Position", function()
        if ns.UI and ns.UI.ResetPosition then
            ns.UI.ResetPosition(false)
        end
        Apply()
    end, "Unlock Frames in Xius Core, then drag the TTK / IT'S DEAD badge anywhere. Reset snaps it back beside the target health bar.")
    api:AddButtonRow("Restore all defaults", "Reset All", function()
        Fn.ResetAll()
        RefreshPage()
        Apply()
    end, "Restores default TTK, alert, overlay, and position settings.")
end

function Options.Setup()
    if Options.ready then
        return
    end
    local Lib = SettingsLib()
    if not Lib or not Lib.RegisterModule then
        return
    end
    Lib:RegisterModule({
        id = "ItsDead",
        title = "Xius It's Dead",
        menuTitle = "It's Dead",
        group = "HUD & Combat",
        order = 35,
        hidePageTitle = true,
        slashCommands = { "/xdead", "/xplates", "/xiusplates", "/plates", "/xp" },
        activeSubTab = "general",
        subTabs = SUB_TABS,
        defaults = Const.DEFAULTS,
        getDB = function()
            return DB()
        end,
        onResetDefaults = function()
            Fn.ResetAll()
            Apply()
        end,
        buildContent = function(_, api, spec, tabId)
            local db = DB()
            if not db then
                api:AddNote("Xius It's Dead is still loading.")
                return
            end
            local subTab = tabId or (spec and spec.activeSubTab) or "general"
            if subTab == "plates" then
                if ns.PlatesNs and ns.PlatesNs.Options and ns.PlatesNs.Options.BuildContent then
                    ns.PlatesNs.Options.BuildContent(api)
                else
                    api:AddNote("Xius Plates module is still loading.")
                end
            elseif subTab == "simulate" then
                BuildSimulateTab(api)
            else
                BuildGeneral(api, db)
            end
        end,
    })
    Options.ready = true
    if ns.UI and ns.UI.RegisterMover then
        ns.UI.RegisterMover()
    end
end

local function EnsureFallback()
    if fallbackFrame then
        return fallbackFrame
    end
    -- Plain frame + textures only: avoids secret-width UI taint.
    local f = CreateFrame("Frame", "XiusItsDeadFallbackOptions", UIParent)
    f:SetSize(320, 150)
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:Hide()
    local bg = f:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.067, 0.075, 0.094, 0.95)
    local edge = f:CreateTexture(nil, "BORDER")
    edge:SetTexture("Interface\\Buttons\\WHITE8X8")
    edge:SetVertexColor(1.0, 0.82, 0.0, 0.55)
    edge:SetPoint("TOPLEFT", 0, 0)
    edge:SetPoint("TOPRIGHT", 0, 0)
    edge:SetHeight(1)
    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", 0, -14)
    title:SetTextColor(1.0, 0.82, 0.0)
    title:SetText("Xius It's Dead")
    local note = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    note:SetPoint("TOP", 0, -44)
    note:SetText("Type /xdead test to preview or enable XiusCore for settings.")
    local close = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    close:SetSize(80, 22)
    close:SetPoint("BOTTOM", 0, 16)
    close:SetText("Close")
    close:SetScript("OnClick", function()
        f:Hide()
    end)
    if UISpecialFrames then
        UISpecialFrames[#UISpecialFrames + 1] = "XiusItsDeadFallbackOptions"
    end
    fallbackFrame = f
    return f
end

function Options.Open(subTab)
    if CoreLoaded() then
        if not Options.ready then
            Options.Setup()
        end
        local Lib = SettingsLib()
        if Lib and Lib.OpenModule then
            Lib:OpenModule("ItsDead", subTab)
            return
        end
    end
    EnsureFallback():Show()
end

function Options.OnLoaded()
    if CoreLoaded() then
        Options.Setup()
    end
end

local waiter = CreateFrame("Frame")
waiter:RegisterEvent("ADDON_LOADED")
waiter:SetScript("OnEvent", function(self, _, name)
    if name == "XiusCore" or name == addonName then
        if CoreLoaded() then
            Options.Setup()
            if Options.ready then
                self:UnregisterEvent("ADDON_LOADED")
            end
        end
    end
end)
