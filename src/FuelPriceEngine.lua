-- =========================================================
-- FS25 Realistic Fuel Costs - FuelPriceEngine
-- =========================================================
-- Owns the monthly diesel price model (proposal: issue #35).
--
-- One state steps once per game month: a trend v, a level x (log units)
-- with a pull back to normal, and market events that build over 2 to 4
-- months and then fade. The price of the month is
--     P = N * F,   N = map DIESEL price x difficulty,
--     F = exp(w x) * product(1 + w m shape) * (1 + season), clamped 0.60..1.80
-- Settings (w, events on, season on, difficulty) only weight the parts:
-- they never change the state and never draw numbers.
--
-- The server owns the state. A client never computes a price; it shows
-- the synced price, F, last month's price and the month counter k.
--
-- HOW PAYMENT WORKS (measured in game on development 0cf89f9, Zielonka, Normal
-- economy difficulty):
--   the gas station charges the DIESEL fill type's pricePerLiter (1.00x),
--   an AI helper 1.05x, a refill at load 1.40x, a buy into an own tank
--   1.10x. So writing pricePerLiter is all that is needed.
-- =========================================================

---@class FuelPriceEngine
FuelPriceEngine = FuelPriceEngine or {}
FuelPriceEngine.__index = FuelPriceEngine

-- Numbers saved as text with 17 significant digits read back as the same double.
local function exact(n) return string.format("%.17g", n) end

-- The generator state is a whole number below 2^31. "+ 0.0" keeps it a float in a
-- Lua 5.3 test VM, whose 32-bit integers would overflow in s * 16807; in Lua 5.1
-- (the game) every number is a double already and this changes nothing.
local function asFloat(n) return n + 0.0 end

-- A saved number is usable: not nil, not NaN, not infinite.
local function finite(n) return n ~= nil and n == n and n ~= math.huge and n ~= -math.huge end
local function whole(n) return finite(n) and n >= 1 and n == math.floor(n) end

function FuelPriceEngine.new(settings)
    local self = setmetatable({}, FuelPriceEngine)
    self.settings            = settings
    -- model state (server, saved)
    self.s                   = 1.0
    self.x                   = 0.0
    self.v                   = 0.0
    self.events              = {}     -- { m = signed size, b = build months, a = age }
    self.k                   = 0      -- months stepped since the start
    self.lastPeriod          = nil
    self.lastMonoDay         = nil
    self.previousPrice       = nil    -- the price before the last month step
    -- derived (server: computed; client: synced)
    self.currentPrice        = nil
    self.factor              = 1.0
    self.clamped             = false
    self.originalDieselPrice = nil
    self.originalDefPrice    = nil
    return self
end

-- -------------------------------------------------------
-- Generator and month step
-- -------------------------------------------------------

-- Park-Miller: s = s * 16807 mod (2^31 - 1). s * 16807 < 2^46, so the product and
-- the remainder are exact in doubles. Returns u in (0, 1).
function FuelPriceEngine:nextUniform()
    local C = FuelConstants.MODEL
    self.s = (self.s * C.RNG_A) % C.RNG_M
    return self.s / C.RNG_M
end

-- Shape of an event at age a with b build months: a linear build to 1, then a fade
-- with a half-life of FADE_HALF months.
function FuelPriceEngine.shape(b, a)
    if a <= b then return a / b end
    return 0.5 ^ ((a - b) / FuelConstants.MODEL.FADE_HALF)
end

-- One game month. Always exactly 6 draws, in this order, also when no event starts.
function FuelPriceEngine:step()
    local C = FuelConstants.MODEL
    local u1 = self:nextUniform()
    local u2 = self:nextUniform()
    local u3 = self:nextUniform()
    local u4 = self:nextUniform()
    local u5 = self:nextUniform()
    local u6 = self:nextUniform()

    local z = math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2)
    self.v = C.A_TREND * self.v + C.SIGMA * z
    self.x = (1 - C.KAPPA) * self.x + self.v

    local keep = {}
    for _, e in ipairs(self.events) do
        e.a = e.a + 1
        if e.a <= e.b or FuelPriceEngine.shape(e.b, e.a) >= C.EVENT_END then
            keep[#keep + 1] = e
        end
    end
    self.events = keep

    local gate = true
    for _, e in ipairs(self.events) do
        if not (e.a > e.b and FuelPriceEngine.shape(e.b, e.a) < C.EVENT_GATE) then gate = false end
    end
    if gate and u3 < C.EVENT_P then
        local mag = C.EVENT_MIN + u4 * (C.EVENT_MAX - C.EVENT_MIN)
        local sign = (u5 < C.EVENT_UP) and 1 or -1
        local span = C.BUILD_MAX - C.BUILD_MIN
        local b = C.BUILD_MIN + math.min(math.floor(u6 * (span + 1)), span)
        self.events[#self.events + 1] = { m = sign * mag, b = b, a = 1 }
    end
end

-- A new model state: x = v = 0, no events, k = 0, the given generator seed.
function FuelPriceEngine:resetModel(seed)
    local M = FuelConstants.MODEL.RNG_M
    seed = math.floor(tonumber(seed) or 1) % M
    if seed == 0 then seed = 1 end
    self.s = asFloat(seed)
    self.x, self.v = 0.0, 0.0
    self.events = {}
    self.k = 0
end

-- The start rule (server): new save, old save, or the mod added to a running game.
-- One math.random call for the seed; the current calendar; no step.
function FuelPriceEngine:startFresh(period, monoDay)
    self:resetModel(math.random(1, FuelConstants.MODEL.RNG_M - 1))
    self.lastPeriod  = period
    self.lastMonoDay = monoDay
    self.previousPrice = nil
end

-- The month rule. It reads only the period and the monotonic day, never the year.
-- A monotonic day that goes back (time set back) resyncs with 0 steps. Else the number
-- of periods crossed, mod 12 (a jump of 12 months or more in one frame steps only the
-- months that remain after whole years: developer tools only).
function FuelPriceEngine:monthsCrossed(period, monoDay)
    if period == nil or monoDay == nil then return 0 end
    if self.lastPeriod == nil or self.lastMonoDay == nil then
        self.lastPeriod, self.lastMonoDay = period, monoDay
        return 0
    end
    local n = 0
    if monoDay >= self.lastMonoDay then
        n = (period - self.lastPeriod) % 12
    end
    self.lastPeriod, self.lastMonoDay = period, monoDay
    return n
end

-- Step the state n months. previousPrice keeps the price the player saw before.
function FuelPriceEngine:advanceMonths(n)
    if n == nil or n <= 0 then return end
    self.previousPrice = self.currentPrice
    for _ = 1, n do self:step() end
    self.k = self.k + n
end

-- -------------------------------------------------------
-- Price of the month
-- -------------------------------------------------------

-- Season effect for an environment.currentSeason value (FuelConstants.SEASONAL is keyed
-- by the engine's Season values). An unknown or missing season has no effect.
function FuelPriceEngine.seasonEffect(season)
    if season == nil then return 0 end
    return FuelConstants.SEASONAL[season] or 0
end

-- F for this month from the state, the season and the settings. Sets self.clamped.
function FuelPriceEngine:computeFactor(season)
    local C = FuelConstants.MODEL
    local s = self.settings
    local w = s:getMovementWeight()
    local f = math.exp(w * self.x)
    if s.marketShocks then
        for _, e in ipairs(self.events) do
            f = f * (1 + w * e.m * FuelPriceEngine.shape(e.b, e.a))
        end
    end
    if s.seasonalEffects then
        f = f * (1 + FuelPriceEngine.seasonEffect(season))
    end
    local c = math.min(C.CLAMP_HI, math.max(C.CLAMP_LO, f))
    self.clamped = (c ~= f)
    return c
end

-- Normal price N: the map's own DIESEL price x the difficulty setting.
function FuelPriceEngine:getNormalPrice()
    self:captureOriginalPrices()
    return (self.originalDieselPrice or 0) * self.settings:getDifficultyMultiplier()
end

-- Server: compute F and the price of this month. Draws nothing, changes no state.
function FuelPriceEngine:recompute(season)
    self.factor = self:computeFactor(season)
    self.currentPrice = self:getNormalPrice() * self.factor
    if self.previousPrice == nil then self.previousPrice = self.currentPrice end
    return self.currentPrice
end

-- Client: the values the server sent.
function FuelPriceEngine:setSynced(price, factor, previousPrice, k)
    if price ~= nil then self.currentPrice = price end
    if factor ~= nil then self.factor = factor end
    if previousPrice ~= nil then self.previousPrice = previousPrice end
    if k ~= nil then self.k = k end
end

-- -------------------------------------------------------
-- Fill types
-- -------------------------------------------------------

-- D_map and DEF_map: the values in the fill types before the mod's first write.
function FuelPriceEngine:captureOriginalPrices()
    if not g_fillTypeManager then return end
    if self.originalDieselPrice == nil then
        local ft = g_fillTypeManager:getFillTypeByName("DIESEL")
        if ft then
            self.originalDieselPrice = ft.pricePerLiter
            FuelLogger.info("Original DIESEL price: $%.4f/L", self.originalDieselPrice)
        end
    end
    if self.originalDefPrice == nil then
        local ft = g_fillTypeManager:getFillTypeByName("DEF")
        if ft then
            self.originalDefPrice = ft.pricePerLiter
            FuelLogger.info("Original DEF price: $%.4f/L", self.originalDefPrice)
        end
    end
end

-- Write the price of the month into DIESEL; DEF follows diesel by ratio
-- (DEF_map * P / D_map). Every fill path reads pricePerLiter (see the header).
function FuelPriceEngine:applyToFillTypes()
    if not g_fillTypeManager then return end
    self:captureOriginalPrices()
    if self.currentPrice == nil then return end
    local dieselFt = g_fillTypeManager:getFillTypeByName("DIESEL")
    if dieselFt then dieselFt.pricePerLiter = self.currentPrice end
    local defFt = g_fillTypeManager:getFillTypeByName("DEF")
    if defFt and self.originalDefPrice and self.originalDieselPrice and self.originalDieselPrice > 0 then
        defFt.pricePerLiter = self.originalDefPrice * self.currentPrice / self.originalDieselPrice
    end
end

-- Write the map prices back (mod disabled, or mod unload).
function FuelPriceEngine:restoreOriginalPrices()
    if not g_fillTypeManager then return end
    if self.originalDieselPrice then
        local ft = g_fillTypeManager:getFillTypeByName("DIESEL")
        if ft then ft.pricePerLiter = self.originalDieselPrice end
    end
    if self.originalDefPrice then
        local ft = g_fillTypeManager:getFillTypeByName("DEF")
        if ft then ft.pricePerLiter = self.originalDefPrice end
    end
end

-- -------------------------------------------------------
-- Display
-- -------------------------------------------------------

-- Server: while the mod is disabled the map price is charged, so every display shows
-- it. A client never decides this from its own settings copy (not synced, #34): the
-- server already sends it the map price and F 1 while disabled.
function FuelPriceEngine:isShowingMapPrice()
    return g_server ~= nil and self.settings ~= nil and self.settings.enabled == false
        and self.originalDieselPrice ~= nil
end

-- F as shown to the player: 1 while the mod is disabled.
function FuelPriceEngine:getShownFactor()
    if self:isShowingMapPrice() then return 1.0 end
    return self.factor or 1.0
end

-- "up", "down" or "stable": this month against last month.
function FuelPriceEngine:getTrend()
    if self:isShowingMapPrice() then return "stable" end
    local cur, prev = self.currentPrice, self.previousPrice
    if cur == nil or prev == nil then return "stable" end
    local threshold = prev * 0.005
    if cur - prev > threshold then
        return "up"
    elseif prev - cur > threshold then
        return "down"
    end
    return "stable"
end

-- The display price (rounded to 4dp). Before the first price (a client before its
-- first sync) it shows the fill type's own price.
function FuelPriceEngine:getDisplayPrice()
    local p = self.currentPrice or self.originalDieselPrice or 0
    if self:isShowingMapPrice() then p = self.originalDieselPrice end
    local precision = 10 ^ FuelConstants.PRICE.PRICE_PRECISION
    return math.floor(p * precision + 0.5) / precision
end

-- "cheap", "normal" or "expensive" from F (the price over normal). A client has F from
-- the sync, so it does not need the server's difficulty setting.
function FuelPriceEngine:getPriceStatus()
    local ratio = self:getShownFactor()
    if ratio <= FuelConstants.HUD.COLOR_CHEAP then
        return "cheap"
    elseif ratio >= FuelConstants.HUD.COLOR_EXPENSIVE then
        return "expensive"
    end
    return "normal"
end

-- -------------------------------------------------------
-- Save / load (server)
-- -------------------------------------------------------

-- The saved state as a table (StateLedger block body). Numbers that must be exact are
-- strings: s always; the ledger keeps other numbers exact itself (%.17g).
function FuelPriceEngine:getState()
    local events = {}
    for i, e in ipairs(self.events) do events[i] = { m = e.m, b = e.b, a = e.a } end
    return {
        modelVersion  = FuelConstants.MODEL.VERSION,
        s             = string.format("%.0f", self.s),
        x             = self.x,
        v             = self.v,
        lastPeriod    = self.lastPeriod,
        lastMonoDay   = self.lastMonoDay,
        k             = self.k,
        previousPrice = self.previousPrice,
        currentPrice  = self.currentPrice,   -- for readers; computed again at load
        events        = events,
    }
end

-- Apply a saved state. Returns false (and changes nothing) unless it is a valid
-- version-2 state.
function FuelPriceEngine:setState(t)
    if type(t) ~= "table" or tonumber(t.modelVersion) ~= FuelConstants.MODEL.VERSION then return false end
    local M = FuelConstants.MODEL.RNG_M
    local s = tonumber(t.s)
    local x, v = tonumber(t.x), tonumber(t.v)
    -- lastPeriod and lastMonoDay may be missing (the calendar was never read): the
    -- first poll then remembers the calendar and takes no step.
    local period, mono, k = tonumber(t.lastPeriod), tonumber(t.lastMonoDay), tonumber(t.k)
    if s == nil or s ~= math.floor(s) or s < 1 or s >= M or not finite(x) or not finite(v)
        or not finite(k) or k < 0 or k ~= math.floor(k) then
        return false
    end
    -- a calendar that is not a whole period 1..12 and a whole day counts as not read
    if not (whole(period) and period <= 12 and finite(mono) and mono >= 0 and mono == math.floor(mono)) then
        period, mono = nil, nil
    end
    local previousPrice = tonumber(t.previousPrice)
    if not (finite(previousPrice) and previousPrice > 0) then previousPrice = nil end
    local events = {}
    for _, e in ipairs(type(t.events) == "table" and t.events or {}) do
        if type(e) ~= "table" then e = {} end   -- a broken entry is skipped below
        local m, b, a = tonumber(e.m), tonumber(e.b), tonumber(e.a)
        if finite(m) and whole(b) and whole(a) then
            events[#events + 1] = { m = m, b = b, a = a }
        end
    end
    self.s = asFloat(s)
    self.x, self.v = x, v
    self.lastPeriod, self.lastMonoDay, self.k = period, mono, k
    self.previousPrice = previousPrice
    self.events = events
    return true
end

-- state: the table to write (default: the current state). The panel writes the state
-- of the last game save, so a setting change never saves months the game did not save.
function FuelPriceEngine:saveToXML(xmlFile, baseKey, state)
    if not xmlFile then return end
    local st = state or self:getState()
    xmlFile:setInt   (baseKey .. ".modelVersion", st.modelVersion)
    xmlFile:setString(baseKey .. ".s",            st.s)
    xmlFile:setString(baseKey .. ".x",            exact(st.x))
    xmlFile:setString(baseKey .. ".v",            exact(st.v))
    if st.lastPeriod ~= nil and st.lastMonoDay ~= nil then
        xmlFile:setInt(baseKey .. ".lastPeriod",  st.lastPeriod)
        xmlFile:setInt(baseKey .. ".lastMonoDay", st.lastMonoDay)
    end
    xmlFile:setInt   (baseKey .. ".k",            st.k)
    if st.previousPrice ~= nil then
        xmlFile:setString(baseKey .. ".previousPrice", exact(st.previousPrice))
    end
    if st.currentPrice ~= nil then
        xmlFile:setFloat(baseKey .. ".currentPrice", st.currentPrice)
    end
    xmlFile:setInt(baseKey .. ".eventCount", #st.events)
    for i, e in ipairs(st.events) do
        local key = string.format("%s.event(%d)", baseKey, i - 1)
        xmlFile:setString(key .. "#m", exact(e.m))
        xmlFile:setInt   (key .. "#b", e.b)
        xmlFile:setInt   (key .. "#a", e.a)
    end
end

-- Returns true when a version-2 state was loaded. An old save (no modelVersion) or a
-- broken one loads nothing; the caller then applies the start rule.
function FuelPriceEngine:loadFromXML(xmlFile, baseKey)
    if not xmlFile then return false end
    if xmlFile:getInt(baseKey .. ".modelVersion", 0) ~= FuelConstants.MODEL.VERSION then return false end
    local events = {}
    local count = xmlFile:getInt(baseKey .. ".eventCount", 0) or 0
    for i = 0, count - 1 do
        local key = string.format("%s.event(%d)", baseKey, i)
        events[#events + 1] = {
            m = xmlFile:getString(key .. "#m"),
            b = xmlFile:getInt(key .. "#b"),
            a = xmlFile:getInt(key .. "#a"),
        }
    end
    return self:setState({
        modelVersion  = FuelConstants.MODEL.VERSION,
        s             = xmlFile:getString(baseKey .. ".s"),
        x             = xmlFile:getString(baseKey .. ".x"),
        v             = xmlFile:getString(baseKey .. ".v"),
        lastPeriod    = xmlFile:getInt(baseKey .. ".lastPeriod"),
        lastMonoDay   = xmlFile:getInt(baseKey .. ".lastMonoDay"),
        k             = xmlFile:getInt(baseKey .. ".k"),
        previousPrice = xmlFile:getString(baseKey .. ".previousPrice"),
        events        = events,
    })
end
