-- fc_net_env.lua - network fixture for the FuelCosts event tests (#33, #34).
-- Loaded through --!load: before src/network/NetworkEvents.lua. Not a test file.
--
-- It gives the event classes what the engine gives them: Event.new, InitEventClass,
-- the stream read and write calls, and connections that record what they send.
-- FcNet.deliver runs an event the way the engine does: writeStream on the sender,
-- then a fresh object of the same class runs readStream on the receiver, with the
-- receiver's connection. Float32 values are rounded to single precision, as the
-- engine stream does, so a test cannot pass on a value the wire would not carry.

Event = Event or {}
function Event.new(mt) return setmetatable({}, mt) end
function InitEventClass(cls, name) cls.__fcNetClassName = name end

local function put(s, v) s.buf[#s.buf + 1] = v end
local function take(s)
    s.pos = s.pos + 1
    return s.buf[s.pos]
end
local function toFloat32(v)
    if string.pack ~= nil then return (string.unpack("<f", string.pack("<f", v))) end
    return v
end

function streamWriteFloat32(s, v) assert(type(v) == "number", "streamWriteFloat32 needs a number"); put(s, toFloat32(v)) end
function streamReadFloat32(s) return take(s) end
function streamWriteBool(s, v) assert(type(v) == "boolean", "streamWriteBool needs a boolean"); put(s, v) end
function streamReadBool(s) return take(s) end
function streamWriteInt8(s, v)
    assert(type(v) == "number" and v >= -128 and v <= 127 and math.floor(v) == v, "streamWriteInt8 out of range")
    put(s, v)
end
function streamReadInt8(s) return take(s) end
function streamWriteInt32(s, v)
    assert(type(v) == "number" and v >= -2147483648 and v <= 2147483647 and math.floor(v) == v, "streamWriteInt32 out of range")
    put(s, v)
end
function streamReadInt32(s) return take(s) end
function streamWriteString(s, v) assert(type(v) == "string", "streamWriteString needs a string"); put(s, v) end
function streamReadString(s) return take(s) end

FcNet = {}

-- A connection. isServer is what getIsServer() returns: true for a client's
-- connection to its server, false for the server's connection to a client.
function FcNet.connection(isServer, user)
    local c = { isServer = isServer, user = user, sent = {} }
    function c:getIsServer() return self.isServer end
    function c:getIsLocal() return false end
    function c:sendEvent(event) self.sent[#self.sent + 1] = event end
    return c
end

-- The class name an event was registered with (InitEventClass).
function FcNet.className(event)
    local mt = getmetatable(event)
    local cls = mt and mt.__index
    return cls and cls.__fcNetClassName or nil
end

-- Send event over the wire and run it on the receiving side, on receiverConnection.
function FcNet.deliver(event, receiverConnection)
    local s = { buf = {}, pos = 0 }
    event:writeStream(s, nil)
    local cls = getmetatable(event).__index
    local received = cls.emptyNew()
    received:readStream(s, receiverConnection)
    return received
end

-- A server that records its broadcasts.
function FcNet.server()
    local srv = { broadcasts = {} }
    function srv:broadcastEvent(event) self.broadcasts[#self.broadcasts + 1] = event end
    return srv
end

-- DIESEL and DEF fill types with the map prices.
function FcNet.fillTypes(diesel, def)
    local fts = { DIESEL = { name = "DIESEL", pricePerLiter = diesel }, DEF = { name = "DEF", pricePerLiter = def } }
    return {
        types = fts,
        getFillTypeByName = function(_, name) return fts[name] end,
    }
end

-- The engine's own join call (FSBaseMission.lua: sendInitialClientState sends the
-- base game's join state to the connection). Here it sends nothing, so a test sees
-- only what the mod adds to it.
FSBaseMission = FSBaseMission or {}
FSBaseMission.sendInitialClientState = FSBaseMission.sendInitialClientState
    or function(self, connection, user, farm) end
