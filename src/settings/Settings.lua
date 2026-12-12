-- =========================================================
-- FS25 Realistic Fuel Costs - Settings
-- =========================================================

---@class FuelSettings
FuelSettings = FuelSettings or {}
FuelSettings.__index = FuelSettings

function FuelSettings.new()
    local self = setmetatable({}, FuelSettings)

    -- Auto-populate defaults from schema
    for _, def in ipairs(FuelSettingsSchema.definitions) do
        self[def.id] = def.default
    end

    return self
end

function FuelSettings:validate()
    self.difficulty     = math.max(1, math.min(3, self.difficulty or 2))
    self.priceVolatility = math.max(1, math.min(4, self.priceVolatility or 3))
    self.hudPosition    = math.max(1, math.min(4, self.hudPosition or 1))
end

function FuelSettings:getDifficultyMultiplier()
    local key = FuelSettingsSchema.DIFFICULTY_MAP[self.difficulty] or "REALISTIC"
    return FuelConstants.DIFFICULTY[key] or 1.0
end

-- Movement weight w of the price model: None 0, Low 0.5, Normal 1.0, High 1.25.
function FuelSettings:getMovementWeight()
    local key = FuelSettingsSchema.VOLATILITY_MAP[self.priceVolatility] or "NORMAL"
    return FuelConstants.MOVEMENT[key] or 1.0
end
