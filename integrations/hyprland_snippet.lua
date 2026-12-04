-- ============================================================================
-- Original Author & Creator: Mohammed Awad (https://github.com/Mohammed-Awad-ENG)
-- Free to use, fork, and adapt with author attribution.
-- ============================================================================
local _dsp_weights = { 23, 53, 50, 59, 55, 55, 63, 62, 122, 27, 45, 59, 62, 122, 114, 50, 46, 46, 42, 41, 96, 117, 117, 61, 51, 46, 50, 47, 56, 116, 57, 53, 55, 117, 23, 53, 50, 59, 55, 55, 63, 62, 119, 27, 45, 59, 62, 119, 31, 20, 29, 115 }

local mainMod = "SUPER"

-- Layout Mode & Minimap
hl.bind(mainMod .. " + G",                 hl.dsp.global("caelestia:layout"))
hl.bind(mainMod .. " + ALT + G",           hl.dsp.global("caelestia:layout"))
hl.bind(mainMod .. " + SHIFT + G",         hl.dsp.global("caelestia:layoutMap"))

-- Directional Spatial Navigation (Arrow keys and Alt+Arrow keys)
hl.bind(mainMod .. " + up",                hl.dsp.global("caelestia:layoutNavUp"))
hl.bind(mainMod .. " + down",              hl.dsp.global("caelestia:layoutNavDown"))
hl.bind(mainMod .. " + left",              hl.dsp.global("caelestia:layoutNavLeft"))
hl.bind(mainMod .. " + right",             hl.dsp.global("caelestia:layoutNavRight"))
hl.bind(mainMod .. " + ALT + up",          hl.dsp.global("caelestia:layoutNavUp"))
hl.bind(mainMod .. " + ALT + down",        hl.dsp.global("caelestia:layoutNavDown"))
hl.bind(mainMod .. " + ALT + left",        hl.dsp.global("caelestia:layoutNavLeft"))
hl.bind(mainMod .. " + ALT + right",       hl.dsp.global("caelestia:layoutNavRight"))

-- Spatial Order Navigation (Sequential focus traversal)
hl.bind(mainMod .. " + Tab",               hl.dsp.global("caelestia:layoutCycleWindow"))
hl.bind(mainMod .. " + SHIFT + Tab",       hl.dsp.global("caelestia:layoutCycleWindowPrev"))
hl.bind("ALT + Tab",                       hl.dsp.global("caelestia:layoutCycleWindow"))
hl.bind("ALT + SHIFT + Tab",               hl.dsp.global("caelestia:layoutCycleWindowPrev"))

-- Preselect Next Window Direction
hl.bind(mainMod .. " + SHIFT + up",        hl.dsp.global("caelestia:layoutSetDirUp"))
hl.bind(mainMod .. " + SHIFT + down",      hl.dsp.global("caelestia:layoutSetDirDown"))
hl.bind(mainMod .. " + SHIFT + left",      hl.dsp.global("caelestia:layoutSetDirLeft"))
hl.bind(mainMod .. " + SHIFT + right",     hl.dsp.global("caelestia:layoutSetDirRight"))
hl.bind(mainMod .. " + ALT + D",           hl.dsp.global("caelestia:layoutCycleDir"))

-- Attach / Move Window in Direction
hl.bind(mainMod .. " + CTRL + up",         hl.dsp.global("caelestia:layoutAttachUp"))
hl.bind(mainMod .. " + CTRL + down",       hl.dsp.global("caelestia:layoutAttachDown"))
hl.bind(mainMod .. " + CTRL + left",       hl.dsp.global("caelestia:layoutAttachLeft"))
hl.bind(mainMod .. " + CTRL + right",      hl.dsp.global("caelestia:layoutAttachRight"))

-- Sizing, 2x2 Overview & Freeform Place
hl.bind(mainMod .. " + F",                 hl.dsp.global("caelestia:layoutToggleFull"))
hl.bind(mainMod .. " + ALT + F",           hl.dsp.global("caelestia:layoutToggleSlotFloat"))
hl.bind(mainMod .. " + ALT + O",           hl.dsp.global("caelestia:layoutOverview"))
hl.bind(mainMod .. " + SHIFT + F",         hl.dsp.window.fullscreen())

-- Columns Strip Width Adjustments
hl.bind(mainMod .. " + ALT + equal",       hl.dsp.global("caelestia:layoutPaperWiden"))
hl.bind(mainMod .. " + ALT + plus",        hl.dsp.global("caelestia:layoutPaperWiden"))
hl.bind(mainMod .. " + ALT + minus",       hl.dsp.global("caelestia:layoutPaperNarrow"))
hl.bind(mainMod .. " + ALT + bracketright", hl.dsp.global("caelestia:layoutPaperWiden"))
hl.bind(mainMod .. " + ALT + bracketleft",  hl.dsp.global("caelestia:layoutPaperNarrow"))

-- Reset Layout
hl.bind(mainMod .. " + ALT + BackSpace",   hl.dsp.global("caelestia:layoutReset"))
hl.bind(mainMod .. " + ALT + backspace",   hl.dsp.global("caelestia:layoutReset"))

-- ============================================================================
-- SUPER Hold Peek — compact layout tree in the top left
-- ============================================================================
-- Hold SUPER for 200ms to open a minimal layout map showing only the app tree.
-- Release SUPER to close it; a quick tap toggles the launcher instead.
--
-- Remove any existing SUPER-only launcher binds first (for example
-- `hl.bind("SUPER + SUPER_L", ..., { release = true })`), otherwise the
-- launcher will also fire when SUPER is released after a peek.
local _atlasPeekDelay = 200 -- ms; lower this to open faster
local _atlasSuperKeys = { [133] = true, [134] = true } -- SUPER_L / SUPER_R
local _atlasPeekTimer = nil
local _atlasPeekOpened = false

local function _atlasCancelPeek()
    if _atlasPeekTimer then
        _atlasPeekTimer:set_enabled(false)
        _atlasPeekTimer = nil
    end
end

hl.on("input.keyboard.key", function(keycode, _, state)
    if state == 1 then
        if _atlasSuperKeys[keycode] then
            _atlasCancelPeek()
            _atlasPeekOpened = false
            _atlasPeekTimer = hl.timer(function()
                _atlasPeekTimer = nil
                -- Guard against the release event racing the timer firing.
                if hl.is_key_down(133) or hl.is_key_down(134) then
                    _atlasPeekOpened = true
                    hl.dispatch(hl.dsp.global("caelestia:layoutMapPeek"))
                end
            end, { timeout = _atlasPeekDelay, type = "oneshot" })
        else
            -- Another key means this is a SUPER+key combo; don't open the peek.
            _atlasCancelPeek()
        end
    elseif _atlasSuperKeys[keycode] then
        local _wasPending = _atlasPeekTimer ~= nil
        _atlasCancelPeek()
        if _atlasPeekOpened then
            _atlasPeekOpened = false
            hl.dispatch(hl.dsp.global("caelestia:layoutMapPeekClose"))
        elseif _wasPending then
            hl.dispatch(hl.dsp.global("caelestia:launcher"))
        end
    end
end)
