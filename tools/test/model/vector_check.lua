-- Independent Lua port of the month step, to check the test vector.
-- Usage: lua vector_check.lua
local M = 2147483647
local s = 12345
local function u() s = (s * 16807) % M; return s / M end
local SEASON = {0.03,0.03,0.03, 0,0,0, 0.02,0.02,0.02, -0.05,-0.05,-0.05}
local x, v, events = 0, 0, {}
local function shape(b, a) if a <= b then return a / b end return 0.5 ^ ((a - b) / 4) end
local out = {}
for k = 1, 24 do
  local u1,u2,u3,u4,u5,u6 = u(),u(),u(),u(),u(),u()
  local z = math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2)
  v = 0.45 * v + 0.018 * z
  x = 0.88 * x + v
  local keep = {}
  for _, e in ipairs(events) do
    e.a = e.a + 1
    if e.a <= e.b or shape(e.b, e.a) >= 0.05 then keep[#keep+1] = e end
  end
  events = keep
  local gate = true
  for _, e in ipairs(events) do
    if not (e.a > e.b and shape(e.b, e.a) < 0.5) then gate = false end
  end
  if gate and u3 < 0.20 then
    local m = 0.15 + u4 * 0.20
    if u5 >= 0.5 then m = -m end
    local b = 2 + math.min(math.floor(u6 * 3), 2)
    events[#events+1] = {m = m, b = b, a = 1}
  end
  local f = math.exp(x)
  for _, e in ipairs(events) do f = f * (1 + e.m * shape(e.b, e.a)) end
  f = f * (1 + SEASON[(k - 1) % 12 + 1])
  f = math.min(1.80, math.max(0.60, f))
  out[#out+1] = string.format("%.12f", f)
end
print(_VERSION)
print(table.concat(out, ", "))
print(string.format("x=%.12f v=%.12f", x, v))
