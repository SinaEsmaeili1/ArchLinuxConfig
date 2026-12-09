-- Automatic monitor layout and scale.
--
-- Nothing here names a screen model or a resolution. Whatever is connected
-- (HDMI, DisplayPort, USB-C) is measured when it shows up:
--
--   * scale comes from the screen's real pixel density (its pixels divided by
--     the physical size it reports), not from its resolution alone. Hyprland's
--     own "auto" gives every 1080p screen 1.0, so a 32" 1080p monitor came out
--     huge. Here a 32" 1080p gets 0.75 and a 24" 1080p stays 1.0, and the
--     laptop panel gets 1.6.
--   * the built-in panel (eDP*/LVDS*/DSI*) goes on the far left, every external
--     screen to its right in connector order, all bottom edges level.
--
-- It re-runs on every plug and unplug, so a different monitor on the same
-- HDMI port gets its own scale and position with no editing.

local M = {}

-- How many logical pixels per inch things should come out at. The laptop is
-- held closer than a desk monitor, so it gets more.
local TARGET_PPI_BUILTIN = 120
local TARGET_PPI_EXTERNAL = 96
local MIN_SCALE, MAX_SCALE = 0.75, 3

local function is_builtin(name)
	return name:match("^eDP") or name:match("^LVDS") or name:match("^DSI")
end

local function gcd(a, b)
	while b ~= 0 do
		a, b = b, a % b
	end
	return a
end

-- Hyprland only accepts a scale that gives a whole number of logical pixels
-- both ways. With g = gcd(width, height), those scales are exactly g / k for a
-- whole k, so pick the k closest to the wanted scale.
local function clean_scale(w, h, want)
	local g = gcd(w, h)
	local best, best_err = 1, math.huge
	for k = math.max(1, math.floor(g / MAX_SCALE)), math.ceil(g / MIN_SCALE) do
		local s = g / k
		-- Wayland's fractional-scale protocol also counts in 1/120 steps.
		local steps = s * 120
		if s >= MIN_SCALE and s <= MAX_SCALE and math.abs(steps - math.floor(steps + 0.5)) < 1e-6 then
			local err = math.abs(s - want)
			if err < best_err then
				best, best_err = s, err
			end
		end
	end
	return best
end

local function pick_scale(m, builtin)
	local mm_w, mm_h = m.physical_width or 0, m.physical_height or 0
	-- Projectors and some TVs report 0 or a nonsense size: keep 1.0 there.
	if mm_w < 100 or mm_h < 60 then
		return 1
	end
	local diag_px = math.sqrt(m.width ^ 2 + m.height ^ 2)
	local diag_in = math.sqrt(mm_w ^ 2 + mm_h ^ 2) / 25.4
	local ppi = diag_px / diag_in
	local target = builtin and TARGET_PPI_BUILTIN or TARGET_PPI_EXTERNAL
	return clean_scale(m.width, m.height, ppi / target)
end

function M.apply()
	local screens = {}
	for _, m in ipairs(hl.get_monitors()) do
		if m.enabled ~= false and not m.mirror_of then
			local builtin = is_builtin(m.name) and true or false
			local scale = pick_scale(m, builtin)
			local w = math.floor(m.width / scale + 0.5)
			local h = math.floor(m.height / scale + 0.5)
			-- transforms 1, 3, 5, 7 are 90/270 degree rotations
			if m.transform % 2 == 1 then
				w, h = h, w
			end
			table.insert(screens, { m = m, w = w, h = h, scale = scale, builtin = builtin })
		end
	end

	table.sort(screens, function(a, b)
		if a.builtin ~= b.builtin then
			return a.builtin
		end
		return a.m.name < b.m.name
	end)

	local tallest = 0
	for _, s in ipairs(screens) do
		tallest = math.max(tallest, s.h)
	end

	local x = 0
	for _, s in ipairs(screens) do
		local pos = string.format("%dx%d", x, tallest - s.h)
		hl.monitor({ output = s.m.name, mode = "preferred", position = pos, scale = s.scale })
		x = x + s.w
	end

	M.wake_external_later()
end

-- Some monitors (the OTS DS321RMC on HDMI) stay dark after a modeset even
-- though Hyprland and the driver say the output is on. Switching the output
-- off and on again once things have settled brings the picture back, so do
-- that for every external screen after each layout change.
local wake_timer

function M.wake_external_later()
	if wake_timer then
		wake_timer:set_enabled(false)
	end
	wake_timer = hl.timer(function()
		for _, m in ipairs(hl.get_monitors()) do
			if not is_builtin(m.name) then
				hl.dispatch(hl.dsp.dpms({ action = "off", monitor = m.name }))
			end
		end
		hl.timer(function()
			for _, m in ipairs(hl.get_monitors()) do
				if not is_builtin(m.name) then
					hl.dispatch(hl.dsp.dpms({ action = "on", monitor = m.name }))
				end
			end
		end, { timeout = 1500, type = "oneshot" })
	end, { timeout = 2000, type = "oneshot" })
end

-- On plug-in, wait before re-arranging. The hotplug itself already does a
-- modeset on the new screen; sending a second one while its first frame is
-- still in flight is what left the NVIDIA HDMI output stuck on "no signal".
-- One timer is kept, so a burst of plug events gives one re-layout.
local pending

function M.apply_later()
	if pending then
		pending:set_enabled(false)
	end
	pending = hl.timer(M.apply, { timeout = 1500, type = "oneshot" })
end

return M
