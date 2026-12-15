-- =========================================================
-- FS25 Realistic Fuel Costs - FuelCostsManager
-- =========================================================
-- Central coordinator. Owns all subsystems.
-- Installs game hooks and drives the update loop.
--
-- Global reference: g_FuelCostsManager
-- =========================================================

---@class FuelCostsManager
FuelCostsManager = FuelCostsManager or {}
FuelCostsManager.__index = FuelCostsManager

function FuelCostsManager.new()
    local self = setmetatable({}, FuelCostsManager)

    self.settings        = FuelSettings.new()
    self.settingsManager = FuelSettingsManager.new(self.settings)
    self.priceEngine     = FuelPriceEngine.new(self.settings)
    self.hud             = FuelHUD.new(self.settings, self.priceEngine)
    self.settingsPanel   = FuelSettingsPanel.new(self)

    self.initialized = false
    self.lastSeason  = nil   -- the season the server last priced (not saved)
    self.lastSeenK   = nil   -- the month counter a client last saw (not saved)

    self._wasFueling       = false
    self._fuelSessionAdded = 0
    self._fuelStopTimer    = 0
    self._prevDieselLevel  = nil
    self._trackedVehicle   = nil

    FuelLogger.info("FuelCostsManager created")
    return self
end

-- -------------------------------------------------------
-- Lifecycle
-- -------------------------------------------------------

function FuelCostsManager:init()
    local _, loaded, oldSave = self:_loadSettings()
    self.hud:init()
    self.hud:updatePosition()
    FuelNetworkEvents_Register()

    local pe = self.priceEngine
    -- D_map and DEF_map: the map's own prices, read before the mod writes them.
    pe:captureOriginalPrices()

    -- Refuel detection runs in update() via fill level delta monitoring.
    -- FillTrigger.fillVehicle is NOT called by FS25 fuel stations (they use
    -- a subclass that overrides it), so hook-based detection is unreliable.

    if g_server ~= nil then
        -- Start rule: no version-2 state (new save, old save, or the mod added to a
        -- running game). x = v = 0, no events, a new seed, the current calendar, no
        -- step. A StateLedger block, applied after init, can still replace it.
        if not loaded then
            local env = self:_environment()
            pe:startFresh(env and env.currentPeriod, env and env.currentMonotonicDay)
            if oldSave then
                local before = self.settings.priceVolatility
                if before ~= 1 then self.settings.priceVolatility = 3 end
                FuelLogger.info("Loaded an old FuelCosts save: the monthly price model starts at the map price; "
                    .. "the old price, shock and base price are ignored; price movement %d -> %d",
                    before or 0, self.settings.priceVolatility)
            end
        end
        self:_refreshPrice(false)
    end
    -- A client writes nothing until the server's first sync.

    self:_rememberSavedState()
    self.initialized = true
    FuelLogger.info("Initialized: map DIESEL $%.4f/L, current $%.4f/L",
        pe.originalDieselPrice or 0, pe:getDisplayPrice())
end

function FuelCostsManager:_environment()
    return g_currentMission ~= nil and g_currentMission.environment or nil
end

function FuelCostsManager:update(dt)
    if not self.initialized then return end

    if self.settingsPanel then self.settingsPanel:update() end
    if self.hud           then self.hud:update(dt)         end

    -- The market runs on the server also while the mod is disabled, so a player
    -- cannot stop it in a dip.
    if g_server ~= nil then
        self:_pollCalendar()
    end

    if not self.settings.enabled then return end

    -- Refuel detection: monitor diesel fill level on the player's current vehicle.
    -- Hook-based detection (FillTrigger.fillVehicle) doesn't work because FS25
    -- fuel stations use a subclass that never calls the base method.
    if self.settings.showNotifications then
        self:_updateRefuelDetection(dt)
    end
end

-- Server: one month step per game month crossed, from the calendar fields only.
function FuelCostsManager:_pollCalendar()
    local env = self:_environment()
    if env == nil then return end
    local pe = self.priceEngine
    local n = pe:monthsCrossed(env.currentPeriod, env.currentMonotonicDay)
    if n > 0 then
        -- a save that loaded with the mod off: remember the month counter before this step
        if not self.settings.enabled and self._kAtDisable == nil then self:_markDisabled() end
        pe:advanceMonths(n)
        -- while disabled, clients keep the map price they were sent at the toggle
        self:_refreshPrice(self.settings.enabled)
        FuelLogger.debug("Month step x%d: $%.4f/L (F %.3f)", n, pe.currentPrice or 0, pe.factor or 1)
        self:_notifyMonth()
    elseif env.currentSeason ~= self.lastSeason then
        self:_refreshPrice(self.settings.enabled)
    end
end

-- Server: price of this month from the state, then write it (or the map prices
-- while the mod is disabled) and, if asked, send it to the clients.
function FuelCostsManager:_refreshPrice(broadcast)
    if g_server == nil then return end
    local pe = self.priceEngine
    local env = self:_environment()
    self.lastSeason = env and env.currentSeason or nil
    pe:recompute(self.lastSeason)
    if self.settings.enabled then
        pe:applyToFillTypes()
    else
        pe:restoreOriginalPrices()
    end
    if broadcast then self:_broadcastPrice() end
end

-- Every UI path that changes a price setting (F5 panel, SettingsHub, reset to
-- defaults) calls this. Settings only weight the parts: no draw, no state change.
-- A client's own settings copy has no price effect (#34).
function FuelCostsManager:onPriceSettingChanged()
    if g_server == nil then return end
    local pe = self.priceEngine
    local before, factorBefore = pe.currentPrice, pe.factor
    self:_refreshPrice(false)
    -- The trend arrow is this month against last month; it must not show a setting change.
    -- A change that leaves F the same (difficulty scales only the normal price; the mod off
    -- and on) scales last month's price by the same ratio. A change that moves F moves it in
    -- a way last month's price cannot follow, so the trend shows stable until the next month.
    if before ~= nil and before > 0 and pe.currentPrice ~= nil then
        if factorBefore ~= nil and math.abs((pe.factor or 1) - factorBefore) < 1e-12 then
            if pe.previousPrice ~= nil then pe.previousPrice = pe.previousPrice * (pe.currentPrice / before) end
        else
            pe.previousPrice = pe.currentPrice
        end
    end
    -- The copy that a save from the settings panel writes can be of an earlier month, so
    -- its last month's price cannot follow every setting change: it drops it, and a load
    -- of that save shows a stable trend for its month. (Its currentPrice stays the price at
    -- the last game save, for readers; load computes the price again.)
    local saved = self._savedPriceState
    if saved ~= nil then saved.previousPrice = nil end
    -- Enabled again after months that stepped while the mod was off: one monthly message,
    -- as a client shows it (its month counter was frozen while the mod was off).
    local missed = false
    if self.settings.enabled then
        missed = self._kAtDisable ~= nil and pe.k > self._kAtDisable
        self._kAtDisable = nil
    elseif self._kAtDisable == nil then
        self:_markDisabled()
    end
    self:_broadcastPrice()
    if missed then self:_notifyMonth() end
end

-- Server: the mod is off from now on. Clients keep the month counter they were last sent
-- (getSyncValues sends it while the mod is off), and the server keeps the same value, so
-- both show one message when the mod is on again after months off.
function FuelCostsManager:_markDisabled()
    local pe = self.priceEngine
    self.lastEnabledK = self.lastEnabledK or pe.k
    self._kAtDisable = self.lastEnabledK
end

-- Client: the server's price, F, last month's price and month counter arrived.
function FuelCostsManager:onPriceSync(price, factor, previousPrice, k)
    if g_server ~= nil then return end   -- the server owns the state
    if type(price) ~= "number" or price <= 0 then return end
    local pe = self.priceEngine
    pe:captureOriginalPrices()
    pe:setSynced(price, factor, previousPrice, k)
    if self.settings.enabled then pe:applyToFillTypes() end
    if k ~= nil then
        -- a join, a resend, a setting change or a disable carries a k already seen: no
        -- flash. Enabling again after months off sends the current k: one flash.
        if self.lastSeenK ~= nil and k > self.lastSeenK then self:_notifyMonth() end
        if self.lastSeenK == nil or k > self.lastSeenK then self.lastSeenK = k end
    end
end

function FuelCostsManager:delete()
    if self.settingsPanel then self.settingsPanel:delete() end
    -- Restore DIESEL pricePerLiter so other mods/saves aren't affected
    self.priceEngine:restoreOriginalPrices()
    if self.hud then self.hud:delete() end
    self.initialized = false
    FuelLogger.info("Deleted")
end

-- -------------------------------------------------------
-- Refuel detection (fill level delta, update-loop driven)
-- -------------------------------------------------------

-- Returns the root motorized vehicle under the local player that has a
-- DIESEL fill unit, or nil. Walks up rootVehicle to skip hand tools.
function FuelCostsManager:_getLocalDieselVehicle()
    if not g_localPlayer then return nil end
    local vehicle = g_localPlayer:getCurrentVehicle()
    if not vehicle then return nil end
    if vehicle.rootVehicle and vehicle.rootVehicle ~= vehicle then
        vehicle = vehicle.rootVehicle
    end
    local spec = vehicle.spec_fillUnit
    if not spec or not spec.fillUnits then return nil end
    for _, fillUnit in ipairs(spec.fillUnits) do
        if fillUnit.fillType == FillType.DIESEL then
            return vehicle, fillUnit
        end
    end
    return nil
end

function FuelCostsManager:_updateRefuelDetection(dt)
    local vehicle, fillUnit = self:_getLocalDieselVehicle()
    local level = fillUnit and fillUnit.fillLevel or nil

    if level ~= nil and self._prevDieselLevel ~= nil and self._trackedVehicle == vehicle then
        local delta = level - self._prevDieselLevel
        if delta > 0.01 then
            -- Fuel level is rising — active refueling
            if not self._wasFueling then
                self._wasFueling       = true
                self._fuelSessionAdded = 0
                self._fuelStopTimer    = 0
                FuelLogger.debug("Notif: refuel session STARTED (delta=%.2fL)", delta)
                local modEnv  = g_modEnvironments and g_modEnvironments[(FcModName or g_currentModName)]
                local i18n    = (modEnv and modEnv.i18n) or g_i18n
                local startMsg = (i18n and i18n:getText("fc_notification_refueling")) or "Refueling..."
                self.hud:flash(startMsg, {0.55, 0.80, 0.95, 1.0}, 2.5)
            end
            self._fuelSessionAdded = self._fuelSessionAdded + delta
            self._fuelStopTimer    = 0
        end
    end

    self._prevDieselLevel = level
    self._trackedVehicle  = vehicle

    -- Session-end timer: fires "Fuelled X L, <cost>" after 1.5 s of no fill activity;
    -- the cost is in the player's currency (FuelConstants.formatMoney).
    if self._wasFueling then
        self._fuelStopTimer = self._fuelStopTimer + dt / 1000
        if self._fuelStopTimer >= 1.5 then
            self._wasFueling = false
            FuelLogger.debug("Notif: refuel session ENDED — %.1fL added", self._fuelSessionAdded)
            if self._fuelSessionAdded > 0.1 then
                local cost = self._fuelSessionAdded * self.priceEngine:getDisplayPrice()
                local text = self:_fillText(self._fuelSessionAdded, cost)
                if text ~= nil then self.hud:flash(text) end
            end
            self._fuelSessionAdded = 0
            self._fuelStopTimer    = 0
        end
    end
end

-- "Fuelled 100L, $ 153.00": the fill message, with the cost in the player's currency.
-- A missing text falls back to English; a translation that does not take the cost as
-- text (an old "%.2f") gives nil, so no message, never an error out of update.
function FuelCostsManager:_fillText(litres, cost)
    local modEnv = g_modEnvironments and g_modEnvironments[(FcModName or g_currentModName)]
    local i18n   = (modEnv and modEnv.i18n) or g_i18n
    local fmt    = i18n and i18n:getText("fc_notification_fill")
    if type(fmt) ~= "string" or fmt == "" or fmt == "fc_notification_fill" or not string.find(fmt, "%%") then
        fmt = "Fuelled %.0fL, %s"
    end
    local ok, text = pcall(string.format, fmt, litres, FuelConstants.formatMoney(cost, 2))
    if ok then return text end
    return nil
end

-- -------------------------------------------------------
-- Monthly price notification
-- -------------------------------------------------------

-- "Diesel this month: $ 1.55/L (+3%)": the price, in the player's currency, and its
-- ratio to normal. Nothing about market events (size, direction, age) is shown: that
-- would tell the future.
function FuelCostsManager:_notifyMonth()
    if not self.settings.showNotifications or not self.settings.enabled then return end
    local pe = self.priceEngine
    local modEnv = g_modEnvironments and g_modEnvironments[(FcModName or g_currentModName)]
    local i18n   = (modEnv and modEnv.i18n) or g_i18n
    local fmt = i18n and i18n:getText("fc_notification_month")
    if type(fmt) ~= "string" or fmt == "" or fmt == "fc_notification_month" or not string.find(fmt, "%%") then
        fmt = "Diesel this month: %s/L (%+.0f%%)"
    end
    -- Round the size, half away from zero, the same way up and down; never "-0%".
    local f = pe.factor or 1
    local pct = math.floor(math.abs(f - 1) * 100 + 0.5 + 1e-9)
    if f < 1 and pct > 0 then pct = -pct end
    local ok, text = pcall(string.format, fmt, FuelConstants.formatMoney(pe:getDisplayPrice(), 2), pct)
    if ok then
        local status = pe:getPriceStatus()
        local col = status == "cheap" and {0.40, 0.85, 0.40, 1.0}
            or (status == "expensive" and {0.95, 0.35, 0.35, 1.0} or {0.55, 0.80, 0.95, 1.0})
        self.hud:flash(text, col, 4)
    end
end

-- -------------------------------------------------------
-- Multiplayer
-- -------------------------------------------------------

function FuelCostsManager:_broadcastPrice()
    if g_server == nil then return end
    -- The values first on both paths, so lastEnabledK follows every send (NetworkSync
    -- may read them later through the bridge).
    local price, factor, previousPrice, k = self:getSyncValues()
    -- Delegate to NetworkSync when it is present (full price snapshot); otherwise fall
    -- back to the own broadcast event exactly as before.
    if FuelNetworkSyncBridge ~= nil and FuelNetworkSyncBridge.syncNow() then
        return
    end
    if price == nil then return end
    g_server:broadcastEvent(FuelPriceSyncEvent.new(price, factor, previousPrice, k))
end

-- Server: the 4 values a client gets (FuelPriceSyncEvent, the NetworkSync bridge, and
-- the join reply, which the guard in FuelRequestSyncEvent:run drops today: #33). They
-- describe the price the server writes: while the mod is disabled that is the map price
-- with F = 1, and k stays at the last value sent while enabled, so a client does not flash
-- for months nobody pays. nil before the first price. On a map with no DIESEL fill type
-- there is no map price: the model values go out (price 0, which clients ignore).
function FuelCostsManager:getSyncValues()
    local pe = self.priceEngine
    if pe.currentPrice == nil then return nil end
    if self.settings.enabled or pe.originalDieselPrice == nil then
        self.lastEnabledK = pe.k
        return pe.currentPrice, pe.factor or 1, pe.previousPrice or pe.currentPrice, pe.k
    end
    -- freeze k at its first disabled use (also when the save loaded disabled)
    self.lastEnabledK = self.lastEnabledK or pe.k
    local map = pe.originalDieselPrice
    return map, 1.0, map, self.lastEnabledK
end

-- -------------------------------------------------------
-- Save / Load
-- -------------------------------------------------------

-- Returns hadFile, loaded (a version-2 price state was applied, server only),
-- oldSave (the file has no modelVersion: a save of the old daily model).
function FuelCostsManager:_loadSettings()
    local path = g_currentMission and g_currentMission.missionInfo
        and g_currentMission.missionInfo.savegameDirectory
    if not path then return false, false, false end

    local xmlPath = path .. "/FS25_FuelCosts.xml"
    local xmlFile = XMLFile.loadIfExists("FuelCostsSettings", xmlPath)
    if not xmlFile then return false, false, false end

    local priceKey = FuelConstants.SAVE.XML_KEY .. ".price"
    self.settingsManager:loadFromXML(xmlFile, FuelConstants.SAVE.XML_KEY .. ".settings")
    local version = xmlFile:getInt(priceKey .. ".modelVersion", 0) or 0
    local loaded = false
    if g_server ~= nil then
        loaded = self.priceEngine:loadFromXML(xmlFile, priceKey)
    end
    xmlFile:delete()
    if version == FuelConstants.MODEL.VERSION and not loaded and g_server ~= nil then
        FuelLogger.warning("The saved price state in %s is not readable; the price model starts fresh", xmlPath)
    end
    FuelLogger.info("Settings loaded from %s", xmlPath)
    return true, loaded, version == 0
end

-- The price state of the last game save (or of the load). A save from the settings
-- panel writes this one, not the live state: otherwise a reload without a game save
-- would pair an older calendar with months stepped later.
function FuelCostsManager:_rememberSavedState()
    if g_server ~= nil then self._savedPriceState = self.priceEngine:getState() end
end

-- fromGameSave: true from the FSCareerMissionInfo.saveToXMLFile hook (main.lua); the
-- settings panel calls save() without it.
function FuelCostsManager:save(fromGameSave)
    local path = g_currentMission and g_currentMission.missionInfo
        and g_currentMission.missionInfo.savegameDirectory
    if not path then return end

    local xmlPath = path .. "/FS25_FuelCosts.xml"
    local xmlFile = XMLFile.create("FuelCostsSettings", xmlPath, FuelConstants.SAVE.XML_KEY)
    if not xmlFile then return end

    self.settingsManager:saveToXML(xmlFile, FuelConstants.SAVE.XML_KEY .. ".settings")
    if fromGameSave or self._savedPriceState == nil then self:_rememberSavedState() end
    self.priceEngine:saveToXML(xmlFile, FuelConstants.SAVE.XML_KEY .. ".price", self._savedPriceState)
    xmlFile:save()
    xmlFile:delete()
    FuelLogger.info("Saved to %s", xmlPath)
end

-- -------------------------------------------------------
-- Settings panel
-- -------------------------------------------------------

function FuelCostsManager:onToggleHUDInput()
    -- MasterHUD takeover: with MasterHUD installed it owns the suite-wide hide/move
    -- binds, so this per-mod key is deliberately inert. Standalone, it runs.
    if ((g_currentMission ~= nil and g_currentMission.masterHUD) or g_masterHUD) ~= nil then
        return
    end
    if self.settings == nil then return end
    self.settings.hudEnabled = not self.settings.hudEnabled
    if self.hud ~= nil and self.hud.flash ~= nil then
        self.hud:flash(self.settings.hudEnabled and "Fuel HUD shown" or "Fuel HUD hidden",
            {0.55, 0.80, 0.95, 1.0}, 2.0)
    end
end

function FuelCostsManager:onHUDEditInput()
    -- MasterHUD takeover: with MasterHUD installed it owns the suite-wide hide/move
    -- binds, so this per-mod key is deliberately inert. Standalone, it runs.
    if ((g_currentMission ~= nil and g_currentMission.masterHUD) or g_masterHUD) ~= nil then
        return
    end
    local hud = self.hud
    if hud == nil then return end
    if hud.editMode then hud:exitEditMode() else hud:enterEditMode() end
end

function FuelCostsManager:onOpenSettingsInput()
    if self.settingsPanel then
        self.settingsPanel:toggle()
    end
end

-- -------------------------------------------------------
-- Console commands
-- -------------------------------------------------------

function FuelCostsManager:registerConsoleCommands()
    addConsoleCommand("FuelCostsInfo",       "Show current fuel price",             "consoleInfo",      self)
    addConsoleCommand("FuelCostsDebug",      "Toggle debug logging",                "consoleDebug",     self)
    addConsoleCommand("FuelCostsTestNotif",  "Fire a test flash notification",      "consoleTestNotif", self)
end

-- Price, normal price N, F and the season. Nothing about market events.
function FuelCostsManager:consoleInfo()
    local pe = self.priceEngine
    local env = self:_environment()
    -- A client's difficulty copy is not synced (#34), so it shows normal as price / F.
    local normal = pe:getNormalPrice()
    if g_server == nil and (pe.factor or 0) > 0 then normal = pe:getDisplayPrice() / pe.factor end
    FuelLogger.info("Current price: $%.4f/L | Normal: $%.4f/L | F: %.3f | Status: %s | Season: %s | Month: %d%s",
        pe:getDisplayPrice(), normal, pe:getShownFactor(), pe:getPriceStatus(),
        tostring(env and env.currentSeason), pe.k or 0,
        pe:isShowingMapPrice() and " | mod disabled: the map price is charged" or "")
end

function FuelCostsManager:consoleDebug()
    self.settings.debugMode = not self.settings.debugMode
    FuelLogger.info("Debug mode: %s", tostring(self.settings.debugMode))
end

function FuelCostsManager:consoleTestNotif()
    self.hud:flash("⛽ Refueling...", {0.55, 0.80, 0.95, 1.0}, 2.5)
    self.hud:flash(self:_fillText(50, 60) or "Fuelled 50L")
    FuelLogger.info("Test notifications fired — check screen for flash")
end
