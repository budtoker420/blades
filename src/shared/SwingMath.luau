--!strict
-- Pure pose maths shared by the first-person viewmodel, third-person
-- rendering and the hit sweep, so what is drawn is exactly what is tested.
--
-- Every pose is the sword's pivot CFrame in "eye space": the eye looks down
-- -Z, +X is right, +Y is up. The sword pivot sits at the grip centre, its
-- LookVector points at the tip and its UpVector points along a cutting edge.

local Config = require(script.Parent.Config)

local SwingMath = {}

local function sword(pos: Vector3, tip: Vector3, edge: Vector3): CFrame
	return CFrame.lookAlong(pos, tip.Unit, edge.Unit)
end

local IDLE = sword(Vector3.new(0.7, -1.2, -1.1), Vector3.new(-0.25, 0.9, -0.35), Vector3.new(-1, 0, -0.3))
SwingMath.Idle = IDLE

type Arc = { axis: Vector3, f0: Vector3, from: number, to: number, origin: Vector3, sign: number }

local function arc(axis: Vector3, fromDeg: number, toDeg: number, origin: Vector3): Arc
	local a = axis.Unit
	local fwd = Vector3.new(0, 0, -1)
	return {
		axis = a,
		f0 = (fwd - a * fwd:Dot(a)).Unit,
		from = math.rad(fromDeg),
		to = math.rad(toDeg),
		origin = origin,
		sign = math.sign(toDeg - fromDeg),
	}
end

-- A positive angle about +Y swings the blade from pointing right to pointing
-- left; about +X it swings from pointing down to pointing up.
local ARCS: { [string]: Arc } = {
	Right = arc(Vector3.new(-0.3, 1, 0), -100, 80, Vector3.new(0.3, -0.65, 0.1)),
	Left = arc(Vector3.new(0.3, 1, 0), 100, -80, Vector3.new(-0.3, -0.65, 0.1)),
	Overhead = arc(Vector3.new(1, 0.08, 0), 115, -45, Vector3.new(0.25, -0.45, 0.1)),
	Under = arc(Vector3.new(1, -0.25, 0), -80, 70, Vector3.new(0.35, -0.75, 0.1)),
}

local FOLLOW_THROUGH = math.rad(45)
local FOLLOW_PORTION = 0.35

local function arcPose(a: Arc, theta: number, extension: number): CFrame
	local dir = CFrame.fromAxisAngle(a.axis, theta):VectorToWorldSpace(a.f0)
	local tangent = a.axis:Cross(dir) * a.sign
	local pos = a.origin + dir * (0.85 + 0.45 * extension)
	return CFrame.lookAlong(pos, dir, tangent)
end

local STAB_BACK = sword(Vector3.new(0.55, -0.55, -0.3), Vector3.new(-0.06, 0.03, -1), Vector3.new(0, 1, 0))
local STAB_OUT = sword(Vector3.new(0.2, -0.42, -1.8), Vector3.new(-0.02, 0, -1), Vector3.new(0, 1, 0))
local PARRY = sword(Vector3.new(0.2, -0.8, -1.25), Vector3.new(-0.5, 1, -0.12), Vector3.new(0, 0, -1))

local function backOut(u: number): number
	local c = 1.2
	local v = u - 1
	return 1 + (c + 1) * v * v * v + c * v * v
end

local function smooth(u: number): number
	return u * u * (3 - 2 * u)
end

-- slow start, fast through the middle, still fast on exit: reads as heavy
local function heavy(u: number): number
	return u * u * (1.6 - 0.6 * u)
end

function SwingMath.duration(action: string): number
	local cfg = Config.Actions[action]
	if not cfg then
		return 0
	end
	return cfg.windup + cfg.release + cfg.recovery
end

-- Returns the eye-space sword pose, the phase name and progress through it.
-- Phases: "Idle", "Windup", "Release", "Recovery".
function SwingMath.poseAt(action: string, t: number): (CFrame, string, number)
	local cfg = Config.Actions[action]
	if not cfg or t < 0 or t >= cfg.windup + cfg.release + cfg.recovery then
		return IDLE, "Idle", 0
	end
	local w, r, c = cfg.windup, cfg.release, cfg.recovery

	if cfg.kind == "Strike" then
		local a = ARCS[action]
		if t < w then
			local u = t / w
			return IDLE:Lerp(arcPose(a, a.from, 0), backOut(u)), "Windup", u
		end
		t -= w
		if t < r then
			local u = t / r
			local s = heavy(u)
			return arcPose(a, a.from + (a.to - a.from) * s, math.sin(math.pi * s)), "Release", u
		end
		local u = (t - r) / c
		local over = a.to + a.sign * FOLLOW_THROUGH
		if u < FOLLOW_PORTION then
			local e = 1 - (1 - u / FOLLOW_PORTION) ^ 2
			return arcPose(a, a.to + (over - a.to) * e, 0), "Recovery", u
		end
		local back = smooth((u - FOLLOW_PORTION) / (1 - FOLLOW_PORTION))
		return arcPose(a, over, 0):Lerp(IDLE, back), "Recovery", u
	elseif cfg.kind == "Stab" then
		if t < w then
			local u = t / w
			return IDLE:Lerp(STAB_BACK, backOut(u)), "Windup", u
		end
		t -= w
		if t < r then
			local u = t / r
			return STAB_BACK:Lerp(STAB_OUT, heavy(u)), "Release", u
		end
		local u = (t - r) / c
		return STAB_OUT:Lerp(IDLE, smooth(u)), "Recovery", u
	else -- Parry
		if t < w then
			local u = t / w
			return IDLE:Lerp(PARRY, smooth(u)), "Windup", u
		end
		t -= w
		if t < r then
			return PARRY, "Release", t / r
		end
		local u = (t - r) / c
		return PARRY:Lerp(IDLE, smooth(u)), "Recovery", u
	end
end

function SwingMath.eyeFromRoot(rootCFrame: CFrame, pitch: number): CFrame
	return rootCFrame * CFrame.new(0, Config.EyeHeight, 0) * CFrame.Angles(pitch, 0, 0)
end

-- Furthest the blade tip can get from the eye, for server range checks.
function SwingMath.maxReach(bladeTip: number): number
	return 1.9 + bladeTip
end

return SwingMath
