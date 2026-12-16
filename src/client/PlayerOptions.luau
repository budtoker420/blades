--!strict
-- What the player's options mean for the game (StarterPlayerScripts.PlayerOptions):
-- their ranges, slider maths, how direction sensitivity picks a strike or a
-- guard from the mouse, how the first-person viewmodel keeps its size on
-- screen at any field of view, and when the mouse cursor is shown. Pure: no
-- instances, no clock; BladesClient and BladesMenu call it, and
-- tests/BladesMenu.luau checks it in Edit mode.

local PlayerOptions = {}

export type Range = { Default: number, Min: number, Max: number, Step: number }

PlayerOptions.Names = { "DirectionSensitivity", "FieldOfView" }

-- Used for any field Config.Options does not give (Step is ours: the slider's
-- smallest change, and one arrow-key or d-pad press).
PlayerOptions.Fallback = {
	DirectionSensitivity = { Default = 1, Min = 0.25, Max = 3, Step = 0.05 },
	FieldOfView = { Default = 70, Min = 60, Max = 130, Step = 1 },
} :: { [string]: Range }

-- The field of view never goes past this, whatever Config says.
PlayerOptions.MaxFieldOfView = 130

local function num(v: any): number?
	return if type(v) == "number" and v == v and v > -math.huge and v < math.huge then v else nil
end

-- The range of every option: Config.Options over the fallbacks, sane
-- (Min <= Default <= Max, a positive step) and the field of view capped.
function PlayerOptions.ranges(config: any): { [string]: Range }
	local given = if type(config) == "table" and type(config.Options) == "table" then config.Options else {}
	local out = {}
	for _, name in PlayerOptions.Names do
		local fb = PlayerOptions.Fallback[name]
		local g = if type(given[name]) == "table" then given[name] else {}
		local lo = num(g.Min) or fb.Min
		local hi = num(g.Max) or fb.Max
		if name == "FieldOfView" then
			hi = math.min(hi, PlayerOptions.MaxFieldOfView)
			lo = math.min(lo, hi)
		end
		if hi < lo then
			lo, hi = fb.Min, fb.Max
		end
		local step = num(g.Step) or fb.Step
		if step <= 0 then
			step = fb.Step
		end
		out[name] = { Min = lo, Max = hi, Default = math.clamp(num(g.Default) or fb.Default, lo, hi), Step = step }
	end
	return out
end

-- A value of the range: clamped, on a whole step from Min (the ends are
-- always reachable); not a number: the default.
function PlayerOptions.clamp(value: any, range: Range): number
	local v = num(value)
	if not v then
		return range.Default
	end
	v = math.clamp(v, range.Min, range.Max)
	if v >= range.Max then
		return range.Max
	end
	local steps = math.floor((v - range.Min) / range.Step + 0.5)
	local snapped = range.Min + steps * range.Step
	-- round off float noise (0.25 + 15 * 0.05 = 1.0000000000000002)
	snapped = math.floor(snapped * 1e6 + 0.5) / 1e6
	return math.clamp(snapped, range.Min, range.Max)
end

-- Where a value sits along its slider, 0 (Min) to 1 (Max).
function PlayerOptions.fraction(value: number, range: Range): number
	if range.Max <= range.Min then
		return 0
	end
	return math.clamp((value - range.Min) / (range.Max - range.Min), 0, 1)
end

-- The value at a point along the slider (0..1, clamped), on a step.
function PlayerOptions.fromFraction(f: number, range: Range): number
	return PlayerOptions.clamp(range.Min + math.clamp(f, 0, 1) * (range.Max - range.Min), range)
end

-- `steps` slider steps from `value` (+ = up), clamped.
function PlayerOptions.nudge(value: number, range: Range, steps: number): number
	return PlayerOptions.clamp(value + steps * range.Step, range)
end

-- How a value reads next to its slider.
function PlayerOptions.text(name: string, value: number): string
	if name == "FieldOfView" then
		return string.format("%d\u{00B0}", math.floor(value + 0.5))
	end
	return string.format("%.2f\u{00D7}", value)
end

-- Mouse direction --------------------------------------------------------------------
-- The SwingDirection input (mouse movement, or the right stick scaled by its
-- binding) is summed with a short memory; a strike or guard is picked from
-- that sum once it is DeadZone long. Direction sensitivity multiplies the sum
-- before the test, so 2 needs half the movement and 0.5 twice as much; at 1
-- the picks are exactly what they were before the option existed.
PlayerOptions.DeadZone = 4
PlayerOptions.Memory = 0.12 -- seconds: how fast older movement fades

function PlayerOptions.accumulate(sum: Vector2, d: Vector2, dt: number): Vector2
	return sum * math.exp(-dt / PlayerOptions.Memory) + d
end

local function scaled(d: Vector2, sensitivity: number?): Vector2
	local s = num(sensitivity) or 1
	return d * math.max(s, 0)
end

-- The strike the mouse picks: the blade travels the way the mouse moved.
function PlayerOptions.strike(sum: Vector2, sensitivity: number?): string
	local d = scaled(sum, sensitivity)
	if d.Magnitude < PlayerOptions.DeadZone then
		return "Right"
	end
	if math.abs(d.X) >= math.abs(d.Y) then
		return if d.X < 0 then "Right" else "Left"
	end
	return if d.Y > 0 then "Overhead" else "Under"
end

-- The guard the mouse picks: flick left to guard the left side, up to guard
-- high. Not directional: the plain parry.
function PlayerOptions.guard(sum: Vector2, sensitivity: number?, directional: boolean, defaultGuard: string): string
	if not directional then
		return "Parry"
	end
	local d = scaled(sum, sensitivity)
	if d.Magnitude < PlayerOptions.DeadZone then
		return defaultGuard
	end
	if math.abs(d.X) >= math.abs(d.Y) then
		return if d.X < 0 then "ParryLeft" else "ParryRight"
	end
	return if d.Y < 0 then "ParryHigh" else "ParryLow"
end

-- Viewmodel field of view --------------------------------------------------------------
-- The first-person arms and weapon are posed in camera space and were drawn
-- for a vertical field of view of ViewmodelFov. Seen through a wider view
-- they would shrink toward the centre (at 130 degrees to 0.43 of their size),
-- through a narrower one grow. Squashing camera depth by k =
-- tan(fov / 2) / tan(ViewmodelFov / 2) (x, y kept, z / k) puts every point on
-- the same pixel it had at ViewmodelFov: the screen point of (x, y, z) is
-- (x, y) / (-z tan(fov / 2)). Parts cannot be squashed, so each is re-placed
-- along its length axis: its centre and both ends land exactly, its length
-- follows, its girth is kept. Drawing only: the hit sweep never sees this.
PlayerOptions.ViewmodelFov = 85

function PlayerOptions.depthScale(fov: number, reference: number?): number
	local ref = reference or PlayerOptions.ViewmodelFov
	local f = math.clamp(num(fov) or ref, 1, 179)
	return math.tan(math.rad(f) / 2) / math.tan(math.rad(ref) / 2)
end

function PlayerOptions.squashPoint(p: Vector3, k: number): Vector3
	return Vector3.new(p.X, p.Y, p.Z / k)
end

-- `cf` (camera space) for a part whose length runs along its local `axis`
-- (unit), squashed by k: the new frame (same twist about the length) and how
-- much longer or shorter the part must be drawn. Points off the axis are out
-- by up to girth x (1 - 1 / k), which close to the eye shows; `anchor` (a
-- point in the part's own space, such as a fist on a grip) is kept exact by
-- sliding the whole part onto it, or onto `target` (camera space) if given.
function PlayerOptions.squash(cf: CFrame, k: number, axis: Vector3, anchor: Vector3?, target: Vector3?): (CFrame, number)
	if math.abs(k - 1) < 1e-6 and not target then
		return cf, 1
	end
	local a = cf:VectorToWorldSpace(axis)
	local b = PlayerOptions.squashPoint(a, k)
	local length = b.Magnitude
	local pos = PlayerOptions.squashPoint(cf.Position, k)
	if length < 1e-9 then
		return CFrame.new(pos) * cf.Rotation, 1
	end
	local u, v = a.Unit, b / length
	local cross = u:Cross(v)
	local s = cross.Magnitude
	local rot = cf.Rotation
	if s > 1e-9 then
		local angle = math.atan2(s, u:Dot(v))
		rot = CFrame.fromAxisAngle(cross / s, angle) * rot
	end
	local out = CFrame.new(pos) * rot
	if anchor then
		-- where the drawn (stretched along its axis) part puts the anchor,
		-- and where the squash says it belongs
		local drawn = out * (anchor + axis * anchor:Dot(axis) * (length - 1))
		out += (target or PlayerOptions.squashPoint(cf * anchor, k)) - drawn
	end
	return out, length
end

-- The first-person arms (SwingMath.viewmodelRig, in eye space) as drawn
-- through `view` (eye space, the sway) squashed by k: each forearm kept with
-- its fist where the rig has it (rig.rightHand / rig.leftHand, eye space: on
-- the grip, or a one-handed weapon's free hand; a rig without them:
-- `rightHand` / `leftHand` along the pose, as SwingMath.Arms gives them),
-- each upper arm kept meeting its forearm at the elbow as it does
-- unsquashed. Camera-space frames and part lengths.
function PlayerOptions.squashArms(rig: any, view: CFrame, pose: CFrame, k: number, rightHand: number, leftHand: number): { [string]: { cf: CFrame, length: number } }
	local out = {}
	for _, side in { { "right", rightHand }, { "left", leftHand } } do
		local name, along = side[1], side[2]
		local foreAt, upperAt = view * rig[name .. "Fore"], view * rig[name .. "Upper"]
		local foreLen, upperLen = rig.foreLength, rig[name .. "UpperLength"]
		local fist = rig[name .. "Hand"]
		local hand = if fist then view * fist else view * pose * Vector3.new(0, 0, -along)
		local cf, s = PlayerOptions.squash(foreAt, k, Vector3.yAxis, foreAt:PointToObjectSpace(hand))
		out[name .. "Fore"] = { cf = cf, length = foreLen * s }
		local top, finish = Vector3.new(0, foreLen / 2, 0), Vector3.new(0, upperLen / 2, 0)
		local seam = foreAt * top - upperAt * finish
		local ucf, us = PlayerOptions.squash(upperAt, k, Vector3.yAxis, finish, cf * (top * s) - seam)
		out[name .. "Upper"] = { cf = ucf, length = upperLen * us }
	end
	return out
end

-- Cursor -----------------------------------------------------------------------------
-- In play the crosshair is the HUD's guard compass and the system cursor is
-- hidden. It is shown whenever something needs a pointer: our menu, Roblox's
-- own menu, or anything that has freed the mouse (MouseBehavior Default: the
-- debug panel, the spectator camera, or before the first-person camera has
-- locked it). Read again every frame, so nothing can leave it hidden. Touch
-- and gamepad have no cursor.
function PlayerOptions.cursorWanted(s: {
	preferred: EnumItem?,
	menuOpen: boolean?,
	coreMenuOpen: boolean?,
	mouseBehavior: EnumItem?,
}): boolean
	if s.preferred ~= nil and s.preferred ~= Enum.PreferredInput.KeyboardAndMouse then
		return false
	end
	return s.menuOpen == true or s.coreMenuOpen == true or s.mouseBehavior == Enum.MouseBehavior.Default
end

return PlayerOptions
