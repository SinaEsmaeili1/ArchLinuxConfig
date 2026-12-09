-- Automatic monitor layout.
--
-- Nothing here names a screen model or a resolution. Whatever is connected
-- (HDMI, DisplayPort, USB-C) is measured when it shows up and placed:
--
--   * the built-in panel (eDP*/LVDS*/DSI*) on the far left,
--   * every external screen to its right, in connector order,
--   * all bottom edges level, so the cursor crosses where the screens meet.
--
-- Mode and scale stay "preferred" / "auto": Hyprland picks them from the
-- screen's own EDID, and the positions are worked out from the logical size
-- that results (pixels / scale, swapped when the screen is rotated).
--
-- It re-runs on every plug and unplug, so a different monitor on the same
-- HDMI port gets its own correct layout with no editing.

local M = {}

local function is_builtin(name)
	return name:match("^eDP") or name:match("^LVDS") or name:match("^DSI")
end

local function logical_size(m)
	local w = m.width / m.scale
	local h = m.height / m.scale
	-- transforms 1, 3, 5, 7 are 90/270 degree rotations
	if m.transform % 2 == 1 then
		w, h = h, w
	end
	return math.floor(w + 0.5), math.floor(h + 0.5)
end

function M.apply()
	local screens = {}
	for _, m in ipairs(hl.get_monitors()) do
		if m.enabled ~= false and not m.mirror_of then
			local w, h = logical_size(m)
			table.insert(screens, { m = m, w = w, h = h, builtin = is_builtin(m.name) and true or false })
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
		hl.monitor({ output = s.m.name, mode = "preferred", position = pos, scale = "auto" })
		x = x + s.w
	end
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
