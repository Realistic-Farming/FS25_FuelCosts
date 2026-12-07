-- FC-price-model-vector_test.lua - check 1 in tools/test/model/README.md.
--
-- The Lua generator and month step reproduce the test vector of the reference model
-- (tools/test/model/simulate.py, classes Rng and Model; vector in tools/test/model/test_vector.txt):
-- seed 12345, x = v = 0, no events, no burn-in, the first step is period 1, then 2, 3 ...;
-- Normal movement, Realistic difficulty, seasonal effects and market events on.
--
--!load: tools/test/lua/fc_model_env.lua, src/config/Constants.lua, src/config/SettingsSchema.lua, src/settings/Settings.lua, src/FuelPriceEngine.lua

local DRAWS = { 0.096616528508, 0.833994627387, 0.947702497685, 0.035878594981, 0.011545853229, 0.051155220275 }
local F = {
    1.050384386066, 1.045297675579, 1.050387578290, 1.035363234591, 1.045769481497, 1.042689744220,
    1.065189376663, 1.077003361105, 1.058552827776, 1.025057036719, 1.085276944527, 1.177764743863,
    1.261947980790, 1.240771490398, 1.208727678020, 1.133197189657, 1.069295711070, 1.021729516885,
    1.019591718300, 1.022849963290, 0.968523915285, 0.838566752939, 0.779774916950, 0.716040289804,
}
local TOL = 1e-9

local function newEngine(seed)
    local settings = FuelSettings.new()
    local pe = FuelPriceEngine.new(settings)
    pe:resetModel(seed)
    return pe, settings
end

-- ---- defaults the vector assumes ----------------------------------------------------------
do
    local _, settings = newEngine(1)
    T.eq("default movement is Normal (index 3)", settings.priceVolatility, 3)
    T.eq("default difficulty is Realistic (index 2)", settings.difficulty, 2)
    T.eq("Normal movement weight is 1.0", settings:getMovementWeight(), 1.0)
    T.ok("seasonal effects on by default", settings.seasonalEffects == true)
    T.ok("market events on by default", settings.marketShocks == true)
end

-- ---- the first 6 draws ----------------------------------------------------------------------
do
    local pe = newEngine(12345)
    for i = 1, 6 do
        T.near("draw " .. i, pe:nextUniform(), DRAWS[i], TOL)
    end
end

-- ---- the 24 monthly factors and the state after them ----------------------------------------
do
    local pe = newEngine(12345)
    local worst = 0
    for k = 1, 24 do
        pe:step()
        local f = pe:computeFactor(PERIOD_SEASON[(k - 1) % 12 + 1])
        T.near(string.format("F month %d (period %d)", k, (k - 1) % 12 + 1), f, F[k], TOL)
        worst = math.max(worst, math.abs(f - F[k]))
    end
    T.ok("largest difference over 24 months under 1e-9", worst < TOL, string.format("%.3g", worst))
    T.near("x after 24 steps", pe.x, -0.040591558668, 1e-11)
    T.near("v after 24 steps", pe.v, -0.007725463095, 1e-11)
    T.eq("two events after 24 steps", #pe.events, 2)
    if #pe.events == 2 then
        T.near("event 1 size", pe.events[1].m, 0.2633715001462826, 1e-12)
        T.eq("event 1 build", pe.events[1].b, 3)
        T.eq("event 1 age", pe.events[1].a, 15)
        T.near("event 2 size", pe.events[2].m, -0.24006708883217864, 1e-12)
        T.eq("event 2 build", pe.events[2].b, 4)
        T.eq("event 2 age", pe.events[2].a, 4)
    end
end

-- ---- each step draws exactly 6 numbers, also when no event starts ---------------------------
do
    local pe = newEngine(777)
    local ref = newEngine(777)
    for k = 1, 30 do
        pe:step()
        for _ = 1, 6 do ref:nextUniform() end
        if pe.s ~= ref.s then T.ok("6 draws per step at month " .. k, false, "generator state differs"); break end
        if k == 30 then T.ok("6 draws per step over 30 months", true) end
    end
end

-- ---- the generator is exact: integers below 2^31, never 0 -----------------------------------
do
    local pe = newEngine(2147483646)
    local ok = true
    for _ = 1, 2000 do
        pe:nextUniform()
        if pe.s ~= math.floor(pe.s) or pe.s <= 0 or pe.s >= 2147483647 then ok = false; break end
    end
    T.ok("generator state stays a whole number in 1..2^31-2", ok, tostring(pe.s))
    -- Park-Miller check value: seed 1, after 10,000 draws the state is 1043618065 (Park and Miller 1988).
    local pm = newEngine(1)
    for _ = 1, 10000 do pm:nextUniform() end
    T.eq("Park-Miller check value after 10,000 draws", string.format("%.0f", pm.s), "1043618065")
end

-- ---- shape of an event -----------------------------------------------------------------------
do
    T.near("shape builds linearly (b 4, a 1)", FuelPriceEngine.shape(4, 1), 0.25, 1e-15)
    T.near("shape is 1 at the peak (b 3, a 3)", FuelPriceEngine.shape(3, 3), 1.0, 1e-15)
    T.near("shape halves in 4 months after the peak", FuelPriceEngine.shape(2, 6), 0.5, 1e-15)
end
