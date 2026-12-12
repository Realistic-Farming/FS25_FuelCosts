--!load: tools/test/lua/f201_model_binding.lua, src/FuelCostsManager.lua, tools/test/lua/f201_boot.lua, tools/test/lua/fc_net_env.lua, src/config/Constants.lua, src/config/SettingsSchema.lua, src/settings/Settings.lua, src/FuelPriceEngine.lua, src/network/NetworkEvents.lua, src/FuelContextInput.lua, src/main.lua, src/main.lua
-- #33: a player who joins a server without NetworkSync gets the server's fuel price.
--
-- Through the REAL src/main.lua hooks and src/network/NetworkEvents.lua. The server
-- runs Mission00.load and loadMission00Finished, then the engine's join call
-- FSBaseMission.sendInitialClientState(mission, connection, user, farm) (decompiled
-- FSBaseMission.lua: onConnectionFinishedLoading calls it once for each joining
-- client, after setIsReadyForEvents(true)). The event goes over a stream to a client
-- whose own price engine and DIESEL fill type must take the server's price.
--
-- src/main.lua is loaded TWICE, as a live re-source in one game session does: the
-- join hook is installed once per session (FcJoinPriceHookInstalled), so every
-- "one price event" check below also proves that a re-source does not stack it.
--
-- Before the fix the server sent a joining connection nothing, the client sent a
-- request from loadMission00Finished, and FuelRequestSyncEvent:run returned on the
-- server (inverted getIsServer check), so no answer came either way.

-- The monthly model sends four values: the price of this month, F, last month's
-- price and the month counter k (FuelPriceSyncEvent, getSyncValues).
local function priceEngine(price, factor, previousPrice, k)
    local pe = FuelPriceEngine.new(FuelSettings.new())
    pe.currentPrice  = price
    pe.factor        = factor
    pe.previousPrice = previousPrice
    pe.k             = k
    return pe
end

local function mission()
    return { getIsClient = function() return true end, getIsServer = function() return true end, cancelLoading = false }
end

local function pricesSent(conn)
    local n = 0
    for _, e in ipairs(conn.sent) do
        if FcNet.className(e) == "FuelPriceSyncEvent" then n = n + 1 end
    end
    return n
end

-- ---------------------------------------------------------------------------
-- GROUP A: dedicated server without NetworkSync, a player joins
-- ---------------------------------------------------------------------------
g_server = FcNet.server()
g_client = nil
FuelNetworkSyncBridge.active = false
local serverMission = mission()
g_currentMission = serverMission
Mission00.load(serverMission)
local serverMgr = g_FuelCostsManager
serverMgr.priceEngine = priceEngine(1.85, 1.3, 1.60, 7)
Mission00.loadMission00Finished(serverMission)

T.eq("FC33 A0 the join hook is installed once per game session", FcJoinPriceHookInstalled, true)
local joinConn = FcNet.connection(false)   -- the server's connection to the joining client
FSBaseMission.sendInitialClientState(serverMission, joinConn, { id = 2 }, { farmId = 1 })
T.eq("FC33 A1 server sends one price event to the joining player", pricesSent(joinConn), 1)
T.eq("FC33 A2 and nothing else", #joinConn.sent, 1)
T.eq("FC33 A3 no broadcast to the other players", #g_server.broadcasts, 0)

-- The client receives it.
local joinEvent = joinConn.sent[1]
g_server = nil
g_fillTypeManager = FcNet.fillTypes(1.00, 0.50)
local clientMgr = setmetatable({ priceEngine = priceEngine(1.20, 1.0, 1.20, 0), settings = FuelSettings.new() }, { __index = FuelCostsManager })
g_FuelCostsManager = clientMgr
if joinEvent ~= nil then FcNet.deliver(joinEvent, FcNet.connection(true)) end
T.near("FC33 A4 client price is the server price", clientMgr.priceEngine.currentPrice, 1.85, 1e-6)
T.near("FC33 A5 client factor F", clientMgr.priceEngine.factor, 1.3, 1e-6)
T.eq("FC33 A6 client month counter k", clientMgr.priceEngine.k, 7)
T.near("FC33 A7 client DIESEL shows the server price", g_fillTypeManager.types.DIESEL.pricePerLiter, 1.85, 1e-6)
T.near("FC33 A8 client DEF follows DIESEL", g_fillTypeManager.types.DEF.pricePerLiter, 0.50 * 1.85, 1e-6)

-- A second player joins later: gets the price of that moment.
g_server = FcNet.server()
g_FuelCostsManager = serverMgr
serverMgr.priceEngine.currentPrice = 2.10
local joinConn2 = FcNet.connection(false)
FSBaseMission.sendInitialClientState(serverMission, joinConn2, { id = 3 }, { farmId = 2 })
T.eq("FC33 A9 a second joiner gets one price event", pricesSent(joinConn2), 1)
T.near("FC33 A10 with the price of that moment", joinConn2.sent[1] and joinConn2.sent[1].price, 2.10, 1e-6)
T.eq("FC33 A11 the first joiner gets nothing more", #joinConn.sent, 1)

-- ---------------------------------------------------------------------------
-- GROUP B: NetworkSync active: it carries the join price, the own event stays out
-- ---------------------------------------------------------------------------
FuelNetworkSyncBridge.active = true
local nsConn = FcNet.connection(false)
FSBaseMission.sendInitialClientState(serverMission, nsConn, { id = 4 }, { farmId = 1 })
T.eq("FC33 B1 with NetworkSync the server sends no own price event", #nsConn.sent, 0)
FuelNetworkSyncBridge.active = false

-- ---------------------------------------------------------------------------
-- GROUP C: the request event, if one comes in, is answered only by the server
-- ---------------------------------------------------------------------------
local reqFromClient = FcNet.connection(false)
FcNet.deliver(FuelRequestSyncEvent.new(), reqFromClient)
T.eq("FC33 C1 server answers a client's request with the price", pricesSent(reqFromClient), 1)
T.near("FC33 C2 the answer holds the current price", reqFromClient.sent[1] and reqFromClient.sent[1].price, 2.10, 1e-6)
local reqFromServer = FcNet.connection(true)
FcNet.deliver(FuelRequestSyncEvent.new(), reqFromServer)
T.eq("FC33 C3 a request that came in on a server connection gets no answer", #reqFromServer.sent, 0)

-- ---------------------------------------------------------------------------
-- GROUP E: listen server: the host is both server and client (g_server and
-- g_client set); a remote player joins and gets exactly one price event
-- ---------------------------------------------------------------------------
g_server = FcNet.server()
g_client = { getServerConnection = function() return FcNet.connection(true) end }
local remoteConn = FcNet.connection(false)
FSBaseMission.sendInitialClientState(serverMission, remoteConn, { id = 6 }, { farmId = 1 })
T.eq("FC33 E1 listen host sends one price event to the joining player", pricesSent(remoteConn), 1)
T.eq("FC33 E2 and nothing else", #remoteConn.sent, 1)
T.near("FC33 E3 with the host's price", remoteConn.sent[1] and remoteConn.sent[1].price, 2.10, 1e-6)
g_client = nil

-- ---------------------------------------------------------------------------
-- GROUP D: a client sends no request at loadMission00Finished and never sends
-- join state itself
-- ---------------------------------------------------------------------------
FSBaseMission.delete(serverMission)
T.eq("FC33 D1 server manager released", g_FuelCostsManager, nil)
g_server = nil
local toServer = FcNet.connection(true)
g_client = { getServerConnection = function() return toServer end }
local clientMission = mission()
g_currentMission = clientMission
Mission00.load(clientMission)
local ok, err = pcall(Mission00.loadMission00Finished, clientMission)
T.ok("FC33 D2 client loadMission00Finished runs to the end", ok, tostring(err))
T.eq("FC33 D3 client sends no request while it loads", #toServer.sent, 0)
T.eq("FC33 D4 client manager initialised", g_FuelCostsManager and g_FuelCostsManager.initialized, true)
g_FuelCostsManager.priceEngine = priceEngine(1.20, 1.0, 1.20, 0)
local otherConn = FcNet.connection(false)
FSBaseMission.sendInitialClientState(clientMission, otherConn, { id = 5 }, { farmId = 1 })
T.eq("FC33 D5 a client never sends join state", #otherConn.sent, 0)
FSBaseMission.delete(clientMission)
g_client = nil
