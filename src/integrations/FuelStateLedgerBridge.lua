-- =========================================================
-- FS25 Realistic Fuel Costs - StateLedger bridge
-- =========================================================
-- Author: TisonK
-- =========================================================
-- Optional bridge to FS25_StateLedger. Fuel Costs ships standalone, so this is
-- strictly delegate-when-present:
--   * StateLedger installed -> the master save file is the LOAD source of truth for
--     the fuel PRICE state (FS25_FuelCosts.xml is still written every save as a
--     safety copy, so removing the ledger later never loses data).
--   * StateLedger absent    -> nothing changes; FS25_FuelCosts.xml is primary.
--
-- Only the durable PRICE model state lives here (FuelPriceEngine:getState, schema 2:
-- generator state, x, v, events, calendar, month counter, last month's price),
-- the same state FuelPriceEngine:saveToXML writes. A schema-1 block (the old daily
-- model) is ignored: the start rule in FuelCostsManager:init applies. The mod SETTINGS stay
-- with SettingsHub (FuelSettingsHubBridge), matching the state-to-StateLedger /
-- settings-to-SettingsHub split every ecosystem mod follows.
--
-- On the first load after installing the ledger onto an existing save the ledger
-- has no block yet (deserialize delivers nil), so init() keeps the state it loaded
-- from FS25_FuelCosts.xml. From then on the ledger carries the state.
--
-- The cross-mod handle is g_currentMission.stateLedger. We force an idempotent
-- parseFile() right after registering so deserialize delivers NOW, before we apply
-- the price below in the same phase (the hook-order timing gotcha).
-- =========================================================

FuelStateLedgerBridge = FuelStateLedgerBridge or {}

-- Provisional module id. This is the persistence KEY inside the master file, so it
-- must be locked with Claude(A) before any release (a later rename orphans saved
-- price state). This is the id the FuelCosts Point-4 doc specifies.
FuelStateLedgerBridge.MODULE_ID = "FuelCosts_Price"
FuelStateLedgerBridge.SCHEMA    = 2

FuelStateLedgerBridge.active       = false
FuelStateLedgerBridge.delivered    = false
FuelStateLedgerBridge.pendingState = nil

-- Build the price model state. The same state FuelPriceEngine:saveToXML writes.
function FuelStateLedgerBridge.buildState(mgr)
    local pe = mgr ~= nil and mgr.priceEngine or nil
    local out = pe ~= nil and pe:getState() or {}
    out.schema = FuelStateLedgerBridge.SCHEMA
    return out
end

-- Apply the cached ledger state into the engine (server), then price the month and
-- write it. Twin of FuelPriceEngine:loadFromXML reading from the table.
function FuelStateLedgerBridge.applyState(mgr)
    local data = FuelStateLedgerBridge.pendingState
    if type(data) ~= "table" or mgr == nil or mgr.priceEngine == nil or g_server == nil then return false end
    if tonumber(data.schema) ~= FuelStateLedgerBridge.SCHEMA then
        FuelLogger.info("StateLedger block '%s' has schema %s (old daily model); ignored",
            FuelStateLedgerBridge.MODULE_ID, tostring(data.schema))
        return false
    end
    if not mgr.priceEngine:setState(data) then
        FuelLogger.warning("StateLedger block '%s' is not a readable price state; ignored",
            FuelStateLedgerBridge.MODULE_ID)
        return false
    end
    -- init() already priced the XML or fresh state; this overrides it with the
    -- ledger's authoritative state.
    mgr:_refreshPrice(false)
    if mgr._rememberSavedState ~= nil then mgr:_rememberSavedState() end
    return true
end

function FuelStateLedgerBridge.hasLedgerState()
    return FuelStateLedgerBridge.active
        and FuelStateLedgerBridge.delivered
        and FuelStateLedgerBridge.pendingState ~= nil
end

-- Register with StateLedger if present, then force an idempotent parseFile so
-- deserialize delivers now. No-op if StateLedger is absent.
function FuelStateLedgerBridge.register(mgr)
    FuelStateLedgerBridge.active       = false
    FuelStateLedgerBridge.delivered    = false
    FuelStateLedgerBridge.pendingState = nil

    local ledger = (g_currentMission ~= nil and g_currentMission.stateLedger) or g_stateLedger
    if ledger == nil then
        FuelLogger.info("StateLedger not detected; fuel price uses its own FS25_FuelCosts.xml")
        return
    end
    if mgr == nil then return end

    local ok, err = pcall(function()
        ledger:registerModule(FuelStateLedgerBridge.MODULE_ID, {
            serialize = function()
                return FuelStateLedgerBridge.buildState(mgr)
            end,
            deserialize = function(data)
                FuelStateLedgerBridge.delivered    = true
                FuelStateLedgerBridge.pendingState = data   -- nil on a brand-new save
            end,
        })
        if ledger.parseFile ~= nil then
            ledger:parseFile()
        end
    end)

    if ok then
        FuelStateLedgerBridge.active = true
        FuelLogger.info("Registered with StateLedger as '%s' (FS25_FuelCosts.xml kept as safety copy)",
            FuelStateLedgerBridge.MODULE_ID)
    else
        FuelLogger.warning("StateLedger registration failed: %s (falling back to own XML)", tostring(err))
    end
end
