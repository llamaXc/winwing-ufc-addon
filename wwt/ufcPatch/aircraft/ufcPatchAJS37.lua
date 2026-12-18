local ufcUtils = require("ufcPatch\\utilities\\ufcPatchUtils")

-- AJS-37 Viggen (Heatblur)
--
-- UFC layout:
--   Scratchpad chars : "IN" / "UT" (CK37 data in/out switch)
--   Scratchpad digits: the six CK37 data panel digits
--   Option 1         : master mode (FK, BER, NAV, ANF, SPA, LNAV, LP/O)
--   Option 2-4       : CK37 data selector position, one word per window
--                      (e.g. AKT / POS, REF / LOLA, VIND / RUTA / MAL)
--
-- Sources (from DCS-BIOS AJS37 definitions):
--   CK37 digits      : list_indication(2), keys data1..data6
--   Master mode      : arg 209, 7 positions, step 1/6
--   Data selector    : arg 200, 7 positions, step 0.1 (0.0 - 0.6)
--   Data IN/UT switch: arg 201, toggle

ufcPatchAJS37 = {}

-- Set true to log raw switch values to dcs.log (WWT) whenever they change.
-- Useful for verifying/calibrating the position tables below.
ufcPatchAJS37.debug = true

local ARG_MASTER_MODE = 209
local ARG_DATA_SELECTOR = 200
local ARG_DATA_IN_OUT = 201

-- Master mode selector, index 0..6 (value * 6)
-- TODO verify order in-sim
local MASTER_MODES = {
    [0] = {"FK"},
    [1] = {"BER"},
    [2] = {"NAV"},
    [3] = {"ANF"},
    [4] = {"SPA"},
    [5] = {"LNAV"},
    [6] = {"LP/O"},
}

-- CK37 data selector, index 0..6 (value * 10)
-- Each entry is up to three 4-char words for option windows 2-4.
-- The UFC cannot render Å/Ä, so ASCII substitutes are used.
-- TODO verify order in-sim
local DATA_SELECTOR = {
    [0] = {"VIND", "RUTA", "MAL"},
    [1] = {"TID"},
    [2] = {"TAKT"},
    [3] = {"REF", "LOLA"},
    [4] = {"AKT", "POS"},
    [5] = {"BANA", "GRNS"},
    [6] = {"ID", "NR"},
}

local lastDebug = nil

local function lookup(tbl, value, steps)
    local index = math.floor(value * steps + 0.5)
    return tbl[index] or {"?" .. tostring(index)}, index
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

function ufcPatchAJS37.generateUFCData()
    local MainPanel = GetDevice(0)

    local masterRaw = MainPanel:get_argument_value(ARG_MASTER_MODE)
    local selectorRaw = MainPanel:get_argument_value(ARG_DATA_SELECTOR)
    local inOutRaw = MainPanel:get_argument_value(ARG_DATA_IN_OUT)

    local masterMode, masterIdx = lookup(MASTER_MODES, masterRaw, 6)
    local selector, selectorIdx = lookup(DATA_SELECTOR, selectorRaw, 10)

    -- TODO verify which end is IN
    local inOut = (inOutRaw > 0.5) and "IN" or "UT"

    local digits = getCK37Digits()

    if ufcPatchAJS37.debug then
        local msg = string.format(
            "AJS37 master=%.3f(%d) selector=%.3f(%d) inOut=%.3f digits='%s'",
            masterRaw, masterIdx, selectorRaw, selectorIdx, inOutRaw, digits)
        if msg ~= lastDebug then
            log.write("WWT", log.INFO, msg)
            lastDebug = msg
        end
    end

    return ufcUtils.buildSimAppProUFCPayload({
        scratchPadString1 = string.sub(inOut, 1, 1),
        scratchPadString2 = string.sub(inOut, 2, 2),
        scratchPadNumbers = digits,
        option1 = masterMode[1],
        option2 = selector[1] or "",
        option3 = selector[2] or "",
        option4 = selector[3] or "",
        option5 = "",
        com1 = "",
        com2 = "",
    })
end

return ufcPatchAJS37
