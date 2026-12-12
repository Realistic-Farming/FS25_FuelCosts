-- FC-price-model-stats_test.lua - checks 2 and 9 in tools/test/model/README.md.
--
-- 3,000 simulated game years through the mod's own FuelPriceEngine (seed 12345, 120 months of
-- burn-in, period 1 first). Each "Model" row of the targets table in tools/test/model/README.md must be inside its
-- target. The statistics are a port of tools/test/model/simulate.py and stats_common.py; the
-- reference values from simulate.py (3000 years, seed 12345) are in the comments.
--
--!load: tools/test/lua/fc_model_env.lua, src/config/Constants.lua, src/config/SettingsSchema.lua, src/settings/Settings.lua, src/FuelPriceEngine.lua

local YEARS, SEED, BURN = 3000, 12345, 120
local TANK_FEE = 1.10

local function pct(xs, q)
    local ys = {}
    for i = 1, #xs do ys[i] = xs[i] end
    table.sort(ys)
    if #ys == 0 then return 0 / 0 end
    local k = (#ys - 1) * q / 100
    local f = math.floor(k)
    local c = math.min(f + 1, #ys - 1)
    return ys[f + 1] + (ys[c + 1] - ys[f + 1]) * (k - f)
end
local function mean(xs) local s = 0; for i = 1, #xs do s = s + xs[i] end; return s / #xs end
local function acf(xs, lag)
    local n, m = #xs, mean(xs)
    local v, c = 0, 0
    for i = 1, n do v = v + (xs[i] - m) ^ 2 end
    for i = 1, n - lag do c = c + (xs[i] - m) * (xs[i + lag] - m) end
    return c / v
end

-- One run. opts: movement index (1..4), season on, events on. Returns the factor series,
-- the period of each month, the events after each step, and the months on the safety bound.
local function run(opts)
    opts = opts or {}
    local settings = FuelSettings.new()
    settings.priceVolatility = opts.movement or 3
    settings.seasonalEffects = opts.season ~= false
    settings.marketShocks = opts.events ~= false
    local pe = FuelPriceEngine.new(settings)
    pe:resetModel(SEED)
    for _ = 1, BURN do pe:step() end
    local lvl, per, evs, clamps = {}, {}, {}, 0
    for k = 0, YEARS * 12 - 1 do
        pe:step()
        local p = k % 12 + 1
        lvl[#lvl + 1] = pe:computeFactor(PERIOD_SEASON[p])
        if pe.clamped then clamps = clamps + 1 end
        per[#per + 1] = p
        local snap = {}
        for i, e in ipairs(pe.events) do snap[i] = { e.m, e.b, e.a } end
        evs[#evs + 1] = snap
    end
    return lvl, per, evs, clamps
end

local lvl, per, evs, clamps = run()
local N = #lvl
local lp = {}
for i = 1, N do lp[i] = math.log(lvl[i]) end
local ch = {}
for i = 2, N do ch[#ch + 1] = lp[i] - lp[i - 1] end

local function sdOf(changes)
    local m = mean(changes)
    local s = 0
    for i = 1, #changes do s = s + (changes[i] - m) ^ 2 end
    return math.sqrt(s / (#changes - 1))
end
local function between(name, value, lo, hi, unit)
    T.ok(string.format("%s: %.4g%s in [%g, %g]", name, value, unit or "", lo, hi), value >= lo and value <= hi,
        string.format("%.6g outside [%g, %g]", value, lo, hi))
end

-- ---- monthly change, season off: sd 4.5 to 6.0%, median absolute 2.0 to 3.5% (ref 5.77, 3.25)
do
    local l3 = run({ season = false })
    local c3, a3 = {}, {}
    for i = 2, #l3 do
        local d = math.log(l3[i] / l3[i - 1])
        c3[#c3 + 1] = d; a3[#a3 + 1] = math.abs(d)
    end
    local s = 0
    for i = 1, #c3 do s = s + c3[i] * c3[i] end
    between("monthly change sd, season off", 100 * math.sqrt(s / #c3), 4.5, 6.0, "%")
    between("monthly change median absolute, season off", 100 * pct(a3, 50), 2.0, 3.5, "%")
end

-- ---- monthly change sd, all parts: at most 7% (ref 6.63) --------------------------------------
between("monthly change sd, all parts", 100 * sdOf(ch), 0, 7.0, "%")

-- ---- lag-1 correlation of monthly changes: 0.30 to 0.50 (ref 0.37) ----------------------------
between("lag-1 correlation of monthly changes", acf(ch, 1), 0.30, 0.50)

-- ---- price over normal p5 0.70 to 0.82, p95 1.25 to 1.45 (ref 0.737, 1.295); mean 0.98 to 1.03
between("price over normal p5", pct(lvl, 5), 0.70, 0.82)
between("price over normal p95", pct(lvl, 95), 1.25, 1.45)
between("mean price over normal", mean(lvl), 0.98, 1.03)

-- ---- half-life of the deviation: 6 to 12 months (ref 9.3) -------------------------------------
do
    local r1 = acf(lp, 1)
    between("half-life of the deviation", math.log(0.5) / math.log(r1), 6, 12, " months")
end

-- ---- events started a year: 0.9 to 1.2 (ref 1.09) ---------------------------------------------
do
    local starts = 0
    for k = 1, N do for _, e in ipairs(evs[k]) do if e[3] == 1 then starts = starts + 1 end end end
    between("events started a year", starts / YEARS, 0.9, 1.2)
end

-- ---- 3-month moves over 15%, at least 6 months apart, a year: 0.8 to 1.4 (ref 1.21) -----------
do
    local thresh, last, moves = math.log(1.15), -1e9, 0
    for i = 4, N do
        if math.abs(lp[i] - lp[i - 3]) >= thresh and i - last >= 6 then last = i; moves = moves + 1 end
    end
    between("3-month moves over 15% a year", moves / YEARS, 0.8, 1.4)
end

-- ---- range inside one game year, median: 25 to 35% (ref 33.4) ---------------------------------
-- simulate.py counts the game year from calendar March = period 1, so blocks start at month 1.
do
    local rngs = {}
    for i = 1, N - 11, 12 do
        local hi, lo = -1e9, 1e9
        for j = i, i + 11 do hi = math.max(hi, lvl[j]); lo = math.min(lo, lvl[j]) end
        rngs[#rngs + 1] = hi / lo - 1
    end
    between("range inside one game year, median", 100 * pct(rngs, 50), 25, 35, "%")
end

-- ---- season means: +3, 0, +2, -5 each within 0.6 (ref +3.1, -0.1, +1.9, -4.9) -------------------
do
    local acc = { {}, {}, {}, {} }
    for i = 7, N - 6 do
        local c12 = 0.5 * lp[i - 6] + 0.5 * lp[i + 6]
        for j = i - 5, i + 5 do c12 = c12 + lp[j] end
        c12 = c12 / 12
        local s = math.floor((per[i] - 1) / 3) + 1
        acc[s][#acc[s] + 1] = lp[i] - c12
    end
    local want = { 3, 0, 2, -5 }
    local names = { "spring", "summer", "autumn", "winter" }
    for s = 1, 4 do
        local m = 100 * mean(acc[s])
        T.ok(string.format("season mean %s %.2f%% within 0.6 of %+d%%", names[s], m, want[s]),
            math.abs(m - want[s]) <= 0.6, string.format("%.3f", m))
    end
end

-- ---- stockpiling ------------------------------------------------------------------------------
local function gain(k)
    local s = 0
    for j = k + 1, k + 12 do s = s + lvl[j] end
    return 1 - TANK_FEE * lvl[k] / (s / 12)
end
do
    -- own tank at the low of a down event of 25% or more: p50 10 to 20% (ref 12.9)
    local gb, ga = {}, {}
    for k = 1, N - 12 do
        for _, e in ipairs(evs[k]) do
            if e[1] < 0 and e[3] == e[2] then
                ga[#ga + 1] = gain(k)
                if e[1] <= -0.25 then gb[#gb + 1] = gain(k) end
            end
        end
    end
    between("own tank at the low of a 25%+ down event, p50 gain", 100 * pct(gb, 50), 10, 20, "%")
    T.ok(string.format("own tank at the low of any down event, p50 gain %.1f%% is positive", 100 * pct(ga, 50)), pct(ga, 50) > 0)
    -- never certain: buy in each month at or under 0.88x; share that loses money 25 to 50% (ref 41.6)
    local n, losing = 0, 0
    for k = 1, N - 12 do
        if lvl[k] <= 0.88 then n = n + 1; if gain(k) < 0 then losing = losing + 1 end end
    end
    between("buy at or under 0.88x: share that loses money", 100 * losing / n, 25, 50, "%")
end

-- ---- yearly bill over vanilla, usage weighted to spring and autumn: p50 0.97 to 1.05 (ref 1.01) --
do
    local W = { 0.10, 0.12, 0.13, 0.08, 0.08, 0.09, 0.12, 0.12, 0.09, 0.03, 0.02, 0.02 }
    local bills = {}
    for y = 0, YEARS - 1 do
        local b = 0
        for p = 1, 12 do b = b + W[p] * lvl[y * 12 + p] end
        bills[#bills + 1] = b
    end
    between("yearly bill over vanilla, p50", pct(bills, 50), 0.97, 1.05)
end

-- ---- check 9: months on the safety bound, under 0.5% at Normal, under 2% at High ------------
between("months on the safety bound, Normal", 100 * clamps / N, 0, 0.4999, "%")
do
    local l4, _, _, c4 = run({ movement = 4 })
    between("months on the safety bound, High", 100 * c4 / #l4, 0, 1.9999, "%")
    local lo, hi = 1e9, -1e9
    for i = 1, #l4 do lo = math.min(lo, l4[i]); hi = math.max(hi, l4[i]) end
    T.ok(string.format("High never leaves the bound 0.60 to 1.80 (%.3f to %.3f)", lo, hi), lo >= 0.60 and hi <= 1.80)
end

-- ---- movement None: the season only ------------------------------------------------------------
do
    local l1 = run({ movement = 1 })
    local ok = true
    local want = { 1.03, 1.03, 1.03, 1.00, 1.00, 1.00, 1.02, 1.02, 1.02, 0.95, 0.95, 0.95 }
    for i = 1, 24 do if math.abs(l1[i] - want[(i - 1) % 12 + 1]) > 1e-12 then ok = false end end
    T.ok("movement None gives the season shape only", ok)
end
