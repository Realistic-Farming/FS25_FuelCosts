-- FC-31-season_numbering_test.lua - each season gets its own value and its own name (#31).
--
-- The engine numbers the seasons Season.SPRING=1, SUMMER=2, AUTUMN=3, WINTER=4, and
-- environment.currentSeason uses those numbers. The mod keyed its season tables 0 to 3, so
-- spring read summer's value and name, and winter read nothing.
--
-- The test drives the real code with the engine's numbers (literal 1 to 4, not Season.*,
-- so a wrong key cannot hide behind the same wrong name):
--   * FuelSettingsPanel:drawFuelTab - the "Season Effect" row: name, percent and color;
--   * FuelPriceEngine:onDayChanged - the season factor, read from the edges of the clamp band.
--
--!load: src/config/Constants.lua, src/FuelPriceEngine.lua, src/ui/FuelSettingsPanel.lua

FuelLogger = FuelLogger or {}
for _, f in ipairs({ "info", "warning", "error", "debug" }) do FuelLogger[f] = FuelLogger[f] or function() end end
RenderText = RenderText or { ALIGN_LEFT = 0, ALIGN_CENTER = 1, ALIGN_RIGHT = 2 }

-- name, factor, percent text, panel color: from the comments in Constants.lua and the
-- names and colors in FuelSettingsPanel.lua.
local EXPECT = {
    [1] = { name = "Spring", factor = 0.97, text = "Spring  (-3%)",  color = {0.55, 0.90, 0.45, 1.0} },
    [2] = { name = "Summer", factor = 1.00, text = "Summer  (+0%)",  color = {0.95, 0.82, 0.25, 1.0} },
    [3] = { name = "Autumn", factor = 1.05, text = "Autumn  (+5%)",  color = {0.90, 0.55, 0.20, 1.0} },
    [4] = { name = "Winter", factor = 1.10, text = "Winter  (+10%)", color = {0.65, 0.80, 0.95, 1.0} },
}

local function settingsStub(seasonal)
    return {
        baseFuelPrice = 1.0, seasonalEffects = seasonal, marketShocks = false, priceVolatility = 1,
        getDifficultyMultiplier = function() return 1.0 end,
        getVolatilityRate = function() return 0.0 end,
    }
end

local function setSeason(season)
    if season == nil then g_currentMission = nil
    else g_currentMission = { environment = { currentSeason = season } } end
end

--- The engine's season factor: drive the price above the band, tick a day, and read
--- the ceiling (base 1.0 x factor x MAX_MULTIPLIER). Then the same from below.
local function engineFactor(season, seasonal)
    setSeason(season)
    local pe = FuelPriceEngine.new(settingsStub(seasonal))
    pe.currentPrice = 1000
    pe:onDayChanged(1)
    local hi = pe.currentPrice / FuelConstants.PRICE.MAX_MULTIPLIER
    pe.currentPrice = 0.0001
    pe:onDayChanged(2)
    local lo = pe.currentPrice / FuelConstants.PRICE.MIN_MULTIPLIER
    return hi, lo
end

--- The panel's "Season Effect" row: draw the fuel tab and keep the text after that label.
local function panelRow(season, seasonal)
    setSeason(season)
    local settings = settingsStub(seasonal)
    local pe = FuelPriceEngine.new(settings)
    local panel = FuelSettingsPanel.new({ priceEngine = pe, settings = settings })
    local drawn = {}
    panel.drawRect = function() end
    panel.drawText = function(_, _x, _y, _size, text, col) drawn[#drawn + 1] = { text = text, col = col } end
    panel:drawFuelTab()
    for i, d in ipairs(drawn) do
        if d.text == "Season Effect" and drawn[i + 1] then return drawn[i + 1].text, drawn[i + 1].col end
    end
    return nil, nil
end

local function sameColor(a, b)
    if type(a) ~= "table" then return false end
    for i = 1, 4 do if math.abs((a[i] or -1) - b[i]) > 1e-9 then return false end end
    return true
end
local function colorText(c)
    if type(c) ~= "table" then return tostring(c) end
    return string.format("{%.2f,%.2f,%.2f,%.2f}", c[1] or -1, c[2] or -1, c[3] or -1, c[4] or -1)
end

-- ---- 1. the constants follow the engine's numbers -------------------------------------
do
    for s, e in ipairs(EXPECT) do
        T.near("SEASONAL[" .. s .. "] is " .. e.name .. " " .. e.factor, FuelConstants.SEASONAL[s], e.factor, 1e-9)
    end
    T.eq("no season 0 in the engine, so no SEASONAL[0]", FuelConstants.SEASONAL[0], nil)
end

-- ---- 2. the engine's day tick uses the factor of the season it is in ------------------
do
    for s, e in ipairs(EXPECT) do
        local hi, lo = engineFactor(s, true)
        T.near("engine, season " .. s .. " (" .. e.name .. "): ceiling factor " .. e.factor, hi, e.factor, 1e-6)
        T.near("engine, season " .. s .. " (" .. e.name .. "): floor factor " .. e.factor, lo, e.factor, 1e-6)
    end
    local hi = engineFactor(4, false)
    T.near("engine, winter with seasonal effects off: factor 1.00", hi, 1.0, 1e-6)
    -- No environment: the fallback keeps its old meaning (autumn, 1.05).
    hi = engineFactor(nil, true)
    T.near("engine, no environment: falls back to autumn 1.05", hi, 1.05, 1e-6)
end

-- ---- 3. the panel shows the season the game is in --------------------------------------
do
    for s, e in ipairs(EXPECT) do
        local text, col = panelRow(s, true)
        T.eq("panel, season " .. s .. ": text", text, e.text)
        T.ok("panel, season " .. s .. ": " .. e.name .. " color", sameColor(col, e.color),
            "got " .. colorText(col) .. " want " .. colorText(e.color))
    end
    local text, col = panelRow(4, false)
    T.eq("panel, winter with seasonal effects off: Disabled", text, "Disabled")
    T.ok("panel, winter with seasonal effects off: still the winter color", sameColor(col, EXPECT[4].color),
        "got " .. colorText(col))
    -- No environment: the fallback keeps its old meaning (spring).
    text, col = panelRow(nil, true)
    T.eq("panel, no environment: falls back to spring", text, EXPECT[1].text)
    T.ok("panel, no environment: spring color", sameColor(col, EXPECT[1].color), "got " .. colorText(col))
end
