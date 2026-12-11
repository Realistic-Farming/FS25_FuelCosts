-- FC-price-model-persist_test.lua - checks 5 and 7 in tools/test/model/README.md.
--
-- 5: save, load, next month: the price equals the price without save and load, through the
--    own FS25_FuelCosts.xml and through the StateLedger block FuelCosts_Price (schema 2).
-- 7: an old save starts the model fresh and maps the old volatility values.
--
--!load: tools/test/lua/fc_model_env.lua, src/config/Constants.lua, src/config/SettingsSchema.lua, src/settings/Settings.lua, src/settings/SettingsManager.lua, src/FuelPriceEngine.lua, src/FuelHUD.lua, src/ui/FuelSettingsPanel.lua, src/network/NetworkEvents.lua, src/FuelCostsManager.lua, src/integrations/FuelStateLedgerBridge.lua, src/integrations/FuelNetworkSyncBridge.lua, src/integrations/FuelSettingsHubBridge.lua

local function stepTo(mgr, env, period, mono)
    fcSetCalendar(env, period, mono)
    mgr:update(16)
end

-- A StateLedger stub with the real contract: registerModule(id, {serialize, deserialize});
-- parseFile() delivers the saved block (nil on a new save) to deserialize.
local LEDGER = { saved = {} }
local function useLedger(on)
    if not on then g_currentMission.stateLedger = nil; return end
    g_currentMission.stateLedger = {
        registerModule = function(_, id, cb) LEDGER.cb = LEDGER.cb or {}; LEDGER.cb[id] = cb end,
        parseFile = function(_)
            for id, cb in pairs(LEDGER.cb or {}) do cb.deserialize(LEDGER.saved[id]) end
        end,
    }
end
local function ledgerSave()
    for id, cb in pairs(LEDGER.cb or {}) do
        local t = cb.serialize()
        -- the master file stores numbers as %.17g and strings as strings: copy through text
        local copy = {}
        local function cp(src, dst)
            for k, v in pairs(src) do
                if type(v) == "table" then dst[k] = {}; cp(v, dst[k])
                elseif type(v) == "number" then dst[k] = tonumber(string.format("%.17g", v))
                else dst[k] = v end
            end
        end
        cp(t, copy)
        LEDGER.saved[id] = copy
    end
end

-- Play `months` months on a server from period 1, with a fixed seed; returns the manager.
local function play(months, dir, ledger)
    fcServer()
    fcResetFillTypes(1.50, 0.90)
    local env = fcMission(1, 0, { dir = dir })
    useLedger(ledger)
    LEDGER.cb = nil
    local mgr = fcManager()
    fcLoad(mgr)
    mgr.priceEngine:resetModel(777)
    for m = 1, months do stepTo(mgr, env, m % 12 + 1, m) end
    return mgr, env
end

-- ---- check 5, own XML -------------------------------------------------------------------
do
    local a, envA = play(17, "slotA", false)
    a:save(true)
    T.ok("the save wrote FS25_FuelCosts.xml", FILES["slotA/FS25_FuelCosts.xml"] ~= nil)
    local store = FILES["slotA/FS25_FuelCosts.xml"] or {}
    T.eq("modelVersion 2 is saved", tonumber(store["fuelCosts.price.modelVersion"]), 2)
    T.eq("the generator state is saved as a string", type(store["fuelCosts.price.s"]), "string")
    T.ok("baseFuelPrice is no longer saved", store["fuelCosts.settings.baseFuelPrice"] == nil)
    local keyA, priceA = fcStateKey(a.priceEngine), FT_DIESEL.pricePerLiter

    -- reload: a new manager on the same save and calendar
    fcResetFillTypes(1.50, 0.90)
    local envB = fcMission(17 % 12 + 1, 17, { dir = "slotA" })
    useLedger(false)
    local b = fcManager()
    fcLoad(b)
    T.eq("XML: the loaded state equals the saved state", fcStateKey(b.priceEngine), keyA)
    T.eq("XML: the price at load equals the price before the save", FT_DIESEL.pricePerLiter, priceA)
    T.eq("XML: the previous month's price is kept", b.priceEngine.previousPrice, a.priceEngine.previousPrice)

    -- next months: both peers step on the same calendar
    local same = true
    for m = 18, 30 do
        g_currentMission.environment = envA; stepTo(a, envA, m % 12 + 1, m)
        local pa = a.priceEngine.currentPrice
        g_currentMission.environment = envB; stepTo(b, envB, m % 12 + 1, m)
        if b.priceEngine.currentPrice ~= pa then same = false end
    end
    T.ok("XML: the next 13 months equal the path without save and load", same)
end

-- ---- check 5, StateLedger -----------------------------------------------------------------
do
    local a, envA = play(9, "slotL", true)
    ledgerSave()
    T.eq("ledger block schema 2", LEDGER.saved.FuelCosts_Price and LEDGER.saved.FuelCosts_Price.schema, 2)
    T.eq("ledger: the generator state is a string", type(LEDGER.saved.FuelCosts_Price and LEDGER.saved.FuelCosts_Price.s), "string")
    local keyA = fcStateKey(a.priceEngine)
    -- the own XML is absent (removed), so only the ledger can restore the state
    FILES = {}
    fcResetFillTypes(1.50, 0.90)
    local envB = fcMission(9 % 12 + 1, 9, { dir = "slotL" })
    useLedger(true)
    LEDGER.cb = nil
    local b = fcManager()
    fcLoad(b)
    T.eq("ledger: the loaded state equals the saved state", fcStateKey(b.priceEngine), keyA)
    T.eq("ledger: the price at load equals the price before the save", FT_DIESEL.pricePerLiter, a.priceEngine.currentPrice)
    local same = true
    for m = 10, 20 do
        g_currentMission.environment = envA; stepTo(a, envA, m % 12 + 1, m)
        local pa = a.priceEngine.currentPrice
        g_currentMission.environment = envB; stepTo(b, envB, m % 12 + 1, m)
        if b.priceEngine.currentPrice ~= pa then same = false end
    end
    T.ok("ledger: the next 11 months equal the path without save and load", same)
end

-- ---- check 5: a reload does not give a new draw for the month ------------------------------
do
    local a, envA = play(5, "slotR", false)
    a:save(true)
    stepTo(a, envA, 7, 6)
    local first = a.priceEngine.currentPrice
    for _ = 1, 3 do
        fcResetFillTypes(1.50, 0.90)
        local env = fcMission(6, 5, { dir = "slotR" })
        local b = fcManager()
        fcLoad(b)
        stepTo(b, env, 7, 6)
        T.eq("reload and play the month again: the same price", b.priceEngine.currentPrice, first)
    end
end

-- ---- check 7: an old save --------------------------------------------------------------
local function oldSave(dir, volatility)
    FILES[dir .. "/FS25_FuelCosts.xml"] = {
        ["fuelCosts.settings.enabled"] = true,
        ["fuelCosts.settings.baseFuelPrice"] = 1.20,
        ["fuelCosts.settings.difficulty"] = 2,
        ["fuelCosts.settings.priceVolatility"] = volatility,
        ["fuelCosts.price.currentPrice"] = 2.40,
        ["fuelCosts.price.lastDay"] = 17,
        ["fuelCosts.price.shockActive"] = true,
        ["fuelCosts.price.shockMagnitude"] = 0.30,
        ["fuelCosts.price.shockDaysLeft"] = 4,
    }
end
do
    fcServer()
    fcResetFillTypes(1.50, 0.90)
    FILES = {}
    oldSave("old", 2)
    local env = fcMission(4, 77, { dir = "old" })
    useLedger(true)
    LEDGER.cb = nil
    LEDGER.saved = { FuelCosts_Price = { schema = 1, currentPrice = 2.40, lastDay = 17, shockActive = true, shockMagnitude = 0.3, shockDaysLeft = 4 } }
    local mgr = fcManager()
    fcLoad(mgr)
    local pe = mgr.priceEngine
    T.eq("old save: x = 0", pe.x, 0)
    T.eq("old save: v = 0", pe.v, 0)
    T.eq("old save: no events", #pe.events, 0)
    T.eq("old save: k = 0", pe.k, 0)
    T.eq("old save: the current period is remembered", pe.lastPeriod, 4)
    T.eq("old save: the current monotonic day is remembered", pe.lastMonoDay, 77)
    T.near("old save: baseFuelPrice ignored, DIESEL = 1.50 x summer", FT_DIESEL.pricePerLiter, 1.50, 1e-12)
    T.ok("old save: the old 2.40 is not used", math.abs(pe.currentPrice - 2.40) > 0.1)
    T.eq("old save: priceVolatility 2 becomes 3 (Normal)", mgr.settings.priceVolatility, 3)
    local n = 0
    for _, l in ipairs(FuelLogger.lines) do if string.find(l, "old FuelCosts save", 1, true) then n = n + 1 end end
    T.eq("old save: one log line", n, 1)
    mgr:update(16)
    T.eq("old save: the first update takes no step", pe.k, 0)
    fcSetCalendar(env, 5, 78); mgr:update(16)
    T.eq("old save: the next period steps once", pe.k, 1)
end
do
    local function volAfter(v)
        fcServer(); fcResetFillTypes(1.50, 0.90); FILES = {}
        oldSave("old" .. v, v)
        fcMission(4, 77, { dir = "old" .. v })
        useLedger(false)
        local mgr = fcManager()
        fcLoad(mgr)
        return mgr.settings.priceVolatility
    end
    T.eq("old save: priceVolatility 1 (None) stays 1", volAfter(1), 1)
    T.eq("old save: priceVolatility 3 becomes 3", volAfter(3), 3)
    T.eq("old save: priceVolatility 4 becomes 3", volAfter(4), 3)
end
do
    -- a version-2 save keeps the player's movement choice: Low stays Low
    local a = play(3, "slotV", false)
    a.settings.priceVolatility = 2
    a:save(true)
    fcResetFillTypes(1.50, 0.90)
    fcMission(4, 3, { dir = "slotV" })
    local b = fcManager()
    fcLoad(b)
    T.eq("version-2 save: priceVolatility 2 (Low) stays 2", b.settings.priceVolatility, 2)
    local n = 0
    for _, l in ipairs(FuelLogger.lines) do if string.find(l, "old FuelCosts save", 1, true) then n = n + 1 end end
    T.eq("version-2 save: no migration log line", n, 0)
end
do
    -- a version-2 file whose state is not readable: fresh start, no migration, one warning
    fcServer(); fcResetFillTypes(1.50, 0.90); FILES = {}
    FILES["broken/FS25_FuelCosts.xml"] = {
        ["fuelCosts.settings.priceVolatility"] = 2,
        ["fuelCosts.price.modelVersion"] = 2,
        ["fuelCosts.price.s"] = "not a number",
        ["fuelCosts.price.x"] = "0.1", ["fuelCosts.price.v"] = "0",
        ["fuelCosts.price.lastPeriod"] = 3, ["fuelCosts.price.lastMonoDay"] = 30, ["fuelCosts.price.k"] = 9,
    }
    fcMission(4, 40, { dir = "broken" })
    useLedger(false)
    local mgr = fcManager()
    fcLoad(mgr)
    T.eq("broken v2 state: fresh start (k = 0)", mgr.priceEngine.k, 0)
    T.eq("broken v2 state: x = 0", mgr.priceEngine.x, 0)
    T.eq("broken v2 state: the player's Low stays Low", mgr.settings.priceVolatility, 2)
    local warn = 0
    for _, l in ipairs(FuelLogger.lines) do if string.find(l, "WARN", 1, true) and string.find(l, "not readable", 1, true) then warn = warn + 1 end end
    T.eq("broken v2 state: one warning", warn, 1)
end
do
    -- a state saved before the calendar was read: the first poll after load takes no step
    fcServer(); fcResetFillTypes(1.50, 0.90); FILES = {}
    local env = fcMission(3, 30, { dir = "nocal" })
    useLedger(false)
    local a = fcManager()
    fcLoad(a)
    a.priceEngine.lastPeriod, a.priceEngine.lastMonoDay = nil, nil
    a:save(true)
    T.ok("no calendar: lastPeriod is not written as 0", FILES["nocal/FS25_FuelCosts.xml"]["fuelCosts.price.lastPeriod"] == nil)
    fcSetCalendar(env, 9, 90)
    local b = fcManager()
    fcLoad(b)
    T.eq("no calendar: the saved state still loads (k kept)", b.priceEngine.s, a.priceEngine.s)
    b:update(16)
    T.eq("no calendar: the first poll after load takes no step", b.priceEngine.k, 0)
    fcSetCalendar(env, 10, 91); b:update(16)
    T.eq("no calendar: the next period steps once", b.priceEngine.k, 1)
end
do
    -- a new save (no file): fresh start, no migration line, the seed is drawn once
    fcServer(); fcResetFillTypes(1.50, 0.90); FILES = {}
    fcMission(1, 0, { dir = "new" })
    useLedger(false)
    local calls = 0
    local orig = math.random
    math.random = function(...) calls = calls + 1; return orig(...) end
    local mgr = fcManager()
    fcLoad(mgr)
    math.random = orig
    T.eq("new save: math.random called once (the seed)", calls, 1)
    T.ok("new save: seed in 1..2^31-2", mgr.priceEngine.s >= 1 and mgr.priceEngine.s <= 2147483646)
    T.eq("new save: priceVolatility default 3", mgr.settings.priceVolatility, 3)
end

-- ---- review finding: a settings-panel save keeps the state of the last game save ---------------
do
    local a, envA = play(3, "slotP", false)
    a:save(true)                                   -- the game save at month 3
    local keyAtSave, priceAtSave = fcStateKey(a.priceEngine), a.priceEngine.currentPrice
    for m = 4, 6 do stepTo(a, envA, m % 12 + 1, m) end
    a.settingsPanel:requestChange("hudPosition", 2) -- writes FS25_FuelCosts.xml now
    a.settingsPanel:requestChange("difficulty", 2)
    T.ok("the panel wrote the file", FILES["slotP/FS25_FuelCosts.xml"] ~= nil)
    -- quit without a game save; the career reloads at month 3
    fcResetFillTypes(1.50, 0.90)
    local env = fcMission(3 % 12 + 1, 3, { dir = "slotP" })
    local b = fcManager()
    fcLoad(b)
    T.eq("panel save: the reload has the state of the game save", fcStateKey(b.priceEngine), keyAtSave)
    T.eq("panel save: the reload has the price of the game save", b.priceEngine.currentPrice, priceAtSave)
    T.eq("panel save: the setting itself was saved", b.settings.hudPosition, 2)
    stepTo(b, env, 5, 4)
    T.eq("panel save: month 4 is stepped once, not again", b.priceEngine.k, 4)
end

-- ---- review finding: a damaged state is not loaded -----------------------------------------------
do
    local function tryState(field, value)
        local pe = FuelPriceEngine.new(FuelSettings.new())
        pe:resetModel(5)
        local st = pe:getState()
        st.lastPeriod, st.lastMonoDay = 1, 1
        st.events = { { m = 0.2, b = 3, a = 2 } }
        if field == "x" or field == "v" then st[field] = value else st.events[1][field] = value end
        local ok = pe:setState(st)
        return ok, #pe.events
    end
    T.eq("x = nan is rejected", (tryState("x", 0 / 0)), false)
    T.eq("x = inf is rejected", (tryState("x", math.huge)), false)
    T.eq("v = -inf is rejected", (tryState("v", -math.huge)), false)
    local ok, n = tryState("a", 0)
    T.ok("an event with age 0 is dropped", ok and n == 0)
    ok, n = tryState("a", -1)
    T.ok("an event with age -1 is dropped", ok and n == 0)
    ok, n = tryState("b", 2.5)
    T.ok("an event with build 2.5 is dropped", ok and n == 0)
    ok, n = tryState("m", 0 / 0)
    T.ok("an event with size nan is dropped", ok and n == 0)
    ok, n = tryState("m", 0.2)
    T.ok("a sound event is kept", ok and n == 1)
    -- an events list with an entry that is not a table (a damaged StateLedger block)
    local pe = FuelPriceEngine.new(FuelSettings.new())
    pe:resetModel(5)
    local st = pe:getState()
    st.events = { 5, true, { m = 0.2, b = 3, a = 2 } }
    local okCall, okSet = pcall(pe.setState, pe, st)
    T.ok("events entries that are not tables: no Lua error, the sound event is kept",
        okCall and okSet == true and #pe.events == 1, tostring(okSet))
end
do
    local function load(over)
        local pe = FuelPriceEngine.new(FuelSettings.new())
        pe:resetModel(5)
        local st = pe:getState()
        st.lastPeriod, st.lastMonoDay, st.previousPrice = 4, 40, 1.6
        for key, val in pairs(over) do st[key] = val end
        return pe:setState(st), pe
    end
    T.eq("k = nan is rejected", (load({ k = 0 / 0 })), false)
    T.eq("k = 2.5 is rejected", (load({ k = 2.5 })), false)
    T.eq("k = -1 is rejected", (load({ k = -1 })), false)
    local ok, pe = load({ previousPrice = "nan" })
    T.ok("previousPrice nan loads as nil", ok and pe.previousPrice == nil)
    ok, pe = load({ lastPeriod = 6.5 })
    T.ok("lastPeriod 6.5 counts as calendar not read", ok and pe.lastPeriod == nil and pe.lastMonoDay == nil)
    ok, pe = load({ lastPeriod = 13 })
    T.ok("lastPeriod 13 counts as calendar not read", ok and pe.lastPeriod == nil)
    ok, pe = load({})
    T.ok("a sound state keeps its calendar and last price", ok and pe.lastPeriod == 4 and pe.lastMonoDay == 40 and pe.previousPrice == 1.6)
end
