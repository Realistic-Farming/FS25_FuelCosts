-- FC-price-model-calendar_test.lua - checks 3, 4, 8 and 18 in tools/test/model/README.md.
--
-- Everything is driven through FuelCostsManager:update with a stub environment, the way
-- FSBaseMission.update drives it in game. Map prices DIESEL 1.50 and DEF 0.90 (base game).
--
--!load: tools/test/lua/fc_model_env.lua, src/config/Constants.lua, src/config/SettingsSchema.lua, src/settings/Settings.lua, src/settings/SettingsManager.lua, src/FuelPriceEngine.lua, src/FuelHUD.lua, src/ui/FuelSettingsPanel.lua, src/network/NetworkEvents.lua, src/FuelCostsManager.lua, src/integrations/FuelStateLedgerBridge.lua, src/integrations/FuelNetworkSyncBridge.lua, src/integrations/FuelSettingsHubBridge.lua

local SEED = 4242

-- A server manager on a new save at (period, mono), with a known generator seed.
local function newServer(period, mono, opts)
    fcServer()
    fcResetFillTypes(1.50, 0.90)
    local env = fcMission(period, mono, opts)
    FILES = {}
    local mgr = fcManager()
    fcLoad(mgr)
    mgr.priceEngine:resetModel(SEED)
    return mgr, env
end

-- ---- check 8: a new save writes the map price x season at load -------------------------
do
    local want = { [1] = 1.545, [4] = 1.50, [7] = 1.53, [10] = 1.425 }
    for _, p in ipairs({ 1, 4, 7, 10 }) do
        local mgr = newServer(p, 100)
        T.near(string.format("new save in period %d: DIESEL at load = 1.50 x season", p), FT_DIESEL.pricePerLiter, want[p], 1e-12)
        T.near(string.format("new save in period %d: DEF follows by ratio", p), FT_DEF.pricePerLiter, 0.90 * want[p] / 1.50, 1e-12)
        T.eq(string.format("new save in period %d: no month step at load", p), mgr.priceEngine.k, 0)
    end
    local mgr = newServer(1, 100)
    T.ok("the default 1.20 is not used as normal", math.abs(mgr.priceEngine:getNormalPrice() - 1.50) < 1e-12,
        tostring(mgr.priceEngine:getNormalPrice()))
    -- difficulty scales the normal price: Hardcore 1.5 x 1.50 x spring
    mgr.settings.difficulty = 3
    mgr:onPriceSettingChanged()
    T.near("Hardcore: 1.50 x 1.5 x 1.03", FT_DIESEL.pricePerLiter, 1.50 * 1.5 * 1.03, 1e-12)
end

-- Drive one game day per update call at `dpp` days per month; return the DIESEL price of each
-- absolute month (keyed from 0) as it stands on the last day of that month.
local function driveDays(dpp, years, skipAt)
    local mgr, env = newServer(1, 0, { dpp = dpp })
    local prices = {}
    local day, total = 0, years * 12 * dpp
    while day < total do
        fcSetCalendar(env, math.floor(day / dpp) % 12 + 1, day)
        mgr:update(16)
        prices[math.floor(day / dpp)] = FT_DIESEL.pricePerLiter
        day = day + 1
        if skipAt ~= nil and day == skipAt then day = day + 3 * dpp end
    end
    return prices, mgr
end

-- ---- check 3: the same monthly prices at 1, 3, 15 and 28 days per month -----------------
do
    local ref = driveDays(1, 5)
    for _, dpp in ipairs({ 3, 15, 28 }) do
        local p = driveDays(dpp, 5)
        local same, firstDiff = true, nil
        for m = 0, 59 do
            if p[m] ~= ref[m] then same = false; firstDiff = m; break end
        end
        T.ok(string.format("dpp %d gives the same 60 monthly prices as dpp 1", dpp), same,
            firstDiff and string.format("month %d: %s against %s", firstDiff, tostring(p[firstDiff]), tostring(ref[firstDiff])))
    end
    -- and those prices are the reference model's: month m = 1.50 x F after m steps
    local pe = FuelPriceEngine.new(FuelSettings.new())
    pe:resetModel(SEED)
    local ok = math.abs(ref[0] - 1.50 * pe:computeFactor(PERIOD_SEASON[1])) < 1e-12
    for m = 1, 59 do
        pe:step()
        if math.abs(ref[m] - 1.50 * pe:computeFactor(PERIOD_SEASON[m % 12 + 1])) > 1e-12 then ok = false end
    end
    T.ok("the update-driven prices equal 1.50 x the engine's monthly factor", ok)
    local varied = false
    for m = 1, 59 do if ref[m] ~= ref[m - 1] then varied = true end end
    T.ok("the price moves from month to month", varied)
end

-- ---- check 4: the month rule ------------------------------------------------------------
do
    -- a jump of 3 periods in one frame steps 3 times; the prices after it equal the path without it
    local ref = driveDays(10, 2)
    local skipped, mgr = driveDays(10, 2, 25)
    local same = true
    for m = 6, 23 do if skipped[m] ~= ref[m] then same = false end end
    T.ok("after a 3-month jump in one frame the prices equal the path without it", same)
    T.eq("months 3 and 4 were never shown (the jump crossed them)", (skipped[3] == nil and skipped[4] == nil), true)
    T.eq("the month counter counts every month crossed", mgr.priceEngine.k, 23)

    local m2, env2 = newServer(2, 10)
    fcSetCalendar(env2, 5, 13)
    m2:update(16)
    T.eq("3 months in one frame: 3 steps", m2.priceEngine.k, 3)
end
do
    -- 12 to 1 steps once, also when the year number changes in a later frame
    local mgr, env = newServer(12, 100, { year = 1 })
    fcSetCalendar(env, 1, 101, 1); mgr:update(16)
    T.eq("12 to 1: one step", mgr.priceEngine.k, 1)
    fcSetCalendar(env, 1, 101, 2); mgr:update(16)
    T.eq("year number changes in a later frame: no step", mgr.priceEngine.k, 1)
    fcSetCalendar(env, 1, 102, 2); mgr:update(16)
    T.eq("next day in the same month: no step", mgr.priceEngine.k, 1)
    -- year number changes in an earlier frame than the period (any order works)
    local m3, e3 = newServer(12, 100, { year = 1 })
    fcSetCalendar(e3, 12, 100, 2); m3:update(16)
    T.eq("year first: no step", m3.priceEngine.k, 0)
    fcSetCalendar(e3, 1, 101, 2); m3:update(16)
    T.eq("then the period: one step", m3.priceEngine.k, 1)
end
do
    -- a monotonic day that goes back gives 0 steps and resyncs
    local mgr, env = newServer(5, 50)
    local before = fcStateKey(mgr.priceEngine)
    fcSetCalendar(env, 4, 40); mgr:update(16)
    T.eq("time set back: 0 steps", mgr.priceEngine.k, 0)
    T.eq("time set back: state unchanged", fcStateKey(mgr.priceEngine), before)
    T.eq("time set back: resynced to the new period", mgr.priceEngine.lastPeriod, 4)
    fcSetCalendar(env, 5, 41); mgr:update(16)
    T.eq("then the next period: 1 step", mgr.priceEngine.k, 1)
    -- the period goes back but the monotonic day does not (12 months minus one): n = 11
    local m4, e4 = newServer(5, 50)
    fcSetCalendar(e4, 4, 50 + 11); m4:update(16)
    T.eq("11 months forward in one frame: 11 steps", m4.priceEngine.k, 11)
end
do
    -- the first update after init gives 0 steps, and many updates in one month give 0 steps
    local mgr = newServer(6, 10)
    for _ = 1, 50 do mgr:update(16) end
    T.eq("first updates after init: 0 steps", mgr.priceEngine.k, 0)
end

-- ---- season change recomputes the price at once ---------------------------------------------
do
    local mgr, env = newServer(3, 30)
    local pe = mgr.priceEngine
    -- the season changes in the same frame as the period (in-game probe, FS25 1.25.1.0); here a map whose
    -- season changes without a period change must still reprice
    env.currentSeason = Season.WINTER
    mgr:update(16)
    T.near("season change alone reprices: 1.50 x F(winter)", FT_DIESEL.pricePerLiter, 1.50 * pe:computeFactor(Season.WINTER), 1e-12)
    T.eq("season change alone takes no month step", pe.k, 0)
end

-- ---- check 18: disabled for 13 game months -----------------------------------------------
do
    local mgr, env = newServer(1, 0)
    local twin, twinEnv = newServer(1, 0)
    g_FuelCostsManager = mgr
    mgr.settingsPanel:requestChange("enabled", false)
    T.near("disabled: DIESEL back to the map price at once", FT_DIESEL.pricePerLiter, 1.50, 1e-12)
    local allMap = true
    for d = 1, 13 do
        -- the twin runs enabled on the same seed and calendar
        fcSetCalendar(twinEnv, d % 12 + 1, d)
        g_FuelCostsManager = twin
        twin:update(16)
        fcSetCalendar(env, d % 12 + 1, d)
        g_FuelCostsManager = mgr
        mgr:update(16)
        if math.abs(FT_DIESEL.pricePerLiter - 1.50) > 1e-12 or math.abs(FT_DEF.pricePerLiter - 0.90) > 1e-12 then allMap = false end
    end
    T.eq("disabled for 13 months: the state stepped 13 times", mgr.priceEngine.k, 13)
    T.ok("disabled: the map prices stay written every month", allMap)
    T.eq("disabled: the market moved like the enabled twin", fcStateKey(mgr.priceEngine), fcStateKey(twin.priceEngine))
    mgr.settingsPanel:requestChange("enabled", true)
    local want = 1.50 * mgr.priceEngine:computeFactor(PERIOD_SEASON[13 % 12 + 1])
    T.near("enabled again: the model price of this month is written", FT_DIESEL.pricePerLiter, want, 1e-12)
    T.near("enabled again: equal to the twin that never stopped", FT_DIESEL.pricePerLiter, twin.priceEngine.currentPrice, 1e-12)
    T.ok("enabled again: not the map price", math.abs(FT_DIESEL.pricePerLiter - 1.50) > 1e-6)
end

-- ---- review finding: while disabled, the server's own displays show the charged map price -------
do
    local mgr = newServer(8, 40)
    local pe = mgr.priceEngine
    pe.events = { { m = 0.30, b = 2, a = 2 } }
    mgr:onPriceSettingChanged()
    T.ok("enabled: the display shows the model price", math.abs(pe:getDisplayPrice() - 1.50) > 0.1)
    mgr.settingsPanel:requestChange("enabled", false)
    T.near("disabled: the display price is the map price", pe:getDisplayPrice(), 1.50, 1e-9)
    T.eq("disabled: F shown is 1", pe:getShownFactor(), 1.0)
    T.eq("disabled: status normal", pe:getPriceStatus(), "normal")
    T.eq("disabled: trend stable", pe:getTrend(), "stable")
    mgr.settingsPanel:requestChange("enabled", true)
    T.ok("enabled again: the model price is shown", math.abs(pe:getDisplayPrice() - pe.currentPrice) < 1e-4 and pe:getPriceStatus() == "expensive")
end
