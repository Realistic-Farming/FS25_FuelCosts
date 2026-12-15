-- =========================================================
-- FS25 Realistic Fuel Costs - Constants
-- =========================================================
-- All tunable values live here. Do not hardcode elsewhere.
-- =========================================================

FuelConstants = {

    -- Price display
    PRICE = {
        PRICE_PRECISION     = 4,      -- decimal places for price display
    },

    -- Monthly diesel price model (proposal: issue #35).
    -- The state steps once per game month; settings only weight the parts.
    MODEL = {
        VERSION     = 2,            -- saved as modelVersion; older saves start fresh
        A_TREND     = 0.45,         -- trend persistence per month
        SIGMA       = 0.018,        -- trend noise per month (log units)
        KAPPA       = 0.12,         -- pull back to normal per month
        EVENT_P     = 0.20,         -- chance per month that an event starts, when the gate is open
        EVENT_GATE  = 0.5,          -- gate: no event building, each event under half its peak
        EVENT_MIN   = 0.15,         -- event size at the peak, fraction of the price
        EVENT_MAX   = 0.35,
        EVENT_UP    = 0.5,          -- share of events that go up
        BUILD_MIN   = 2,            -- whole months to reach the peak (2, 3 or 4)
        BUILD_MAX   = 4,
        FADE_HALF   = 4.0,          -- months, half-life of the fade after the peak
        EVENT_END   = 0.05,         -- an event is dropped when its shape is under this
        CLAMP_LO    = 0.60,         -- safety bound on the price over normal
        CLAMP_HI    = 1.80,
        RNG_A       = 16807,        -- Park-Miller generator; exact in Lua 5.1 doubles
        RNG_M       = 2147483647,
    },

    -- Movement weight by priceVolatility setting (None, Low, Normal, High)
    MOVEMENT = {
        NONE    = 0.0,
        LOW     = 0.5,
        NORMAL  = 1.0,
        HIGH    = 1.25,
    },

    -- Season effect on the price of the month, as a fraction (F x (1 + effect)).
    -- Keyed by the engine's Season values, which environment.currentSeason uses:
    -- Season.SPRING=1, SUMMER=2, AUTUMN=3, WINTER=4.
    SEASONAL = {
        [Season.SPRING] =  0.03,   -- Spring: +3%
        [Season.SUMMER] =  0.00,   -- Summer: 0%
        [Season.AUTUMN] =  0.02,   -- Autumn: +2%
        [Season.WINTER] = -0.05,   -- Winter: -5%
    },

    -- Difficulty multipliers applied to the final price
    DIFFICULTY = {
        SIMPLE    = 0.60,
        REALISTIC = 1.00,
        HARDCORE  = 1.50,
    },

    -- Notification display
    NOTIFICATION = {
        SHOW_DURATION_MS    = 4000,
        COST_THRESHOLD      = 1.00,   -- only notify if fill cost exceeds this amount
    },

    -- HUD
    HUD = {
        WIDTH               = 0.10,
        HEIGHT              = 0.04,
        PADDING             = 0.008,
        FONT_SIZE           = 0.018,
        BG_ALPHA            = 0.75,
        -- Price status colour thresholds (price over normal, F)
        COLOR_CHEAP         = 0.80,   -- at or under 80% of normal → green
        COLOR_EXPENSIVE     = 1.25,   -- at or over 125% of normal → red
    },

    -- Network
    NETWORK = {
        SYNC_RETRY_ATTEMPTS = 3,
        SYNC_RETRY_DELAY_MS = 5000,
    },

    -- Save/load XML key
    SAVE = {
        XML_KEY             = "fuelCosts",
    },
}

-- Money in the currency the player chose in the game settings (MONEY_UNIT), shown the
-- way many base game screens show it (the buying station and animal dealer dialogs, for
-- example): the short currency sign in front, a non-breaking space, then the number with
-- the game's thousands and decimal separators (engine I18N.lua: formatMoney 403-413,
-- getCurrencySymbol 415-427, separators from the language file 57-62). The sign is all
-- that changes: the engine does not convert the value (I18N:getCurrency, the one user of
-- the currency factor, has no caller in the game scripts).
-- The number is built here, not by g_i18n:formatMoney, because formatMoney drops
-- trailing zeros (formatNumber starts from tostring, I18N.lua:388-398), so a price of
-- 1.50 would show as "1.5" and the HUD text would change width from month to month.
-- With no currency sign at hand the number shows with no sign, never "$".
-- It lives here, not in FuelHUD, because every file that prints money loads this one first.
local NBSP = "\194\160"
function FuelConstants.formatMoney(value, decimals)
    value = tonumber(value) or 0
    decimals = math.max(0, math.floor(tonumber(decimals) or 2))
    local i18n = g_i18n
    local group = (i18n ~= nil and type(i18n.thousandsGroupingChar) == "string") and i18n.thousandsGroupingChar or ","
    local point = (i18n ~= nil and type(i18n.decimalSeparator) == "string") and i18n.decimalSeparator or "."
    local digits = string.format("%." .. decimals .. "f", math.abs(value))
    local whole, frac = string.match(digits, "^(%d+)%.?(%d*)$")
    if whole == nil then return digits end   -- inf or nan
    whole = string.reverse((string.gsub(string.reverse(whole), "(%d%d%d)", "%1" .. group)))
    if string.sub(whole, 1, #group) == group then whole = string.sub(whole, #group + 1) end
    local text = whole
    if frac ~= "" then text = text .. point .. frac end
    if value < 0 and tonumber(digits) ~= 0 then text = "-" .. text end
    if i18n ~= nil and type(i18n.getCurrencySymbol) == "function" then
        local ok, sign = pcall(i18n.getCurrencySymbol, i18n, true)
        if ok and type(sign) == "string" and sign ~= "" then
            return sign .. NBSP .. text
        end
    end
    return text
end
