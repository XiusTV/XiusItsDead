--[[
    Xius Plates — single settings page registered inside Xius Core.
    Sections: General & CVars, Appearance, Alpha & Threat, Indicators & Cast Bar.
]]

local _, parentNs = ...
parentNs.PlatesNs = parentNs.PlatesNs or {}
local ns = parentNs.PlatesNs

local floor = math.floor
local tonumber = tonumber

local Const = ns.Const
local Fn = ns.Fn
local Options = ns.Options

local TEXTURE_ITEMS = {
    { value = "flat", text = "Flat" },
    { value = "blizzard", text = "Blizzard" },
    { value = "smooth", text = "Smooth" },
}

local THREAT_ROLE_ITEMS = {
    { value = "auto", text = "Auto (Tank in group as Tank, Red solo/DPS)" },
    { value = "tank", text = "Always Tank" },
    { value = "dps", text = "Always DPS / Healer" },
    { value = "off", text = "Off" },
}

local function SettingsLib()
    return _G.XiusCoreSettingsLib or _G.XiusUISettingsLib
end

local function RefreshPage()
    local Lib = SettingsLib()
    if Lib and Lib.ShowPage and Lib.page == "ItsDead" and Lib.frame and Lib.frame:IsShown() then
        Lib:ShowPage("ItsDead", true, "plates")
    elseif Lib and Lib.RefreshPage then
        Lib:RefreshPage()
    end
end

local function BuildPage(api, db)
    api:AddSection("General & CVars")
    api:AddCheckbox("Enable Xius Plates", function()
        return db.enabled ~= false
    end, function(v)
        db.enabled = v and true or false
        Fn.ApplyLive()
    end, "Turns the Xius nameplate overlays on or off. Blizzard nameplates stay available through the client CVars below.")

    api:AddCheckbox("Show Enemy Nameplates", function()
        return db.showEnemy ~= false
    end, function(v)
        db.showEnemy = v and true or false
        Fn.ApplyLive()
    end, "Client CVar: show nameplates for enemy units. Applied out of combat.")

    api:AddCheckbox("Show Friendly Nameplates", function()
        return db.showFriendly and true or false
    end, function(v)
        db.showFriendly = v and true or false
        Fn.ApplyLive()
    end, "Client CVar: show nameplates for friendly players. Applied out of combat.")

    api:AddCheckbox("Show Friendly NPCs", function()
        return db.showFriendlyNPC and true or false
    end, function(v)
        db.showFriendlyNPC = v and true or false
        Fn.ApplyLive()
    end, "Client CVar: show nameplates for friendly NPCs. Applied out of combat.")

    api:AddCheckbox("Stacking Enemy Nameplates", function()
        return db.stackEnemy ~= false
    end, function(v)
        db.stackEnemy = v and true or false
        Fn.ApplyLive()
    end, "Stacks enemy nameplates instead of overlapping them. Applied out of combat.")

    api:AddCheckbox("Stacking Friendly Nameplates", function()
        return db.stackFriendly ~= false
    end, function(v)
        db.stackFriendly = v and true or false
        Fn.ApplyLive()
    end, "Stacks friendly nameplates instead of overlapping them. Applied out of combat.")

    api:AddCheckbox("Hide Realm Names", function()
        return db.hideRealmNames ~= false
    end, function(v)
        db.hideRealmNames = v and true or false
        Fn.ApplyLive()
    end, "Shows only the character first name. On Forever this also hides the surname.")

    api:AddCheckbox("Class-Color Player Names", function()
        return db.classColorNames ~= false
    end, function(v)
        db.classColorNames = v and true or false
        Fn.ApplyLive()
    end, "Colors player names with their class color. Friendly NPCs with a class also use that class color while Friendly Name-Only is on.")

    api:AddCheckbox("Friendly Name-Only (No Bar)", function()
        return db.friendlyNameOnly ~= false
    end, function(v)
        db.friendlyNameOnly = v and true or false
        Fn.ApplyLive()
    end, "Hides the health bar on friendly players and friendly NPCs and shows only the class-colored name. Enemy plates stay unchanged. Toggle off to restore the full friendly bar immediately.")

    api:AddSlider("View Distance", 20, 60, 1, function()
        return tonumber(db.viewDistance) or 41
    end, function(v)
        db.viewDistance = floor((tonumber(v) or 41) + 0.5)
        Fn.ApplyLive()
    end, "How far nameplates stay visible, in yards. Default 41. Applied out of combat.")

    api:AddSection("Appearance")
    api:AddSlider("Scale", 0.60, 1.60, 0.05, function()
        return tonumber(db.scale) or 1
    end, function(v)
        db.scale = floor(((tonumber(v) or 1) * 20) + 0.5) / 20
        Fn.ApplyLive()
    end, "Overall nameplate overlay scale.")

    api:AddSlider("Width", 70, 180, 1, function()
        return tonumber(db.width) or 124
    end, function(v)
        db.width = floor((tonumber(v) or 124) + 0.5)
        Fn.ApplyLive()
    end, "Health bar width in pixels. Default is 124.")

    api:AddSlider("Height", 6, 24, 1, function()
        return tonumber(db.height) or 14
    end, function(v)
        db.height = floor((tonumber(v) or 14) + 0.5)
        Fn.ApplyLive()
    end, "Health bar height in pixels. Default is 14.")

    api:AddSlider("Border Thickness", 1, 3, 1, function()
        return tonumber(db.borderThickness) or 1
    end, function(v)
        db.borderThickness = floor((tonumber(v) or 1) + 0.5)
        Fn.ApplyLive()
    end, "Dark border around the health and cast bars.")

    api:AddDropdown("Health Bar Texture", TEXTURE_ITEMS, function()
        return db.barTexture or "flat"
    end, function(v)
        db.barTexture = v
        Fn.ApplyLive()
    end, "Fill texture used by the health and cast bars.")

    api:AddSlider("Font Size", 7, 14, 1, function()
        return tonumber(db.fontSize) or 10
    end, function(v)
        db.fontSize = floor((tonumber(v) or 10) + 0.5)
        Fn.ApplyLive()
    end, "Name, level, health, and cast text size.")

    api:AddSection("Alpha & Threat")
    api:AddSlider("Non-target Alpha", 0.15, 1.00, 0.05, function()
        return tonumber(db.nonTargetAlpha) or 0.85
    end, function(v)
        db.nonTargetAlpha = floor(((tonumber(v) or 0.85) * 20) + 0.5) / 20
        Fn.ApplyLive()
    end, "Opacity of nameplates that are not your current target.")

    api:AddSlider("Out-of-Range Alpha", 0.10, 1.00, 0.05, function()
        return tonumber(db.outOfRangeAlpha) or 0.45
    end, function(v)
        db.outOfRangeAlpha = floor(((tonumber(v) or 0.45) * 20) + 0.5) / 20
        Fn.ApplyLive()
    end, "Opacity of nameplates outside interaction range.")

    api:AddSlider("Target Scale", 1.00, 1.35, 0.01, function()
        return tonumber(db.targetScale) or 1.12
    end, function(v)
        db.targetScale = floor(((tonumber(v) or 1.12) * 100) + 0.5) / 100
        Fn.ApplyLive()
    end, "Scale bump applied to your current target.")

    api:AddDropdown("Threat Role", THREAT_ROLE_ITEMS, function()
        return db.threatRole or "auto"
    end, function(v)
        db.threatRole = v or "auto"
        db.threatColors = db.threatRole ~= "off"
        Fn.ApplyLive()
    end, "Auto uses tank colors only while grouped as Tank (royal blue = your aggro, cyan-blue = another tank's aggro, amber = losing aggro, red = DPS/healer aggro). Solo and DPS/Healer stay red when you have aggro. Always Tank forces tank colors.")

    api:AddCheckbox("Execute Range Indicator", function()
        return db.executeRange ~= false
    end, function(v)
        db.executeRange = v and true or false
        Fn.ApplyLive()
    end, "Adds a gold glow when the unit is at or below the execute threshold.")

    api:AddSlider("Execute Threshold", 5, 35, 1, function()
        return tonumber(db.executeThreshold) or 20
    end, function(v)
        db.executeThreshold = floor((tonumber(v) or 20) + 0.5)
        if ns.Plates.RebuildExecuteCurve then
            ns.Plates.RebuildExecuteCurve()
        end
        Fn.ApplyLive()
    end, "Health percent that triggers the execute glow. Default 20%.")

    api:AddSection("Indicators & Cast Bar")
    api:AddCheckbox("Quest Icon", function()
        return db.showQuest ~= false
    end, function(v)
        db.showQuest = v and true or false
        Fn.ApplyLive()
    end, "Marks units that are objectives for your current quests.")

    api:AddCheckbox("Color Quest Mobs Orange", function()
        return db.colorQuestMobs ~= false
    end, function(v)
        db.colorQuestMobs = v and true or false
        Fn.ApplyLive()
    end, "Colors active quest-objective enemy health bars orange (#FF7A00). Tank and group threat colors still take priority in combat.")

    api:AddCheckbox("Elite / Rare / World Boss Icon", function()
        return db.showElite ~= false
    end, function(v)
        db.showElite = v and true or false
        Fn.ApplyLive()
    end, "Shows a classification icon for elite, rare, and world boss units.")

    api:AddCheckbox("Class / Faction Icon", function()
        return db.showClassIcon and true or false
    end, function(v)
        db.showClassIcon = v and true or false
        Fn.ApplyLive()
    end, "Shows a class icon on player nameplates.")

    api:AddCheckbox("Player Debuffs", function()
        return db.showDebuffs ~= false
    end, function(v)
        db.showDebuffs = v and true or false
        Fn.ApplyLive()
    end, "Shows a compact row of your own debuffs and DoTs above the nameplate.")

    api:AddCheckbox("Cast Bar", function()
        return db.showCastBar ~= false
    end, function(v)
        db.showCastBar = v and true or false
        Fn.ApplyLive()
    end, "Shows a cast bar under the health bar with spell icon, name, and timer.")

    api:AddSlider("Cast Bar Height", 4, 14, 1, function()
        return tonumber(db.castBarHeight) or 8
    end, function(v)
        db.castBarHeight = floor((tonumber(v) or 8) + 0.5)
        Fn.ApplyLive()
    end, "Height of the cast bar under the health bar.")

    api:AddButtonRow("Reset every Xius Plates option", "Reset to Defaults", function()
        Fn.ResetDefaults()
        RefreshPage()
    end, "Restores Plates settings in XiusItsDeadDB.plates to the built-in defaults and reapplies client CVars out of combat.")
end

function Options.BuildContent(api)
    BuildPage(api, Fn.DB())
end

function Options.Setup()
    Options.ready = true
end

function Options.Open()
    if parentNs and parentNs.Options and parentNs.Options.Open then
        parentNs.Options.Open("plates")
        return
    end
    local Lib = SettingsLib()
    if Lib and Lib.OpenModule then
        Lib:OpenModule("ItsDead", "plates")
        return
    end
    Fn.Print("Xius Core is required. Enable XiusCore, then type /xplates.")
end
