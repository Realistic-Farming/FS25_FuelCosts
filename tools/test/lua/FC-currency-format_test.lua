-- FC-currency-format_test.lua - money shows in the game's currency, not a fixed "$".
--
-- Brief: fix-FuelCosts-currency-format (FC-T8, currency part). Every money text of the mod
-- goes in through its real entry: the fill flash and the monthly flash through
-- FuelCostsManager:update(dt) (the way FSBaseMission.update drives it), the HUD chip through
-- FuelHUD:draw(), the panel price through FuelSettingsPanel:draw().
--
-- g_i18n below copies the engine's I18N, so the test is no kinder than the game. The
-- mod builds the number itself (fixed decimals; formatMoney drops trailing zeros) and
-- takes from I18N what base game money text is made of: the sign, its place and the
-- separators. The expected texts are written out in full, not built with the mod's code.
--   * I18N:formatMoney (engine I18N.lua:403-413) puts the short sign in front when
--     prefixCurrencySymbol is true, joined by a non-breaking space (\194\160). It
--     applies no currency factor.
--   * I18N:getCurrencySymbol (I18N.lua:415-427): unit_euroShort / unit_poundShort /
--     unit_dollarShort by moneyUnit.
--   * thousandsGroupingChar and decimalSeparator: fields read from the language file
--     (I18N.lua:57-62); a German game uses "." and ",".
--   * getText of a key nobody defines returns "Missing '<key>' in l10n_en.xml" (I18N.lua:178-181).
-- The texts of the two flash keys are the English values of modDesc.xml;
-- tools/test/currency-format-check.mjs holds modDesc.xml to the same specifiers.
--
--!load: tools/test/lua/fc_model_env.lua, src/config/Constants.lua, src/config/SettingsSchema.lua, src/settings/Settings.lua, src/settings/SettingsManager.lua, src/FuelPriceEngine.lua, src/FuelHUD.lua, src/ui/FuelSettingsPanel.lua, src/network/NetworkEvents.lua, src/FuelCostsManager.lua, src/integrations/FuelStateLedgerBridge.lua, src/integrations/FuelNetworkSyncBridge.lua, src/integrations/FuelSettingsHubBridge.lua

local NBSP = "\194\160"
local GS_MONEY_EURO, GS_MONEY_DOLLAR, GS_MONEY_POUND = 1, 2, 3
local SYMBOL = { [GS_MONEY_EURO] = "€", [GS_MONEY_DOLLAR] = "$", [GS_MONEY_POUND] = "£" }
-- getCurrencySymbol(useShort): unit_euroShort and so on only when useShort is true, else the long
-- unit_euro text (I18N.lua:415-427). The long names here stand for those texts.
local LONG = { [GS_MONEY_EURO] = "Euro", [GS_MONEY_DOLLAR] = "Dollar", [GS_MONEY_POUND] = "Pound" }

local EN = {
    fc_notification_fill = "Fuelled %.0fL, %s",
    fc_notification_month = "Diesel this month: %s/L (%+.0f%%)",
    fc_notification_refueling = "Refueling...",
}

local function engineI18N(moneyUnit, grouping, decimal)
    local i = { moneyUnit = moneyUnit, thousandsGroupingChar = grouping or ",", decimalSeparator = decimal or "." }
    function i:getText(key) return EN[key] or key end
    function i:hasText(key) return EN[key] ~= nil end
    function i:getCurrencySymbol(useShort)
        local t = useShort and SYMBOL or LONG
        return t[self.moneyUnit] or t[GS_MONEY_DOLLAR]
    end
    return i
end

local function hasDollar(list)
    for _, t in ipairs(list) do if string.find(t, "$", 1, true) then return t end end
    return nil
end
local function find(list, needle)
    for _, t in ipairs(list) do if string.find(t, needle, 1, true) then return t end end
    return nil
end

-- The player in a tractor with a diesel tank.
FillType = FillType or {}
FillType.DIESEL = FillType.DIESEL or 32
local TANK = { fillType = FillType.DIESEL, fillLevel = 100 }
local TRACTOR = { spec_fillUnit = { fillUnits = { TANK } } }
TRACTOR.rootVehicle = TRACTOR
g_localPlayer = { getCurrentVehicle = function() return TRACTOR end }

local function newServer(i18n)
    g_i18n = i18n
    g_modEnvironments = nil
    fcServer()
    fcResetFillTypes(1.50, 0.90)
    FILES = {}
    local env = fcMission(8, 40)
    local mgr = fcManager()
    fcLoad(mgr)
    mgr.priceEngine:resetModel(7)
    mgr.settings.enabled = true
    mgr.settings.showNotifications = true
    mgr.settings.hudEnabled = true
    local flashes = {}
    local orig = mgr.hud.flash
    mgr.hud.flash = function(self, msg, ...) flashes[#flashes + 1] = msg; return orig(self, msg, ...) end
    return mgr, env, flashes
end

-- A station fill of `litres`, then 2 s of no change: the flash at the end of the session.
local function stationFill(mgr, litres)
    TANK.fillLevel = 100
    mgr:update(16)
    for _ = 1, 10 do
        TANK.fillLevel = TANK.fillLevel + litres / 10
        mgr:update(16)
    end
    for _ = 1, 140 do mgr:update(16) end
end

-- ---- (a) the fill flash, euro set -------------------------------------------------------
do
    local mgr, _, flashes = newServer(engineI18N(GS_MONEY_EURO, ".", ","))
    local price = mgr.priceEngine:getDisplayPrice()
    stationFill(mgr, 100)
    local last = flashes[#flashes]
    T.ok("a: the fill session ends with a flash", last ~= nil and last ~= "Refueling...", tostring(last))
    T.eq("a: the fill flash carries no \"$\" with euro set", hasDollar({ last or "" }), nil)
    T.eq("a: the price under test is 1.53", string.format("%.4f", price), "1.5300")
    T.eq("a: the fill flash shows the cost as the game's money text", last, "Fuelled 100L, €" .. NBSP .. "153,00")
    T.ok("a: the cost text is euro, in front, with the game's separator", string.find(last or "", "€" .. NBSP, 1, true) ~= nil, tostring(last))
end

-- ---- (a) the fill flash, dollar and pound set: the sign follows the setting -------------
do
    local mgr, _, flashes = newServer(engineI18N(GS_MONEY_POUND))
    stationFill(mgr, 40)
    T.ok("a: pound set: the fill flash shows the pound sign", find({ flashes[#flashes] or "" }, "£" .. NBSP) ~= nil, tostring(flashes[#flashes]))
    T.eq("a: pound set: no \"$\"", hasDollar({ flashes[#flashes] or "" }), nil)
    T.eq("a: pound set: the cost keeps its 2 decimals (40 L x price)", flashes[#flashes],
        "Fuelled 40L, £" .. NBSP .. "61.20")
    g_i18n.moneyUnit = GS_MONEY_DOLLAR   -- the setting changes in the session (I18N.lua:68)
    stationFill(mgr, 40)
    T.ok("a: dollar set later in the session: the next flash shows \"$\"", find({ flashes[#flashes] or "" }, "$" .. NBSP) ~= nil, tostring(flashes[#flashes]))
end

-- ---- (a) the console test message (FuelCostsTestNotif) shows the same money text --------
do
    local mgr, _, flashes = newServer(engineI18N(GS_MONEY_EURO))
    mgr:consoleTestNotif()
    T.eq("a: FuelCostsTestNotif flashes the fill text with the euro cost", flashes[#flashes], "Fuelled 50L, €" .. NBSP .. "60.00")
end

-- ---- (a) the monthly flash goes through the money formatter too -------------------------
do
    local mgr, env, flashes = newServer(engineI18N(GS_MONEY_EURO))
    fcSetCalendar(env, 9, 41)
    mgr:update(16)
    local last = flashes[#flashes] or ""
    T.ok("a: a month step flashes", #flashes == 1, tostring(#flashes))
    local want = "€" .. NBSP .. string.format("%.2f", mgr.priceEngine:getDisplayPrice())
    T.ok("a: the monthly flash shows the price as the game's money text", string.find(last, "Diesel this month: " .. want .. "/L (", 1, true) == 1, last)
end

-- ---- (b) the HUD chip and the panel price ------------------------------------------------
do
    local mgr = newServer(engineI18N(GS_MONEY_EURO, ".", ","))
    local price = mgr.priceEngine:getDisplayPrice()
    DRAWN = {}
    mgr.hud:draw()
    local want = "€" .. NBSP .. "1,5300/L"
    T.ok("b: the HUD chip drew", #DRAWN > 0, tostring(#DRAWN))
    T.eq("b: the HUD chip carries no \"$\" with euro set", hasDollar(DRAWN), nil)
    T.ok("b: the HUD chip shows the price as the game's money text", find(DRAWN, want) ~= nil, want .. " in " .. table.concat(DRAWN, " | "))

    mgr.settingsPanel:open()
    DRAWN = {}
    mgr.settingsPanel:draw()
    local wantPanel = "€" .. NBSP .. "1,5300 / L"
    T.ok("b: the panel drew", #DRAWN > 0, tostring(#DRAWN))
    T.eq("b: the panel carries no \"$\" with euro set", hasDollar(DRAWN), nil)
    T.ok("b: the panel shows the price as the game's money text", find(DRAWN, wantPanel) ~= nil, wantPanel)
end

-- ---- edge cases --------------------------------------------------------------------------
do
    -- the formatter's decimals and range, as the engine gives them
    g_i18n = engineI18N(GS_MONEY_EURO)
    T.eq("edge: 0 shows with its decimals and the sign", FuelConstants.formatMoney(0, 2), "€" .. NBSP .. "0.00")
    T.eq("edge: trailing zeros stay (fixed width)", FuelConstants.formatMoney(1.5, 4), "€" .. NBSP .. "1.5000")
    T.eq("edge: 4 decimals round", FuelConstants.formatMoney(1.54326, 4), "€" .. NBSP .. "1.5433")
    T.eq("edge: thousands are grouped", FuelConstants.formatMoney(1234567.891, 2), "€" .. NBSP .. "1,234,567.89")
    T.eq("edge: exactly 3 digits get no leading separator", FuelConstants.formatMoney(153, 2), "€" .. NBSP .. "153.00")
    T.eq("edge: 6 digits get no leading separator", FuelConstants.formatMoney(999999, 0), "€" .. NBSP .. "999,999")
    T.eq("edge: a nil value shows 0, no error", FuelConstants.formatMoney(nil, 2), "€" .. NBSP .. "0.00")
    T.eq("edge: a negative value keeps its minus after the sign", FuelConstants.formatMoney(-12.5, 2), "€" .. NBSP .. "-12.50")
    T.eq("edge: a value that rounds to 0 shows no minus", FuelConstants.formatMoney(-0.001, 2), "€" .. NBSP .. "0.00")
    T.eq("edge: 0 decimals: no separator", FuelConstants.formatMoney(61.2, 0), "€" .. NBSP .. "61")
    T.eq("edge: no decimals given: 2", FuelConstants.formatMoney(61.2), "€" .. NBSP .. "61.20")
    g_i18n = engineI18N(GS_MONEY_DOLLAR, " ", ",")
    T.eq("edge: a space as the thousands separator", FuelConstants.formatMoney(12345.5, 2), "$" .. NBSP .. "12 345,50")
    -- no formatter: the number with no sign, never "$"
    g_i18n = { getText = function(_, k) return EN[k] or k end }
    T.eq("edge: no currency sign function: the plain number", FuelConstants.formatMoney(1.5, 2), "1.50")
    g_i18n = { getText = function(_, k) return EN[k] or k end, getCurrencySymbol = function() error("boom") end }
    T.eq("edge: a sign function that fails: the plain number", FuelConstants.formatMoney(1500, 2), "1,500.00")
    g_i18n = nil
    T.eq("edge: no g_i18n: the plain number", FuelConstants.formatMoney(2, 4), "2.0000")

    -- a mod text that is missing: the engine returns "Missing '<key>' in l10n<suffix>.xml"
    -- (I18N.lua:178-181). The English fallback shows, with the money text, no "$"
    local i = engineI18N(GS_MONEY_EURO)
    function i:getText(key) return string.format("Missing '%s' in l10n%s.xml", key, "_en") end
    local mgr, env, flashes = newServer(i)
    stationFill(mgr, 10)
    local last = flashes[#flashes] or ""
    T.ok("edge: missing fill text: the English fallback with the euro text", string.find(last, "Fuelled 10L, €" .. NBSP, 1, true) == 1, last)
    fcSetCalendar(env, 9, 41); mgr:update(16)
    last = flashes[#flashes] or ""
    T.ok("edge: missing month text: the English fallback with the euro text", string.find(last, "Diesel this month: €" .. NBSP, 1, true) == 1, last)

    -- an old translation that still has the number specifier: no crash, no flash of garbage
    local o = engineI18N(GS_MONEY_EURO)
    function o:getText(key) if key == "fc_notification_fill" then return "Fuelled %.0fL %.2f" end return EN[key] or key end
    local m2, _, f2 = newServer(o)
    local okRun = pcall(stationFill, m2, 10)
    T.ok("edge: a fill text with a number specifier does not throw out of update", okRun)
    T.eq("edge: and shows no flash text with a raw specifier", find(f2, "%"), nil)
end
