local ufcUtils = require("ufcPatch\\utilities\\ufcPatchUtils")

-- AJS-37 Viggen (Heatblur)
--
-- UFC layout:
--   Scratchpad chars : "IN" / "UT" (CK37 data in/out switch)
--   Scratchpad digits: the six CK37 data panel digits
--   Option 1         : CK37 data selector position (IDNR, TAKT, TID, ...)
--   Option 2         : master mode (FK, BER, NAV, ANF, SPA, LNAV, LP/O)
--   Option 3         : weapon selector / J/A valjare (SJO, RB75, RR, ...)
--   Option 4         : indicated airspeed, km/h
--   Option 5         : altitude in meters, radar (RHM) or barometric (LD)
--                      following the HOJD CI/SI switch
--
-- Sources (AJS37 clickabledata.lua and Input/joystick/default.lua):
--   CK37 digits      : list_indication(2), keys data1..data6
--   Master mode      : arg 209, 7 positions, step 1/6
--   Data selector    : arg 200, 7 positions, step 0.1 (0.0 - 0.6)
--   Data IN/UT switch: arg 201, 1 = IN, 0 = UT
--   Weapon selector  : arg 264, 6 positions, step 0.1 (0.0 - 0.5)
--   HOJD CI/SI       : arg 324, 1 = LD (baro), 0 = RHM (radar)

ufcPatchAJS37 = {}

-- Set true to log raw switch values to dcs.log (WWT) whenever they change.
-- Useful for verifying/calibrating the position tables below.
ufcPatchAJS37.debug = false

local ARG_MASTER_MODE = 209
local ARG_DATA_SELECTOR = 200
local ARG_DATA_IN_OUT = 201
local ARG_WEAPON_SELECTOR = 264
local ARG_ALT_SOURCE = 324
local ARG_WEAPON_INTERVAL = 265

-- How long option 3 shows the weapon interval after the interval knob moves.
local INTERVAL_SHOW_SECONDS = 2

-- Weapon interval selector (Siktningvaljare), index 0..10 (value * 10).
-- Values from the module's bindings: 0.0 = 60 m ... 1.0 = VÄ.
local WEAPON_INTERVAL = {
    [0] = "60M",
    [1] = "50M",
    [2] = "40M",
    [3] = "30M",
    [4] = "25M",
    [5] = "20M",
    [6] = "15M",
    [7] = "10M",
    [8] = "HO",   -- HÖ
    [9] = "RAKT",
    [10] = "VA",  -- VÄ
}

local lastIntervalIdx = nil
local intervalShowUntil = 0

-- Master mode selector, index 0..6 (value * 6)
local MASTER_MODES = {
    [0] = "FK",
    [1] = "BER",
    [2] = "NAV",
    [3] = "ANF",
    [4] = "SPA",
    [5] = "LNAV",
    [6] = "LP/O",
}

-- CK37 data selector, index 0..6 (value * 10)
-- The UFC cannot render Å/Ä, so ASCII substitutes are used.
local DATA_SELECTOR = {
    [0] = "IDNR", -- ID-NR
    [1] = "TAKT",
    [2] = "TID",
    [3] = "VIND", -- VIND/RUTA/MÅL
    [4] = "BANA", -- BANA/GRÄNS
    [5] = "REF",  -- REF/LOLA
    [6] = "AKT",  -- AKT POS
}

-- Weapon selector (J/A valjare), index 0..5 (value * 10). The knob can also
-- report -0.1 at the SJÖ end and 0.6 at the IR-RB end, confirmed in-sim.
local WEAPON_SELECTOR = {
    [-1] = "SJO", -- SJÖ/PLAN (end-stop reading)
    [0] = "SJO",  -- SJÖ/PLAN
    [1] = "RB75", -- RB75/MARK/DYK
    [2] = "RR",   -- LUFT/RR
    [3] = "AKAN", -- AKAN/JAKT
    [4] = "ATT",  -- ATTACK
    [5] = "IRRB", -- IR-RB
    [6] = "IRRB", -- IR-RB (end-stop reading)
}

local lastDebug = nil

local function lookup(tbl, value, steps)
    local index = math.floor(value * steps + 0.5)
    return tbl[index] or ("?" .. tostring(index)), index
end

local function getCK37Digits()
    local nav = ufcUtils.getDCSListIndication(2)
    if nav == nil then
        return ""
    end
    local digits = ""
    for i = 1, 6 do
        local d = nav["data" .. i]
        if d == nil or d == "" then
            d = " "
        end
        digits = digits .. d
    end
    return digits
end

-- Fit a non-negative number into a 4-character option window.
-- 10000 and above is shown in thousands, e.g. "12K".
local function fit4(value)
    local n = math.floor((value or 0) + 0.5)
    if n < 0 then
        n = 0
    end
    if n >= 10000 then
        return tostring(math.floor(n / 1000)) .. "K"
    end
    return tostring(n)
end

function ufcPatchAJS37.generateUFCData()
    local MainPanel = GetDevice(0)

    local masterRaw = MainPanel:get_argument_value(ARG_MASTER_MODE)
    local selectorRaw = MainPanel:get_argument_value(ARG_DATA_SELECTOR)
    local inOutRaw = MainPanel:get_argument_value(ARG_DATA_IN_OUT)
    local weaponRaw = MainPanel:get_argument_value(ARG_WEAPON_SELECTOR)
    local altSourceRaw = MainPanel:get_argument_value(ARG_ALT_SOURCE)

    local masterMode, masterIdx = lookup(MASTER_MODES, masterRaw, 6)
    local selector, selectorIdx = lookup(DATA_SELECTOR, selectorRaw, 10)
    local weapon, weaponIdx = lookup(WEAPON_SELECTOR, weaponRaw, 10)

    -- When the interval knob moves, option 3 shows the interval for a moment
    -- instead of the weapon selector. End-stop readings are clamped to 0..10.
    local intervalRaw = MainPanel:get_argument_value(ARG_WEAPON_INTERVAL)
    local intervalIdx = math.max(0, math.min(10, math.floor(intervalRaw * 10 + 0.5)))
    local now = (LoGetModelTime and LoGetModelTime()) or os.clock()
    if lastIntervalIdx ~= nil and intervalIdx ~= lastIntervalIdx then
        intervalShowUntil = now + INTERVAL_SHOW_SECONDS
    end
    lastIntervalIdx = intervalIdx
    local option3 = weapon
    if now < intervalShowUntil then
        option3 = WEAPON_INTERVAL[intervalIdx]
    end

    local inOut = (inOutRaw > 0.5) and "IN" or "UT"

    local baro = altSourceRaw > 0.5
    local altitude
    if baro then
        altitude = LoGetAltitudeAboveSeaLevel()
    else
        altitude = LoGetAltitudeAboveGroundLevel()
    end

    local speedKph = (LoGetIndicatedAirSpeed() or 0) * 3.6

    local digits = getCK37Digits()

    if ufcPatchAJS37.debug then
        -- Switch positions only: speed, altitude and digits change too often to log.
        local msg = string.format(
            "AJS37 master=%.3f(%d) selector=%.3f(%d) inOut=%.3f weapon=%.3f(%d) altSource=%.3f(%s) interval=%.3f(%d)",
            masterRaw, masterIdx, selectorRaw, selectorIdx, inOutRaw,
            weaponRaw, weaponIdx, altSourceRaw, baro and "LD" or "RHM", intervalRaw, intervalIdx)
        if msg ~= lastDebug then
            log.write("WWT", log.INFO, msg)
            lastDebug = msg
        end
    end

    return ufcUtils.buildSimAppProUFCPayload({
        scratchPadString1 = string.sub(inOut, 1, 1),
        scratchPadString2 = string.sub(inOut, 2, 2),
        scratchPadNumbers = digits,
        option1 = selector,
        option2 = masterMode,
        option3 = option3,
        option4 = fit4(speedKph),
        option5 = fit4(altitude),
        com1 = "",
        com2 = "",
    })
end

return ufcPatchAJS37
