--!load: tools/test/lua/fc_net_env.lua, src/config/Constants.lua, src/config/SettingsSchema.lua, src/settings/Settings.lua, src/FuelPriceEngine.lua, src/network/NetworkEvents.lua, src/ui/FuelSettingsPanel.lua, src/FuelCostsManager.lua
-- #34: a shared setting change in multiplayer goes to the server, the server checks
-- the sender, applies it with its price effect, saves, and sends it to all players.
--
-- Two peers in one Lua state: a client and a server, each with its own manager,
-- settings, price engine and panel. The side is switched with g_server (nil on a
-- client), g_currentMission and g_FuelCostsManager, as the engine has them. Events
-- go over a stream (fc_net_env.lua) and run with the receiver's connection.
--
-- Through the REAL FuelSettingsPanel:requestChange, NetworkEvents.lua, and the real
-- FuelCostsManager:_broadcastPrice. Before the fix the client panel changed only its
-- own copy and sent nothing, FuelSettingChangeEvent:run returned on the server
-- (inverted getIsServer check), execute was empty, and FuelSettingSyncEvent:run was
-- empty.

local warnings = {}
FuelLogger = {
    info = function() end, debug = function() end, error = function() end,
    warning = function(fmt, ...) warnings[#warnings + 1] = string.format(fmt, ...) end,
}
FuelNetworkSyncBridge = { active = false, syncNow = function() return false end }

local function user(master) return { getIsMasterUser = function() return master end } end

local function makePeer(diesel)
    local settings = FuelSettings.new()
    local mgr = setmetatable({ settings = settings, priceEngine = FuelPriceEngine.new(settings), saves = 0 }, FuelCostsManager)
    function mgr:save() self.saves = self.saves + 1 end
    mgr.settingsPanel = FuelSettingsPanel.new(mgr)
    mgr.fillTypes = FcNet.fillTypes(diesel, 0.50)
    return mgr
end

-- A multiplayer mission seen from one peer: the local user is localUser.
local function mpMission(localUser)
    return {
        missionDynamicInfo = { isMultiplayer = true },
        playerUserId = 1,
        userManager = {
            getUserByUserId = function(_, id) return localUser end,
            getUserByConnection = function(_, conn) return conn and conn.user or nil end,
        },
        hud = { showBlinkingWarning = function() end },
    }
end

local serverMgr = makePeer(1.00)
local clientMgr = makePeer(1.00)
local serverMission = mpMission(user(true))   -- the host or a dedicated server
local clientMission = mpMission(user(true))   -- a client whose player is a master user
local srv = FcNet.server()
local toServer = FcNet.connection(true)       -- the client's connection to its server

local function asServer()
    g_server, g_client = srv, nil
    g_currentMission, g_FuelCostsManager = serverMission, serverMgr
    g_fillTypeManager = serverMgr.fillTypes
end
local function asClient()
    g_server, g_client = nil, { getServerConnection = function() return toServer end }
    g_currentMission, g_FuelCostsManager = clientMission, clientMgr
    g_fillTypeManager = clientMgr.fillTypes
end
local function sentOf(list, name)
    local out = {}
    for _, e in ipairs(list) do if FcNet.className(e) == name then out[#out + 1] = e end end
    return out
end
-- Deliver every broadcast of the server to the client, then clear them.
local function deliverBroadcasts()
    local list = srv.broadcasts
    srv.broadcasts = {}
    asClient()
    for _, e in ipairs(list) do FcNet.deliver(e, toServer) end
end

-- Both peers start on the same price: the server computes it (the monthly price model,
-- Realistic: the map price 1.00 x F), the client takes what the server sends.
asServer(); serverMgr.priceEngine:recompute(nil); serverMgr.priceEngine:applyToFillTypes()
local P0 = serverMgr.priceEngine.currentPrice
asClient(); clientMgr:onPriceSync(P0, serverMgr.priceEngine.factor, P0, 0)

-- ---------------------------------------------------------------------------
-- GROUP A: a master user on a client changes Difficulty to Hardcore
-- ---------------------------------------------------------------------------
asClient()
clientMgr.settingsPanel:requestChange("difficulty", 3)
local changes = sentOf(toServer.sent, "FuelSettingChangeEvent")
T.eq("FC34 A1 the client sends one change event to the server", #changes, 1)
T.eq("FC34 A2 for the difficulty", changes[1] and changes[1].settingId, "difficulty")
T.eq("FC34 A3 the client does not apply it on its own", clientMgr.settings.difficulty, 2)
T.eq("FC34 A4 the client does not save a shared change", clientMgr.saves, 0)
T.near("FC34 A5 the client price does not move on its own", clientMgr.priceEngine.currentPrice, P0, 1e-9)

asServer()
local fromAdmin = FcNet.connection(false, user(true))
if changes[1] ~= nil then FcNet.deliver(changes[1], fromAdmin) end
T.eq("FC34 A6 the server applies the admin's change", serverMgr.settings.difficulty, 3)
T.near("FC34 A7 the server price follows (Realistic 1.0 to Hardcore 1.5, F unchanged)", serverMgr.priceEngine.currentPrice, P0 * 1.5, 1e-9)
T.near("FC34 A8 the server DIESEL charge follows", serverMgr.fillTypes.types.DIESEL.pricePerLiter, P0 * 1.5, 1e-9)
T.eq("FC34 A9 the server saves once", serverMgr.saves, 1)
local syncs = sentOf(srv.broadcasts, "FuelSettingSyncEvent")
local prices = sentOf(srv.broadcasts, "FuelPriceSyncEvent")
T.eq("FC34 A10 the server sends the new value to all players", #syncs, 1)
T.eq("FC34 A11 and the new price", #prices, 1)
T.eq("FC34 A12 the admin's change sends nothing back to the admin alone", #fromAdmin.sent, 0)

deliverBroadcasts()
T.eq("FC34 A13 the client takes the server's value", clientMgr.settings.difficulty, 3)
T.near("FC34 A14 the client takes the server's price", clientMgr.priceEngine.currentPrice, P0 * 1.5, 1e-6)
T.near("FC34 A15 the client DIESEL shows it", clientMgr.fillTypes.types.DIESEL.pricePerLiter, P0 * 1.5, 1e-6)
T.eq("FC34 A16 the client still has not saved", clientMgr.saves, 0)

-- Price Volatility, a second integer setting, over the wire. (Base Fuel Price, the float
-- that this row used to send, no longer exists: the monthly price model removed it.)
toServer.sent = {}
clientMgr.settingsPanel:requestChange("priceVolatility", 1)
asServer()
if toServer.sent[1] ~= nil then FcNet.deliver(toServer.sent[1], fromAdmin) end
T.eq("FC34 A17 the server applies a second integer value", serverMgr.settings.priceVolatility, 1)
T.near("FC34 A18 the server price is the map price x difficulty x F, with the F of the new weight", serverMgr.priceEngine.currentPrice, 1.0 * 1.5 * serverMgr.priceEngine.factor, 1e-9)
deliverBroadcasts()
T.eq("FC34 A19 the client takes the integer value", clientMgr.settings.priceVolatility, 1)
T.near("FC34 A20 and the server's price", clientMgr.priceEngine.currentPrice, serverMgr.priceEngine.currentPrice, 1e-6)

-- A bool: one value event. With the monthly price model every shared change goes through
-- FuelCostsManager:onPriceSettingChanged, which sends the price once (market shocks weight F).
toServer.sent = {}
clientMgr.settingsPanel:requestChange("marketShocks", false)
asServer()
if toServer.sent[1] ~= nil then FcNet.deliver(toServer.sent[1], fromAdmin) end
T.eq("FC34 A21 the server applies a bool value", serverMgr.settings.marketShocks, false)
T.eq("FC34 A22 one value event", #sentOf(srv.broadcasts, "FuelSettingSyncEvent"), 1)
T.eq("FC34 A23 one price event for a shared change, never two", #sentOf(srv.broadcasts, "FuelPriceSyncEvent"), 1)
deliverBroadcasts()
T.eq("FC34 A24 the client takes the bool value", clientMgr.settings.marketShocks, false)

-- ---------------------------------------------------------------------------
-- GROUP B: the server refuses what it must not apply
-- ---------------------------------------------------------------------------
asServer()
local savesBefore = serverMgr.saves
local function refused(label, settingId, valueStr, conn)
    warnings = {}
    local before = serverMgr.settings[settingId]
    local ev = FuelSettingChangeEvent.new(settingId, valueStr)
    FcNet.deliver(ev, conn or fromAdmin)
    T.eq(label .. ": value kept", serverMgr.settings[settingId], before)
    T.eq(label .. ": nothing sent", #srv.broadcasts, 0)
    T.ok(label .. ": a warning in the log", #warnings > 0, "no warning")
end
refused("FC34 B1 a player who is not an admin", "difficulty", "1", FcNet.connection(false, user(false)))
refused("FC34 B2 a connection with no user", "difficulty", "1", FcNet.connection(false, nil))
refused("FC34 B3 a localOnly setting", "hudPosition", "3")
refused("FC34 B4 an unknown setting", "noSuchSetting", "1")
refused("FC34 B5 difficulty out of range", "difficulty", "7")
refused("FC34 B6 difficulty not a whole number", "difficulty", "2.5")
refused("FC34 B7 volatility zero", "priceVolatility", "0")
refused("FC34 B8 text for a number", "difficulty", "abc")
refused("FC34 B9 text for a bool", "enabled", "yes")
refused("FC34 B10 base price above the range", "baseFuelPrice", "50")
refused("FC34 B11 base price not a number", "baseFuelPrice", "nan")
refused("FC34 B12 base price infinite", "baseFuelPrice", "1e999")
T.eq("FC34 B13 no refused change was saved", serverMgr.saves, savesBefore)

-- A change event that arrives on a client is never applied there, even when the
-- client's user manager names a master user for its server connection.
asClient()
local clientDiff, clientSaves = clientMgr.settings.difficulty, clientMgr.saves
FcNet.deliver(FuelSettingChangeEvent.new("difficulty", "1"), FcNet.connection(true, user(true)))
T.eq("FC34 B14 a client does not apply a change event", clientMgr.settings.difficulty, clientDiff)
T.eq("FC34 B15 and does not save", clientMgr.saves, clientSaves)

-- ---------------------------------------------------------------------------
-- GROUP C: the host (or single player) changes a setting in its own panel
-- ---------------------------------------------------------------------------
asServer()
local sentBefore = #toServer.sent
serverMgr.settingsPanel:requestChange("seasonalEffects", false)
T.eq("FC34 C1 the host applies at once", serverMgr.settings.seasonalEffects, false)
T.eq("FC34 C2 the host sends no change event", #toServer.sent, sentBefore)
T.eq("FC34 C3 the host sends the value to the players", #sentOf(srv.broadcasts, "FuelSettingSyncEvent"), 1)
deliverBroadcasts()
T.eq("FC34 C4 the client takes the host's value", clientMgr.settings.seasonalEffects, false)
asServer()
serverMgr.settingsPanel:requestChange("difficulty", 1)
T.near("FC34 C5 the host price reprices at once (Simple 0.6 x F)", serverMgr.priceEngine.currentPrice, 0.60 * serverMgr.priceEngine.factor, 1e-9)
T.eq("FC34 C6 and is sent", #sentOf(srv.broadcasts, "FuelPriceSyncEvent"), 1)
deliverBroadcasts()
T.near("FC34 C7 the client follows the host's price", clientMgr.priceEngine.currentPrice, serverMgr.priceEngine.currentPrice, 1e-6)

-- ---------------------------------------------------------------------------
-- GROUP D: the mod is disabled: every player gets the map prices back
-- ---------------------------------------------------------------------------
asServer()
serverMgr.settingsPanel:requestChange("enabled", false)
T.near("FC34 D1 server DIESEL back to the map price", serverMgr.fillTypes.types.DIESEL.pricePerLiter, 1.00, 1e-9)
deliverBroadcasts()
T.eq("FC34 D2 the client takes enabled = false", clientMgr.settings.enabled, false)
T.near("FC34 D3 client DIESEL back to the map price", clientMgr.fillTypes.types.DIESEL.pricePerLiter, 1.00, 1e-9)
T.near("FC34 D4 client DEF back to the map price", clientMgr.fillTypes.types.DEF.pricePerLiter, 0.50, 1e-9)

-- ---------------------------------------------------------------------------
-- GROUP E: what a client does with a value event
-- ---------------------------------------------------------------------------
asClient()
FcNet.deliver(FuelSettingSyncEvent.new("hudPosition", 4), toServer)
T.eq("FC34 E1 a client ignores a localOnly value from the server", clientMgr.settings.hudPosition, 1)
FcNet.deliver(FuelSettingSyncEvent.new("difficulty", 9), toServer)
T.eq("FC34 E2 a client ignores a value out of range", clientMgr.settings.difficulty, 1)
asServer()
local hostDebug = serverMgr.settings.debugMode
FcNet.deliver(FuelSettingSyncEvent.new("debugMode", not hostDebug), FcNet.connection(false, user(true)))
T.eq("FC34 E3 the server never applies a value event", serverMgr.settings.debugMode, hostDebug)

-- ---------------------------------------------------------------------------
-- GROUP F: what stays as it was on a client
-- ---------------------------------------------------------------------------
asClient()
toServer.sent = {}
clientMgr.settingsPanel:requestChange("hudPosition", 2)
T.eq("FC34 F1 a localOnly setting applies on the client", clientMgr.settings.hudPosition, 2)
T.eq("FC34 F2 and is not sent", #toServer.sent, 0)
clientMission.userManager.getUserByUserId = function() return user(false) end
clientMgr.settingsPanel:requestChange("difficulty", 2)
T.eq("FC34 F3 a player who is not an admin sends nothing", #toServer.sent, 0)
T.eq("FC34 F4 and changes nothing", clientMgr.settings.difficulty, 1)

-- ---------------------------------------------------------------------------
-- GROUP G: every shared number setting has a range that the server checks
-- (FuelSettings:validate). A new number setting without one fails here.
-- ---------------------------------------------------------------------------
T.ok("FC34 G0 the value reader exists", type(FuelSettingChangeEvent.parseValue) == "function")
for _, def in ipairs(FuelSettingsSchema.definitions) do
    if not def.localOnly and def.type ~= "bool" and FuelSettingChangeEvent.parseValue ~= nil then
        T.eq("FC34 G " .. def.id .. " refuses a huge value", FuelSettingChangeEvent.parseValue(def.id, "1e9"), nil)
        T.eq("FC34 G " .. def.id .. " refuses a negative value", FuelSettingChangeEvent.parseValue(def.id, "-1e9"), nil)
        T.eq("FC34 G " .. def.id .. " takes its default", FuelSettingChangeEvent.parseValue(def.id, tostring(def.default)), def.default)
    end
end
