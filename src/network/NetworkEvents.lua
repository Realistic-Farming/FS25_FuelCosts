-- =========================================================
-- FS25 Realistic Fuel Costs - NetworkEvents
-- =========================================================
-- Events:
--   FuelPriceSyncEvent      Server → Clients   price, F, last month's price and month counter k,
--                                              after each month step and each setting change
--   FuelSettingSyncEvent    Server → Clients   broadcast setting changes
--   FuelSettingChangeEvent  Client → Server    request a setting change (admin validated)
--   FuelRequestSyncEvent    Client → Server    request the price (the server also sends it on join)
-- =========================================================

-- -------------------------------------------------------
-- FuelPriceSyncEvent  (Server → Clients)
-- -------------------------------------------------------
FuelPriceSyncEvent = FuelPriceSyncEvent or {}
local FuelPriceSyncEvent_mt = Class(FuelPriceSyncEvent, Event)
InitEventClass(FuelPriceSyncEvent, "FuelPriceSyncEvent")

function FuelPriceSyncEvent.emptyNew()
    return Event.new(FuelPriceSyncEvent_mt)
end

-- Four values, none of which tells the future: the price of this month, F (the
-- price over normal), last month's price, and k (months stepped since the start).
function FuelPriceSyncEvent.new(price, factor, previousPrice, k)
    local self = FuelPriceSyncEvent.emptyNew()
    self.price         = price or 0
    self.factor        = factor or 1
    self.previousPrice = previousPrice or self.price
    self.k             = k or 0
    return self
end

function FuelPriceSyncEvent:writeStream(streamId, connection)
    streamWriteFloat32(streamId, self.price)
    streamWriteFloat32(streamId, self.factor)
    streamWriteFloat32(streamId, self.previousPrice)
    streamWriteInt32(streamId, self.k)
end

function FuelPriceSyncEvent:readStream(streamId, connection)
    self.price         = streamReadFloat32(streamId)
    self.factor        = streamReadFloat32(streamId)
    self.previousPrice = streamReadFloat32(streamId)
    self.k             = streamReadInt32(streamId)
    self:run(connection)
end

function FuelPriceSyncEvent:run(connection)
    if g_FuelCostsManager and g_FuelCostsManager.onPriceSync then
        g_FuelCostsManager:onPriceSync(self.price, self.factor, self.previousPrice, self.k)
        FuelLogger.debug("Price sync received: $%.4f/L", self.price)
    end
end

-- Server: send the current price to one client. Used when a player joins
-- (main.lua, FSBaseMission.sendInitialClientState) and to answer FuelRequestSyncEvent.
function FuelPriceSyncEvent.sendToConnection(connection)
    if g_FuelCostsManager and g_FuelCostsManager.getSyncValues then
        local price, factor, previousPrice, k = g_FuelCostsManager:getSyncValues()
        if price ~= nil then
            connection:sendEvent(FuelPriceSyncEvent.new(price, factor, previousPrice, k))
        end
    end
end

-- -------------------------------------------------------
-- FuelSettingChangeEvent  (Client → Server)
-- -------------------------------------------------------
FuelSettingChangeEvent = FuelSettingChangeEvent or {}
local FuelSettingChangeEvent_mt = Class(FuelSettingChangeEvent, Event)
InitEventClass(FuelSettingChangeEvent, "FuelSettingChangeEvent")

function FuelSettingChangeEvent.emptyNew()
    return Event.new(FuelSettingChangeEvent_mt)
end

function FuelSettingChangeEvent.new(settingId, value)
    local self = FuelSettingChangeEvent.emptyNew()
    self.settingId = settingId or ""
    self.value     = value
    return self
end

function FuelSettingChangeEvent.sendToServer(settingId, value)
    if g_server ~= nil then
        FuelSettingChangeEvent.execute(settingId, value)
    else
        g_client:getServerConnection():sendEvent(
            FuelSettingChangeEvent.new(settingId, value)
        )
    end
end

function FuelSettingChangeEvent:writeStream(streamId, connection)
    streamWriteString(streamId, self.settingId)
    streamWriteString(streamId, tostring(self.value))
end

function FuelSettingChangeEvent:readStream(streamId, connection)
    self.settingId = streamReadString(streamId)
    self.valueStr  = streamReadString(streamId)
    self:run(connection)
end

-- Read a shared setting value from its network text, by its type in the schema.
-- Returns nil for an unknown or localOnly id, for text that is not a value of
-- that type, and for a value out of range (one that FuelSettings:validate would change).
function FuelSettingChangeEvent.parseValue(settingId, valueStr)
    local def = FuelSettingsSchema.byId[settingId]
    if def == nil or def.localOnly then return nil end
    local value
    if def.type == "bool" then
        if valueStr == "true" then value = true elseif valueStr == "false" then value = false end
    else
        value = tonumber(valueStr)
        if value ~= nil and def.type == "int" and math.floor(value) ~= value then value = nil end
    end
    if value == nil then return nil end
    local probe = FuelSettings.new()
    probe[settingId] = value
    probe:validate()
    if probe[settingId] ~= value then return nil end
    return value
end

-- Server: apply a shared setting change, with its price effect, save it and send it to all players.
function FuelSettingChangeEvent.execute(settingId, valueStr)
    local mgr = g_FuelCostsManager
    if mgr == nil or mgr.settingsPanel == nil then return end
    local value = FuelSettingChangeEvent.parseValue(settingId, tostring(valueStr))
    if value == nil then
        FuelLogger.warning("Setting change refused: '%s' = '%s'", tostring(settingId), tostring(valueStr))
        return
    end
    mgr.settingsPanel:applySharedChange(settingId, value)
end

function FuelSettingChangeEvent:run(connection)
    -- Only the server applies a change, and only one that a client sent. On the
    -- server, the connection to a client returns false from getIsServer().
    if connection:getIsServer() then return end
    -- The same rule as the panel (FuelSettingsPanel:isAdmin): a master user.
    local userManager = g_currentMission and g_currentMission.userManager
    local user = userManager and userManager:getUserByConnection(connection)
    if user == nil or not user:getIsMasterUser() then
        FuelLogger.warning("Setting change from a player who is not an admin refused: '%s'", tostring(self.settingId))
        return
    end
    FuelSettingChangeEvent.execute(self.settingId, self.valueStr)
end

-- -------------------------------------------------------
-- FuelSettingSyncEvent  (Server → Clients)
-- -------------------------------------------------------
FuelSettingSyncEvent = FuelSettingSyncEvent or {}
local FuelSettingSyncEvent_mt = Class(FuelSettingSyncEvent, Event)
InitEventClass(FuelSettingSyncEvent, "FuelSettingSyncEvent")

function FuelSettingSyncEvent.emptyNew()
    return Event.new(FuelSettingSyncEvent_mt)
end

function FuelSettingSyncEvent.new(settingId, value)
    local self = FuelSettingSyncEvent.emptyNew()
    self.settingId = settingId or ""
    self.value     = value
    return self
end

function FuelSettingSyncEvent:writeStream(streamId, connection)
    streamWriteString(streamId, self.settingId)
    streamWriteString(streamId, tostring(self.value))
end

function FuelSettingSyncEvent:readStream(streamId, connection)
    self.settingId = streamReadString(streamId)
    self.valueStr  = streamReadString(streamId)
    self:run(connection)
end

function FuelSettingSyncEvent:run(connection)
    -- Only a client applies the server's value; the server already holds it.
    if g_server ~= nil then return end
    local mgr = g_FuelCostsManager
    if mgr == nil or mgr.settings == nil then return end
    local value = FuelSettingChangeEvent.parseValue(self.settingId, self.valueStr)
    if value == nil then return end
    mgr.settings[self.settingId] = value
    -- The server wrote the map prices back when the mod was disabled: do the same here.
    if self.settingId == "enabled" and not value and mgr.priceEngine then
        mgr.priceEngine:restoreOriginalPrices()
    end
end

-- -------------------------------------------------------
-- FuelRequestSyncEvent  (Client → Server)
-- -------------------------------------------------------
FuelRequestSyncEvent = FuelRequestSyncEvent or {}
local FuelRequestSyncEvent_mt = Class(FuelRequestSyncEvent, Event)
InitEventClass(FuelRequestSyncEvent, "FuelRequestSyncEvent")

function FuelRequestSyncEvent.emptyNew()
    return Event.new(FuelRequestSyncEvent_mt)
end

function FuelRequestSyncEvent.new()
    return FuelRequestSyncEvent.emptyNew()
end

function FuelRequestSyncEvent:writeStream(streamId, connection) end

function FuelRequestSyncEvent:readStream(streamId, connection)
    self:run(connection)
end

function FuelRequestSyncEvent:run(connection)
    -- Only the server answers. On the server, the connection to a client
    -- returns false from getIsServer().
    if connection:getIsServer() then return end
    -- Server responds to joining client with full price snapshot
    FuelPriceSyncEvent.sendToConnection(connection)
end

-- -------------------------------------------------------
-- Registration (called once after mission loads)
-- -------------------------------------------------------
function FuelNetworkEvents_Register()
    -- InitEventClass handles registration at file load time.
    -- This function remains as a load-confirmation signal.
    FuelLogger.info("Network events registered")
end
