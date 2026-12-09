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
--
-- A scale or mode you set in the display settings app (nwg-displays) beats
-- the automatic one, and is remembered for that monitor (see below).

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
local function clean_scale(w, h, want, lo, hi)
	lo, hi = lo or MIN_SCALE, hi or MAX_SCALE
	local g = gcd(w, h)
	local best, best_err = 1, math.huge
	for k = math.max(1, math.floor(g / hi)), math.ceil(g / lo) do
		local s = g / k
		-- Wayland's fractional-scale protocol also counts in 1/120 steps.
		local steps = s * 120
		if s >= lo and s <= hi and math.abs(steps - math.floor(steps + 0.5)) < 1e-6 then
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

-- ---------------------------------------------------------------------------
-- Choices made in the display settings app (nwg-displays) win.
--
-- nwg-displays saves to monitors.lua by port name (HDMI-A-1), which would
-- wrongly carry one monitor's scale over to the next monitor on that port. So
-- whenever monitors.lua changes, its scale and mode are copied into
-- monitor_overrides.lua under the name of the monitor that was plugged in at
-- the time ("OTS DS321RMC"). That monitor gets that scale every time after;
-- any other monitor still gets the automatic one. To go back to automatic
-- for a monitor, delete its entry from monitor_overrides.lua.
-- ---------------------------------------------------------------------------

local HYPR_DIR = os.getenv("HOME") .. "/.config/hypr/"
local NWG_FILE = HYPR_DIR .. "monitors.lua"
local OVERRIDES_FILE = HYPR_DIR .. "monitor_overrides.lua"

local function read_file(path)
	local f = io.open(path, "r")
	if not f then
		return nil
	end
	local text = f:read("a")
	f:close()
	return text
end

-- The monitor's own name without its serial number (some monitors report a
-- different serial from one plug-in to the next).
local function monitor_key(m)
	local key = m.description or m.name
	if m.serial and m.serial ~= "" then
		local tail = " " .. m.serial
		if key:sub(-#tail) == tail then
			key = key:sub(1, -#tail - 1)
		end
	end
	return key
end

-- Run monitors.lua with a stand-in hl.monitor that only records what it asks for.
local function read_nwg(text)
	local specs = {}
	local env = { hl = { monitor = function(spec)
		if type(spec) == "table" and spec.output then
			specs[spec.output] = spec
		end
	end } }
	local chunk = load(text, "monitors.lua", "t", env)
	if chunk then
		pcall(chunk)
	end
	return specs
end

local function load_overrides()
	local text = read_file(OVERRIDES_FILE)
	local chunk = text and load(text, "monitor_overrides.lua", "t", {})
	local ok, data = false, nil
	if chunk then
		ok, data = pcall(chunk)
	end
	if not ok or type(data) ~= "table" then
		data = {}
	end
	data.monitors = data.monitors or {}
	return data
end

local function save_overrides(data)
	local lines = {
		"-- Written by monitor_layout.lua from what you saved in the display settings",
		"-- app. One entry per monitor; delete an entry to go back to automatic.",
		"return {",
		string.format("\tsource = %q,", data.source or ""),
		"\tmonitors = {",
	}
	local keys = {}
	for k in pairs(data.monitors) do
		table.insert(keys, k)
	end
	table.sort(keys)
	for _, k in ipairs(keys) do
		local o = data.monitors[k]
		table.insert(lines, string.format("\t\t[%q] = { scale = %s, mode = %q },", k, tostring(o.scale), o.mode or "preferred"))
	end
	table.insert(lines, "\t},")
	table.insert(lines, "}")
	local f = io.open(OVERRIDES_FILE, "w")
	if f then
		f:write(table.concat(lines, "\n") .. "\n")
		f:close()
	end
end

-- If the display settings app saved something new, remember it per monitor.
local function sync_overrides(monitors)
	local data = load_overrides()
	local text = read_file(NWG_FILE)
	if text and text ~= data.source then
		local specs = read_nwg(text)
		for _, m in ipairs(monitors) do
			local spec = specs[m.name]
			if spec and tonumber(spec.scale) then
				data.monitors[monitor_key(m)] = { scale = tonumber(spec.scale), mode = spec.mode }
			end
		end
		data.source = text
		save_overrides(data)
	end
	return data.monitors
end

function M.apply()
	local monitors = hl.get_monitors()
	local overrides = sync_overrides(monitors)
	local screens = {}
	for _, m in ipairs(monitors) do
		if m.enabled ~= false and not m.mirror_of then
			local builtin = is_builtin(m.name) and true or false
			local override = overrides[monitor_key(m)]
			local scale
			if override then
				-- Snap to the nearest scale Hyprland accepts, as Hyprland itself would.
				-- The automatic mode's 0.75-3 limits don't apply to your own choice.
				scale = clean_scale(m.width, m.height, override.scale, 0.25, 4)
			else
				scale = pick_scale(m, builtin)
			end
			local w = math.floor(m.width / scale + 0.5)
			local h = math.floor(m.height / scale + 0.5)
			-- transforms 1, 3, 5, 7 are 90/270 degree rotations
			if m.transform % 2 == 1 then
				w, h = h, w
			end
			local mode = override and override.mode or "preferred"
			table.insert(screens, { m = m, w = w, h = h, scale = scale, mode = mode, builtin = builtin })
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
		hl.monitor({ output = s.m.name, mode = s.mode, position = pos, scale = s.scale })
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
