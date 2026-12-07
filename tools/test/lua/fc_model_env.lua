-- fc_model_env.lua - shared stubs for the price model tests (issue #35; checks in tools/test/model/README.md).
-- Loaded through "--!load:" before the src files. Not a test file itself.
--
-- Engine contracts copied here, with the reference for each:
--   * Season.SPRING..WINTER are names in a table; the values are what the map's
--     environment.currentSeason holds (in-game probe, FS25 1.25.1.0).
--   * environment.currentPeriod 1..12, currentMonotonicDay counts days and never jumps
--     on a days-per-month change (in-game probe, FS25 1.25.1.0).
--   * g_fillTypeManager:getFillTypeByName returns nil for an unknown name (LUADOC).
--   * XMLFile get* return the default (or nil) for a missing key, as the engine does.

FuelLogger = {
    lines = {},
    info = function(fmt, ...) FuelLogger.lines[#FuelLogger.lines + 1] = string.format(fmt, ...) end,
    warning = function(fmt, ...) FuelLogger.lines[#FuelLogger.lines + 1] = "WARN " .. string.format(fmt, ...) end,
    error = function(fmt, ...) FuelLogger.lines[#FuelLogger.lines + 1] = "ERROR " .. string.format(fmt, ...) end,
    debug = function() end,
}

-- The engine uses Season.SPRING..WINTER = 1..4 (the old code keyed its tables 0..3, #31).
-- These tests use 10..13 instead, so a build that keys seasons on literal numbers, not on
-- the Season names, misses.
Season = { SPRING = 10, SUMMER = 11, AUTUMN = 12, WINTER = 13 }
PERIOD_SEASON = { Season.SPRING, Season.SPRING, Season.SPRING, Season.SUMMER, Season.SUMMER, Season.SUMMER,
    Season.AUTUMN, Season.AUTUMN, Season.AUTUMN, Season.WINTER, Season.WINTER, Season.WINTER }

-- Fill types as the engine keeps them: one table per name, pricePerLiter read by every fill path.
function fcResetFillTypes(diesel, def)
    FT_DIESEL = { name = "DIESEL", pricePerLiter = diesel or 1.50 }
    FT_DEF = { name = "DEF", pricePerLiter = def or 0.90 }
    g_fillTypeManager = {
        getFillTypeByName = function(_, n)
            if n == "DIESEL" then return FT_DIESEL end
            if n == "DEF" then return FT_DEF end
            return nil
        end,
    }
end
fcResetFillTypes()

-- A table-backed XMLFile. FILES[path] holds the key/value store of a saved file.
FILES = {}
local XmlMt = {}
XmlMt.__index = XmlMt
local function getter(kind)
    return function(self, key, default)
        local v = self.store[key]
        if v == nil then return default end
        if kind == "int" then return math.floor(tonumber(v)) end
        if kind == "float" then return tonumber(v) end
        if kind == "bool" then return v == true or v == "true" end
        return tostring(v)
    end
end
local function setter(kind)
    return function(self, key, value)
        if value == nil then return end
        if kind == "string" then self.store[key] = tostring(value) else self.store[key] = value end
    end
end
XmlMt.getInt, XmlMt.getFloat, XmlMt.getBool, XmlMt.getString = getter("int"), getter("float"), getter("bool"), getter("string")
XmlMt.setInt, XmlMt.setFloat, XmlMt.setBool, XmlMt.setString = setter("int"), setter("float"), setter("bool"), setter("string")
function XmlMt:hasProperty(key)
    for k in pairs(self.store) do
        if k == key or string.sub(k, 1, #key + 1) == key .. "." or string.sub(k, 1, #key + 1) == key .. "#" then return true end
    end
    return false
end
function XmlMt:save() FILES[self.path] = self.store end
function XmlMt:delete() end
XMLFile = {
    create = function(_, path, _root) return setmetatable({ path = path, store = {} }, XmlMt) end,
    loadIfExists = function(_, path)
        if FILES[path] == nil then return nil end
        local copy = {}
        for k, v in pairs(FILES[path]) do copy[k] = v end
        return setmetatable({ path = path, store = copy }, XmlMt)
    end,
}

-- Network stubs: stream calls write to and read from one list.
STREAM = {}
local function sw(kind) return function(_, v) STREAM[#STREAM + 1] = { kind, v } end end
local function sr(kind) return function(_)
    local e = table.remove(STREAM, 1)
    assert(e ~= nil and e[1] == kind, "stream read " .. kind .. " got " .. tostring(e and e[1]))
    return e[2]
end end
streamWriteFloat32, streamReadFloat32 = sw("f32"), sr("f32")
streamWriteInt32, streamReadInt32 = sw("i32"), sr("i32")
streamWriteBool, streamReadBool = sw("bool"), sr("bool")
streamWriteInt8, streamReadInt8 = sw("i8"), sr("i8")
streamWriteString, streamReadString = sw("str"), sr("str")
Event = { new = function(mt) return setmetatable({}, mt) end }
function InitEventClass() end
BROADCAST = {}
function fcServer()
    g_server = { broadcastEvent = function(_, ev) BROADCAST[#BROADCAST + 1] = ev end }
    g_client = nil
end
function fcClient()
    g_server = nil
    g_client = { getServerConnection = function() return { sendEvent = function() end } end }
end

-- Drawing stubs: every string drawn is kept in DRAWN.
DRAWN = {}
function renderText(_, _, _, text) DRAWN[#DRAWN + 1] = tostring(text) end
function setTextColor() end
function setTextBold() end
function setTextAlignment() end
function setOverlayColor() end
function renderOverlay() end
RenderText = { ALIGN_LEFT = 0, ALIGN_CENTER = 1, ALIGN_RIGHT = 2 }

-- The mission with a calendar the test drives.
function fcMission(period, mono, opts)
    opts = opts or {}
    local env = {
        currentPeriod = period, currentMonotonicDay = mono,
        currentYear = opts.year or 1, currentDay = mono,
        currentSeason = PERIOD_SEASON[period],
        daysPerPeriod = opts.dpp or 1,
    }
    g_currentMission = {
        environment = env,
        missionInfo = { savegameDirectory = opts.dir or "save1" },
        missionDynamicInfo = { isMultiplayer = opts.mp == true },
        hud = { showBlinkingWarning = function() end },
    }
    return env
end
function fcSetCalendar(env, period, mono, year)
    env.currentPeriod = period
    env.currentMonotonicDay = mono
    env.currentSeason = PERIOD_SEASON[period]
    if year ~= nil then env.currentYear = year end
end

-- A FuelCostsManager with the real engine, settings and panel; HUD drawing stubbed only where
-- the engine has no overlay. g_FuelCostsManager is set as main.lua does.
function fcManager()
    FuelLogger.lines = {}
    local mgr = FuelCostsManager.new()
    g_FuelCostsManager = mgr
    if g_currentMission ~= nil then g_currentMission.fuelCostsManager = mgr end
    return mgr
end

-- Run init and the same bridge steps main.lua runs at loadMission00Finished.
function fcLoad(mgr)
    mgr:init()
    if FuelStateLedgerBridge ~= nil then
        FuelStateLedgerBridge.register(mgr)
        if FuelStateLedgerBridge.hasLedgerState() then FuelStateLedgerBridge.applyState(mgr) end
    end
end

-- Count calls to engine methods (check 17).
function fcSpy(obj, names)
    local calls = {}
    for _, n in ipairs(names) do
        calls[n] = 0
        local orig = obj[n]
        obj[n] = function(...) calls[n] = calls[n] + 1; return orig(...) end
    end
    return calls
end

-- Snapshot of the model state, for "unchanged" checks.
function fcStateKey(pe)
    local ev = {}
    for _, e in ipairs(pe.events) do ev[#ev + 1] = string.format("%.17g/%d/%d", e.m, e.b, e.a) end
    return string.format("s=%.17g x=%.17g v=%.17g k=%d ev=[%s]", pe.s, pe.x, pe.v, pe.k, table.concat(ev, ","))
end
