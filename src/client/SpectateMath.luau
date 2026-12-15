--!strict
-- Framing for the debug menu's bot-duel spectator camera (BladesDebug). Pure
-- maths, no instances: from the two fighters' positions it works out the
-- point to orbit, how far back to sit and which way to face so both stay in
-- frame. Yaw follows the CFrame.Angles(0, yaw, 0) convention: yaw 0 looks
-- down -Z.

local SpectateMath = {}

SpectateMath.Tuning = {
	Fov = 70, -- vertical field of view while spectating, degrees
	Margin = 4.5, -- studs kept round each fighter (body plus blade reach)
	MinDistance = 8,
	Lift = 1.5, -- focus height above the root parts (about chest height)
	FollowBack = 9, -- Follow view: studs behind the followed fighter...
	FollowLead = 0.35, -- ...aiming this far along the gap towards the other one...
	FollowLeadMax = 3, -- ...but at most this many studs
	FollowSide = math.rad(25), -- and swung this far round, so the followed fighter does not hide the other
	PitchDefault = math.rad(-18),
	PitchMin = math.rad(-75),
	PitchMax = math.rad(20),
	ZoomMin = 0.35,
	ZoomMax = 4,
	OrbitSpeed = 0.006, -- radians per pixel of right-drag
	WheelStep = 0.88, -- zoom factor per wheel notch
}

local T = SpectateMath.Tuning

-- yaw of a view looking along `dir` (its horizontal part)
function SpectateMath.yawOf(dir: Vector3): number
	return math.atan2(-dir.X, -dir.Z)
end

-- shortest signed angle from b to a, in [-pi, pi)
function SpectateMath.angleDiff(a: number, b: number): number
	return (a - b + math.pi) % (2 * math.pi) - math.pi
end

-- the smaller of the vertical and horizontal half-angles of the view
function SpectateMath.halfAngle(fovDeg: number, aspect: number): number
	local halfV = math.rad(fovDeg) / 2
	local halfH = math.atan(math.tan(halfV) * aspect)
	return math.min(halfV, halfH)
end

-- distance from which a sphere of `radius` fits inside the view, at any pitch
function SpectateMath.fitDistance(radius: number, fovDeg: number, aspect: number): number
	return radius / math.sin(SpectateMath.halfAngle(fovDeg, aspect))
end

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

-- Where to look and from how far, before the user's orbit and zoom.
--   mode     "Wide" (both, side on), "A" or "B" (behind that fighter, facing the other)
--   a, b     the fighters' root positions; either may be missing
--   facingA/B  their look vectors, for following a lone fighter
--   prevYaw  last frame's yaw: the wide view stays on the side it was on
-- Returns focus, distance, yaw, or nil when there is nobody to look at.
function SpectateMath.frame(
	mode: string,
	a: Vector3?,
	b: Vector3?,
	fovDeg: number,
	aspect: number,
	prevYaw: number?,
	facingA: Vector3?,
	facingB: Vector3?
): (Vector3?, number, number)
	local lift = Vector3.new(0, T.Lift, 0)
	if mode == "B" then
		a, b, facingA = b, a, facingB
		mode = "A"
	end
	if a and b then
		local gap = flat(b - a)
		local sep = gap.Magnitude
		local along = if sep > 1e-3 then SpectateMath.yawOf(gap) else (prevYaw or 0)
		if mode == "A" then
			-- behind A looking past it at B, swung a little to one side; the
			-- lead is capped so the camera stays close behind A at any gap
			local lead = math.min(sep * T.FollowLead, T.FollowLeadMax)
			local focus = a + (if sep > 1e-3 then gap.Unit * lead else Vector3.zero) + lift
			local dist = T.FollowBack + lead
			return focus, math.max(dist, T.MinDistance), along + T.FollowSide
		end
		-- side on to the line between them; keep whichever side we were on
		local yaw = along + math.pi / 2
		if prevYaw and math.abs(SpectateMath.angleDiff(yaw, prevYaw)) > math.pi / 2 then
			yaw = along - math.pi / 2
		end
		local focus = (a + b) / 2 + lift
		local dist = SpectateMath.fitDistance(sep / 2 + T.Margin, fovDeg, aspect)
		return focus, math.max(dist, T.MinDistance), yaw
	end
	local only = a or b
	if not only then
		return nil, 0, prevYaw or 0
	end
	local facing = if a then facingA else facingB
	local yaw = if facing and flat(facing).Magnitude > 1e-3 then SpectateMath.yawOf(facing) else (prevYaw or 0)
	return only + lift, math.max(SpectateMath.fitDistance(T.Margin, fovDeg, aspect), T.MinDistance), yaw
end

-- camera CFrame orbiting `focus` at `dist`, facing it
function SpectateMath.pose(focus: Vector3, dist: number, yaw: number, pitch: number): CFrame
	local rot = CFrame.Angles(0, yaw, 0) * CFrame.Angles(pitch, 0, 0)
	return CFrame.new(focus - rot.LookVector * dist) * rot
end

-- where `point` lands in the view, as -1..1 across each axis (|x|, |y| <= 1
-- is on screen); in front is false when it is behind the camera
function SpectateMath.project(cf: CFrame, fovDeg: number, aspect: number, point: Vector3): (number, number, boolean)
	local p = cf:PointToObjectSpace(point)
	local depth = -p.Z
	if depth <= 1e-3 then
		return 0, 0, false
	end
	local t = math.tan(math.rad(fovDeg) / 2)
	return p.X / (depth * t * aspect), p.Y / (depth * t), true
end

-- frame-rate independent approach towards a target, `rate` per second
function SpectateMath.blend(rate: number, dt: number): number
	return 1 - math.exp(-rate * dt)
end

return SpectateMath
