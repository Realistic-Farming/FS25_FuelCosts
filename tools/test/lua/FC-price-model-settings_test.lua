-- FC-price-model-settings_test.lua - checks 6, 16 (settings part) and 17 in
-- tools/test/model/README.md.
--
-- 6:  a setting change draws no numbers and does not change x, v, events or s; changing it back
--     gives the same price. Through the F5 panel (requestChange, reset_all) and SettingsHub.
-- 16: no setting is added (baseFuelPrice is the only one removed).
-- 17: on a client a price setting change does not change DIESEL or the model state, and
--     advanceMonths and recompute are never called on a client.
--
--!load: tools/test/lua/fc_model_env.lua, src/config/Constants.lua, src/config/SettingsSchema.lua, src/settings/Settings.lua, src/settings/SettingsManager.lua, src/FuelPriceEngine.lua, src/FuelHUD.lua, src/ui/FuelSettingsPanel.lua, src/network/NetworkEvents.lua, src/FuelCostsManager.lua, src/integrations/FuelStateLedgerBridge.lua, src/integrations/FuelNetworkSyncBridge.lua, src/integrations/FuelSettingsHubBridge.lua

-- A server in the middle of a market event, so every price setting has a visible effect.
local function server()
    fcServer()
    fcResetFillTypes(1.50, 0.90)
    FILES = {}
    local env = fcMission(8, 40, { dir = "s" })
    g_currentMission.settingsHub = {
        registerModule = function(_, _, payload) HUB = payload end,
    }
    local mgr = fcManager()
    fcLoad(mgr)
    FuelSettingsHubBridge.register(mgr)
    local pe = mgr.priceEngine
    pe:resetModel(99)
    pe.x, pe.v = 0.08, 0.01
    pe.events = { { m = 0.25, b = 3, a = 2 } }
    mgr:onPriceSettingChanged()
    return mgr, env
end

-- ---- check 16: the schema lost baseFuelPrice and gained nothing --------------------------
do
    local ids = {}
    for _, def in ipairs(FuelSettingsSchema.definitions) do ids[#ids + 1] = def.id end
    T.eq("settings schema", table.concat(ids, ","),
        "enabled,difficulty,priceVolatility,seasonalEffects,marketShocks,showNotifications,hudEnabled,hudPosition,debugMode")
end

local CHANGES = {
    { "difficulty", 3, 2 },
    { "difficulty", 1, 2 },
    { "priceVolatility", 4, 3 },
    { "priceVolatility", 1, 3 },
    { "seasonalEffects", false, true },
    { "marketShocks", false, true },
    { "enabled", false, true },
}

local function checkPath(label, apply)
    local mgr = server()
    local pe = mgr.priceEngine
    for _, c in ipairs(CHANGES) do
        local id, to, back = c[1], c[2], c[3]
        local key0, price0 = fcStateKey(pe), FT_DIESEL.pricePerLiter
        local rnd = math.random
        local draws = 0
        math.random = function(...) draws = draws + 1; return rnd(...) end
        apply(mgr, id, to)
        local moved = FT_DIESEL.pricePerLiter
        apply(mgr, id, back)
        math.random = rnd
        T.eq(string.format("%s %s=%s: state unchanged", label, id, tostring(to)), fcStateKey(pe), key0)
        T.eq(string.format("%s %s=%s: no draws", label, id, tostring(to)), draws, 0)
        T.ok(string.format("%s %s=%s: the price changed at once", label, id, tostring(to)), moved ~= price0,
            string.format("%.6f", moved))
        T.eq(string.format("%s %s back: the same price", label, id), FT_DIESEL.pricePerLiter, price0)
    end
end

-- ---- check 6 through the F5 panel ---------------------------------------------------------
checkPath("panel", function(mgr, id, v) mgr.settingsPanel:requestChange(id, v) end)

-- ---- check 6 through SettingsHub ------------------------------------------------------------
checkPath("SettingsHub", function(_, id, v) HUB.onChange(id, v, 1) end)
do
    server()
    local listed = {}
    for _, d in ipairs(HUB.adminSettings) do listed[d.id] = true end
    T.ok("SettingsHub no longer lists baseFuelPrice", listed.baseFuelPrice == nil)
end

-- ---- each price setting has its effect --------------------------------------------------------
do
    local mgr = server()
    local pe = mgr.priceEngine
    local F = pe:computeFactor(Season.AUTUMN)
    T.near("Realistic: 1.50 x F", FT_DIESEL.pricePerLiter, 1.50 * F, 1e-12)
    mgr.settingsPanel:requestChange("difficulty", 1)
    T.near("Simple: 0.60 x 1.50 x F", FT_DIESEL.pricePerLiter, 0.60 * 1.50 * F, 1e-12)
    mgr.settingsPanel:requestChange("difficulty", 2)
    mgr.settingsPanel:requestChange("priceVolatility", 1)
    T.near("movement None: season only (autumn 1.02)", FT_DIESEL.pricePerLiter, 1.50 * 1.02, 1e-12)
    mgr.settingsPanel:requestChange("priceVolatility", 3)
    mgr.settingsPanel:requestChange("marketShocks", false)
    T.near("events off: exp(x) x season", FT_DIESEL.pricePerLiter, 1.50 * math.exp(0.08) * 1.02, 1e-12)
    mgr.settingsPanel:requestChange("seasonalEffects", false)
    T.near("events and season off: exp(x)", FT_DIESEL.pricePerLiter, 1.50 * math.exp(0.08), 1e-12)
    mgr.settingsPanel:requestChange("marketShocks", true)
    mgr.settingsPanel:requestChange("seasonalEffects", true)
    -- reset to defaults goes through the same path
    mgr.settingsPanel:requestChange("difficulty", 3)
    local key0 = fcStateKey(pe)
    mgr.settingsPanel:handleClick("reset_all", nil)
    T.near("reset to defaults reprices at once", FT_DIESEL.pricePerLiter, 1.50 * F, 1e-12)
    T.eq("reset to defaults: state unchanged", fcStateKey(pe), key0)
    -- the removed controls
    T.ok("no debugForceTick", FuelCostsManager.debugForceTick == nil)
    T.ok("no FuelCostsSetPrice console handler", FuelCostsManager.consoleSetPrice == nil)
    local before = fcStateKey(pe)
    mgr.settingsPanel:handleClick("force_tick", nil)
    T.eq("a stale force_tick click does nothing", fcStateKey(pe), before)
end

-- ---- the trend shows the market, not a setting change ------------------------------------------
do
    local mgr = server()
    local pe = mgr.priceEngine
    pe.previousPrice = pe.currentPrice / 1.04   -- last month 4% lower: trend up
    local ratio0 = pe.currentPrice / pe.previousPrice
    T.eq("trend before the change", pe:getTrend(), "up")
    -- difficulty scales the normal price only: last month scales with it, the trend stays
    for _, d in ipairs({ 3, 1, 2 }) do
        mgr.settingsPanel:requestChange("difficulty", d)
        T.near("difficulty=" .. d .. ": this month against last month keeps its ratio",
            pe.currentPrice / pe.previousPrice, ratio0, 1e-12)
        T.eq("difficulty=" .. d .. ": trend still up", pe:getTrend(), "up")
    end
    -- the copy that a panel save writes (a game save of an earlier month) drops last month's price
    local saved = mgr._savedPriceState
    saved.previousPrice, saved.currentPrice = 1.40, 1.45
    mgr.settingsPanel:requestChange("difficulty", 3)
    T.ok("difficulty: the panel-save copy drops last month's price (loads stable), keeps its reader price",
        saved.previousPrice == nil and saved.currentPrice == 1.45)
    mgr.settingsPanel:requestChange("difficulty", 2)
    -- any other price setting changes F: the trend is stable until the next month
    for _, c in ipairs({ { "priceVolatility", 1 }, { "marketShocks", false }, { "seasonalEffects", false } }) do
        mgr.settingsPanel:requestChange(c[1], c[2])
        T.eq(string.format("%s=%s: trend stable after the change", c[1], tostring(c[2])), pe:getTrend(), "stable")
        T.eq(string.format("%s=%s: the panel-save copy has no last price (loads stable)", c[1], tostring(c[2])),
            mgr._savedPriceState.previousPrice, nil)
    end
    -- the mod off and on again does not change F: the trend is kept
    mgr.settingsPanel:requestChange("priceVolatility", 3)
    mgr.settingsPanel:requestChange("marketShocks", true)
    mgr.settingsPanel:requestChange("seasonalEffects", true)
    pe.previousPrice = pe.currentPrice / 1.04
    mgr.settingsPanel:requestChange("enabled", false)
    mgr.settingsPanel:requestChange("enabled", true)
    T.eq("enabled off and on: trend still up", pe:getTrend(), "up")
end

-- ---- check 17: a client never computes -------------------------------------------------
do
    fcClient()
    fcResetFillTypes(1.50, 0.90)
    FILES = {}
    local env = fcMission(8, 40, { dir = nil, mp = true })
    g_currentMission.missionInfo.savegameDirectory = nil
    -- a non-host admin (master user) on a dedicated server: the panel lets the change through
    g_currentMission.playerUserId = 7
    g_currentMission.userManager = { getUserByUserId = function(_, id)
        return { getIsMasterUser = function() return id == 7 end } end }
    local mgr = fcManager()
    local pe = mgr.priceEngine
    local calls = fcSpy(pe, { "advanceMonths", "recompute", "step", "resetModel" })
    fcLoad(mgr)
    T.near("client at load: DIESEL untouched (no synced price yet)", FT_DIESEL.pricePerLiter, 1.50, 1e-12)
    -- the server's sync arrives
    mgr:onPriceSync(1.71, 1.14, 1.66, 5)
    T.near("client: the synced price is written for display", FT_DIESEL.pricePerLiter, 1.71, 1e-12)
    local key0 = fcStateKey(pe)
    T.ok("client: the panel sees an admin", mgr.settingsPanel:isAdmin())
    local difficultyBefore = mgr.settings.difficulty
    for _, c in ipairs(CHANGES) do mgr.settingsPanel:requestChange(c[1], c[2]) end
    -- A client's panel only asks: its own copy changes after the server answers (#34).
    T.eq("client: the panel alone does not change the client's settings copy", mgr.settings.difficulty, difficultyBefore)
    -- The server's answers arrive (the setting events, in the order asked). "enabled" is left
    -- out: its answer also restores the map prices, which the FC-34 bar covers.
    for _, c in ipairs(CHANGES) do
        if c[1] ~= "enabled" then
            local answer = FuelSettingSyncEvent.new(c[1], c[2])
            answer.valueStr = tostring(c[2])
            answer:run(nil)
        end
    end
    T.eq("client: after the server's answers the client's own copy has the change (last difficulty change: 1)", mgr.settings.difficulty, 1)
    T.near("client: price settings change nothing in DIESEL", FT_DIESEL.pricePerLiter, 1.71, 1e-12)
    T.eq("client: price settings change no model state", fcStateKey(pe), key0)
    for d = 41, 80 do fcSetCalendar(env, (d % 12) + 1, d); mgr:update(16) end
    T.near("client: months pass, DIESEL stays the synced price", FT_DIESEL.pricePerLiter, 1.71, 1e-12)
    T.eq("client: advanceMonths never called", calls.advanceMonths, 0)
    T.eq("client: recompute never called", calls.recompute, 0)
    T.eq("client: step never called", calls.step, 0)
    T.eq("client: no seed drawn", calls.resetModel, 0)
    T.eq("client: no month counted", pe.k, 5)
end
