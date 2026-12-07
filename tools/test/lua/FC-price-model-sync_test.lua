-- FC-price-model-sync_test.lua - checks 10 and 15 in tools/test/model/README.md.
--
-- 10: the sync carries 4 values (price, F, last month's price, month counter k) in
--     FuelPriceSyncEvent and in the NetworkSync bridge; a client shows the status from F; a
--     client flashes once per new k, and not on a resend, a join or a setting change.
-- 15: no HUD text, panel text, flash or sync value carries event size, direction, age or
--     months left.
--
--!load: tools/test/lua/fc_model_env.lua, src/config/Constants.lua, src/config/SettingsSchema.lua, src/settings/Settings.lua, src/settings/SettingsManager.lua, src/FuelPriceEngine.lua, src/FuelHUD.lua, src/ui/FuelSettingsPanel.lua, src/network/NetworkEvents.lua, src/FuelCostsManager.lua, src/integrations/FuelStateLedgerBridge.lua, src/integrations/FuelNetworkSyncBridge.lua, src/integrations/FuelSettingsHubBridge.lua

local EVENT = { m = 0.2913, b = 3, a = 2 }

local function server(ns)
    fcServer()
    fcResetFillTypes(1.50, 0.90)
    FILES = {}
    BROADCAST = {}
    local env = fcMission(8, 40, { dir = "s", mp = true })
    g_currentMission.networkSync = ns
    local mgr = fcManager()
    fcLoad(mgr)
    FuelNetworkSyncBridge.register(mgr)
    local pe = mgr.priceEngine
    pe:resetModel(5)
    pe.events = { { m = EVENT.m, b = EVENT.b, a = EVENT.a } }
    pe.x, pe.v = 0.02, 0.0
    mgr:onPriceSettingChanged()
    return mgr, env
end

local function client()
    fcClient()
    fcResetFillTypes(1.50, 0.90)
    FILES = {}
    fcMission(8, 40, { mp = true })
    g_currentMission.missionInfo.savegameDirectory = nil
    local mgr = fcManager()
    fcLoad(mgr)
    mgr.settings.difficulty = 3   -- the client's own copy differs from the server's (#34)
    local flashes = {}
    local orig = mgr.hud.flash
    mgr.hud.flash = function(self, msg, ...) flashes[#flashes + 1] = msg; return orig(self, msg, ...) end
    return mgr, flashes
end

local function payload(ev)
    STREAM = {}
    ev:writeStream(1, {})
    local out = {}
    for i, e in ipairs(STREAM) do out[i] = e end
    return out
end

-- ---- check 10: FuelPriceSyncEvent ---------------------------------------------------------
do
    local mgr, env = server(nil)
    local pe = mgr.priceEngine
    T.ok("a setting change broadcasts the price", #BROADCAST >= 1)
    BROADCAST = {}
    fcSetCalendar(env, 9, 41)
    mgr:update(16)
    T.eq("a month step broadcasts once", #BROADCAST, 1)
    local p = payload(BROADCAST[1])
    T.eq("the event carries 4 values", #p, 4)
    T.eq("value 1 is the price (float)", p[1][1] .. "=" .. tostring(p[1][2]), "f32=" .. tostring(pe.currentPrice))
    T.eq("value 2 is F (float)", p[2][1] .. "=" .. tostring(p[2][2]), "f32=" .. tostring(pe.factor))
    T.eq("value 3 is last month's price (float)", p[3][1] .. "=" .. tostring(p[3][2]), "f32=" .. tostring(pe.previousPrice))
    T.eq("value 4 is the month counter (int32)", p[4][1] .. "=" .. tostring(p[4][2]), "i32=" .. tostring(pe.k))
    local sent = BROADCAST[1]

    -- the client receives it
    local c, flashes = client()
    STREAM = {}
    sent:writeStream(1, {})
    local rx = FuelPriceSyncEvent.emptyNew()
    rx:readStream(1, { getIsServer = function() return true end })
    T.near("client: DIESEL = the synced price", FT_DIESEL.pricePerLiter, pe.currentPrice, 1e-12)
    T.near("client: DEF = DEF_map x P / D_map", FT_DEF.pricePerLiter, 0.90 * pe.currentPrice / 1.50, 1e-12)
    T.eq("client: no flash on the first sync (join)", #flashes, 0)

    -- status from F, not from the client's own difficulty setting
    c:onPriceSync(1.20, 0.78, 1.40, pe.k)
    T.eq("client: F 0.78 is cheap (the client's Hardcore copy would say otherwise)", c.priceEngine:getPriceStatus(), "cheap")
    c:onPriceSync(2.10, 1.27, 1.40, pe.k)
    T.eq("client: F 1.27 is expensive", c.priceEngine:getPriceStatus(), "expensive")
    c:onPriceSync(1.50, 1.00, 1.40, pe.k)
    T.eq("client: F 1.00 is normal", c.priceEngine:getPriceStatus(), "normal")
    T.eq("client: a resend with the same k gives no flash", #flashes, 0)
    c.settings.showNotifications = true
    c:onPriceSync(1.55, 1.03, 1.50, pe.k + 1)
    T.eq("client: a new k gives one flash", #flashes, 1)
    c:onPriceSync(1.55, 1.03, 1.50, pe.k + 1)
    c:onPriceSync(1.60, 1.06, 1.50, pe.k + 1)   -- a setting change on the server resends the same k
    T.eq("client: a resend or a setting change with the same k gives no flash", #flashes, 1)
    c:onPriceSync(1.60, 1.06, 1.55, pe.k + 2)
    T.eq("client: the next month flashes again", #flashes, 2)
    c.settings.showNotifications = false
    c:onPriceSync(1.60, 1.06, 1.55, pe.k + 3)
    T.eq("client: no flash with notifications off", #flashes, 2)
    T.eq("client: trend from this month against last month", c.priceEngine:getTrend(), "up")

    -- the server flashes its own step (single player) once
    local s2, env2 = server(nil)
    local sflash = {}
    local orig = s2.hud.flash
    s2.hud.flash = function(self, msg, ...) sflash[#sflash + 1] = msg; return orig(self, msg, ...) end
    s2:onPriceSettingChanged()
    T.eq("server: no flash on a setting change", #sflash, 0)
    fcSetCalendar(env2, 9, 41); s2:update(16)
    T.eq("server: one flash on a month step", #sflash, 1)
    fcSetCalendar(env2, 12, 44); s2:update(16)
    T.eq("server: one flash for a 3-month jump", #sflash, 2)
    -- the mod off and on again: a message only when months stepped while it was off,
    -- as a client shows it (its month counter is frozen while the mod is off)
    local function set(id, v) s2.settings[id] = v; s2:onPriceSettingChanged() end
    set("enabled", false)
    set("enabled", true)
    T.eq("server: off and on in the same month gives no flash", #sflash, 2)
    set("enabled", false)
    fcSetCalendar(env2, 1, 47); s2:update(16)
    T.eq("server: no flash for a month stepped while the mod is off", #sflash, 2)
    set("enabled", true)
    T.eq("server: on again after months off gives one flash", #sflash, 3)
    set("difficulty", 3)
    T.eq("server: a later setting change gives no flash", #sflash, 3)
    -- a save that loaded with the mod off (no setting change before the month steps)
    s2.settings.enabled = false
    fcSetCalendar(env2, 2, 48); s2:update(16)
    set("enabled", true)
    T.eq("server: loaded off, a month stepped, on again: one flash", #sflash, 4)
    -- a factor just under 1 prints +0%, not -0%
    local f0 = s2.priceEngine.factor
    s2.priceEngine.factor = 0.997
    s2:_notifyMonth()
    T.ok("message: a factor of 0.997 prints (+0%)", sflash[#sflash]:find("(+0%)", 1, true) ~= nil, sflash[#sflash])
    s2.priceEngine.factor = 0.9951
    s2:_notifyMonth()
    T.ok("message: a factor of 0.9951 prints (+0%)", sflash[#sflash]:find("(+0%)", 1, true) ~= nil, sflash[#sflash])
    s2.priceEngine.factor = 0.994
    s2:_notifyMonth()
    T.ok("message: a factor of 0.994 prints (-1%)", sflash[#sflash]:find("(-1%)", 1, true) ~= nil, sflash[#sflash])
    s2.priceEngine.factor = 0.995
    s2:_notifyMonth()
    T.ok("message: a factor of 0.995 prints (-1%)", sflash[#sflash]:find("(-1%)", 1, true) ~= nil, sflash[#sflash])
    s2.priceEngine.factor = 1.005
    s2:_notifyMonth()
    T.ok("message: a factor of 1.005 prints (+1%), the same size as 0.995", sflash[#sflash]:find("(+1%)", 1, true) ~= nil, sflash[#sflash])
    -- the Fuel tab: a factor just under 1 shows +0.0%, not -0.0%
    s2.priceEngine.factor = 0.9996
    local drawn = {}
    local panel = s2.settingsPanel
    local dr, dt = panel.drawRect, panel.drawText
    panel.drawRect = function() end
    panel.drawText = function(_, _x, _y, _s, text) drawn[#drawn + 1] = tostring(text) end
    panel:drawFuelTab()
    panel.drawRect, panel.drawText = dr, dt
    local vs
    for _, t in ipairs(drawn) do if t:find("vs normal", 1, true) then vs = t end end
    T.eq("panel: a factor of 0.9996 shows +0.0% vs normal", vs, "+0.0% vs normal")
    local function panelPct(f)
        s2.priceEngine.factor = f
        drawn = {}
        panel.drawRect = function() end
        panel.drawText = function(_, _x, _y, _s, text) drawn[#drawn + 1] = tostring(text) end
        panel:drawFuelTab()
        panel.drawRect, panel.drawText = dr, dt
        for _, t in ipairs(drawn) do if t:find("vs normal", 1, true) then return t end end
    end
    T.eq("panel: 1.0015 shows +0.2%", panelPct(1.0015), "+0.2% vs normal")
    T.eq("panel: 0.9985 shows -0.2%, the same size", panelPct(0.9985), "-0.2% vs normal")
    s2.priceEngine.factor = f0
    -- the server never applies a sync over its own state
    local key0 = fcStateKey(s2.priceEngine)
    local price0 = FT_DIESEL.pricePerLiter
    s2:onPriceSync(9.99, 6.0, 9.0, 999)
    T.eq("server: a sync does not overwrite the server's state", fcStateKey(s2.priceEngine), key0)
    T.eq("server: a sync does not overwrite the written price", FT_DIESEL.pricePerLiter, price0)
end

-- ---- check 10: the NetworkSync bridge ---------------------------------------------------------
do
    local reg = {}
    local ns = {
        registerModule = function(_, id, cb) reg.id = id; reg.cb = cb end,
        syncNow = function(_, id) reg.syncs = (reg.syncs or 0) + 1 end,
    }
    local mgr, env = server(ns)
    local pe = mgr.priceEngine
    T.ok("the bridge registered", reg.cb ~= nil)
    reg.syncs = 0
    fcSetCalendar(env, 9, 41)
    mgr:update(16)
    T.eq("a month step syncs through NetworkSync", reg.syncs, 1)
    T.eq("no own event when NetworkSync is active", #BROADCAST, 0)
    local arr = reg.cb.onWriteState()
    T.eq("NetworkSync carries 4 values", #arr, 4)
    T.eq("NetworkSync value 1 price", arr[1], pe.currentPrice)
    T.eq("NetworkSync value 2 F", arr[2], pe.factor)
    T.eq("NetworkSync value 3 last month's price", arr[3], pe.previousPrice)
    T.eq("NetworkSync value 4 k", arr[4], pe.k)
    local c, flashes = client()
    c.settings.showNotifications = true
    reg.cb.onReadState(arr)
    T.near("NetworkSync client: DIESEL = the synced price", FT_DIESEL.pricePerLiter, arr[1], 1e-12)
    T.eq("NetworkSync client: no flash on join", #flashes, 0)
    reg.cb.onReadState(arr)
    T.eq("NetworkSync client: no flash on a resend", #flashes, 0)
    reg.cb.onReadState({ arr[1], arr[2], arr[3], arr[4] + 1 })
    T.eq("NetworkSync client: one flash for a new k", #flashes, 1)
end

-- ---- check 15: no event internals on screen or on the wire ------------------------------------
do
    local mgr, env = server(nil)
    local pe = mgr.priceEngine
    local sflash = {}
    local orig = mgr.hud.flash
    mgr.hud.flash = function(self, msg, ...) sflash[#sflash + 1] = msg; return orig(self, msg, ...) end
    mgr.settings.showNotifications = true
    fcSetCalendar(env, 9, 41); mgr:update(16)
    DRAWN = {}
    mgr.hud:init()
    mgr.hud:draw()
    mgr.settingsPanel.activeTab = "fuel"
    mgr.settingsPanel:drawFuelTab()
    for _, s in ipairs(sflash) do DRAWN[#DRAWN + 1] = s end
    T.ok("something was drawn", #DRAWN >= 5, tostring(#DRAWN))
    local banned = { "surge", "slump", "shock", "event", "left", "peak", "spike", "dip", "build",
        string.format("%+.0f%%", EVENT.m * 100), string.format("%.0f%%", EVENT.m * 100) }
    local bad = {}
    for _, s in ipairs(DRAWN) do
        local low = string.lower(s)
        for _, b in ipairs(banned) do
            if string.find(low, b, 1, true) then bad[#bad + 1] = s .. " [" .. b .. "]" end
        end
    end
    T.eq("no drawn text or flash names the event", table.concat(bad, " | "), "")
    BROADCAST = {}
    mgr:onPriceSettingChanged()
    local p = payload(BROADCAST[1])
    local vals = {}
    for _, e in ipairs(p) do vals[#vals + 1] = e[2] end
    local leak = false
    for _, v in ipairs(vals) do
        for _, ev in ipairs(pe.events) do
            if v == ev.m or v == -ev.m or v == ev.a or v == ev.b or v == ev.b - ev.a then leak = true end
        end
    end
    T.eq("the sync payload is exactly price, F, last price, k", #vals, 4)
    T.ok("no sync value is an event size, age, build or months left", not leak,
        string.format("payload %s; event a=%d b=%d", table.concat(vals, ","), pe.events[1].a, pe.events[1].b))
end

-- ---- review finding: while disabled, clients get the price that is charged -------------------
do
    local mgr, env = server(nil)
    local pe = mgr.priceEngine
    local k0 = pe.k
    BROADCAST = {}
    -- the host changes it (the panel needs a master user in MP; the manager path is the same)
    mgr.settings.enabled = false; mgr:onPriceSettingChanged()
    T.eq("disable: one broadcast", #BROADCAST, 1)
    local p = payload(BROADCAST[1])
    T.eq("disable: the client is sent the map price", p[1][2], 1.50)
    T.eq("disable: F 1", p[2][2], 1.0)
    T.eq("disable: k unchanged", p[4][2], k0)
    BROADCAST = {}
    for d = 41, 44 do fcSetCalendar(env, d % 12 + 1, d); mgr:update(16) end
    T.ok("disabled: the market still steps", pe.k > k0)
    T.eq("disabled: no broadcast for months nobody pays", #BROADCAST, 0)
    local w = { mgr:getSyncValues() }
    T.eq("disabled: a joining client gets the map price", w[1], 1.50)
    T.eq("disabled: a joining client gets the last enabled k", w[4], k0)
    BROADCAST = {}
    mgr.settings.enabled = true; mgr:onPriceSettingChanged()
    local q = payload(BROADCAST[1])
    T.eq("enabled again: the model price is sent", q[1][2], pe.currentPrice)
    T.eq("enabled again: the current k is sent", q[4][2], pe.k)
    -- the client: no flash at the disable, one flash at the enable
    local c, flashes = client()
    c.settings.showNotifications = true
    c:onPriceSync(1.71, 1.14, 1.60, k0)
    c:onPriceSync(1.50, 1.0, 1.50, k0)
    T.near("client: the map price after the disable", FT_DIESEL.pricePerLiter, 1.50, 1e-12)
    T.eq("client: no flash at the disable", #flashes, 0)
    c:onPriceSync(q[1][2], q[2][2], q[3][2], q[4][2])
    T.eq("client: one flash at the enable", #flashes, 1)
end

-- ---- review finding: a price of 0 or nil is never written on a client --------------------------
do
    local c = client()
    c:onPriceSync(1.66, 1.1, 1.6, 3)
    c:onPriceSync(0, 1, 0, 4)
    T.near("client: a price of 0 is ignored", FT_DIESEL.pricePerLiter, 1.66, 1e-12)
    c:onPriceSync(nil, 1, 0, 4)
    T.near("client: a nil price is ignored", FT_DIESEL.pricePerLiter, 1.66, 1e-12)
    BROADCAST = {}
    fcServer()
    local mgr = fcManager()   -- no init: no price yet
    mgr:_broadcastPrice()
    T.eq("server without a price: nothing is sent", #BROADCAST, 0)
end

-- ---- third review pass ------------------------------------------------------------------------
do
    -- a save loaded with the mod disabled: k stays frozen for clients while the market steps
    local mgr, env = server(nil)
    mgr.lastEnabledK = nil
    mgr.settings.enabled = false
    local k0 = mgr.priceEngine.k
    local first = { mgr:getSyncValues() }
    for d = 41, 44 do fcSetCalendar(env, d % 12 + 1, d); mgr:update(16) end
    local later = { mgr:getSyncValues() }
    T.ok("loaded disabled: the market steps", mgr.priceEngine.k > k0)
    T.eq("loaded disabled: k sent stays frozen", later[4], first[4])
    -- a client's own enabled copy does not switch its display to the map price
    local c = client()
    c:onPriceSync(1.71, 1.14, 1.60, 3)
    c.settings.enabled = false
    T.near("client with its own copy off: display stays the synced price", c.priceEngine:getDisplayPrice(), 1.71, 1e-9)
    T.eq("client with its own copy off: status from the synced F", c.priceEngine:getShownFactor(), 1.14)
end
