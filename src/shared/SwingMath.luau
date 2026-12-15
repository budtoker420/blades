--!strict
-- Pure pose maths shared by the first-person viewmodel, third-person
-- rendering and the hit sweep, so what is drawn is exactly what is tested.
--
-- Every pose is the sword's pivot CFrame in "eye space": the eye looks down
-- -Z, +X is right, +Y is up. The sword pivot sits at the grip centre, its
-- LookVector points at the tip and its UpVector points along a cutting edge.
--
-- Each action is a short list of authored key poses (grip position and blade
-- direction) placed on a timeline counted in phases: 0..1 is the windup,
-- 1..2 the release, 2..3 the recovery. The keys are joined by a cubic
-- Hermite spline in real seconds, so velocity stays continuous across phase
-- changes; how far apart the keys sit is what sets the rhythm.

local Config = require(script.Parent.Config)

local SwingMath = {}

type Key = { at: number, pos: Vector3?, dir: Vector3?, edge: Vector3?, ease: number? }
type Track = { times: { number }, pos: { Vector3 }, dir: { Vector3 }, edge: { Vector3 }, ease: { number } }

local function v(x: number, y: number, z: number): Vector3
	return Vector3.new(x, y, z)
end

local function orthoEdge(dir: Vector3, edge: Vector3): Vector3
	local e = edge - dir * edge:Dot(dir)
	if e.Magnitude < 1e-4 then
		e = Vector3.yAxis - dir * dir.Y
		if e.Magnitude < 1e-4 then
			e = Vector3.zAxis
		end
	end
	return e.Unit
end

local function sword(pos: Vector3, dir: Vector3, edge: Vector3): CFrame
	local d = dir.Unit
	return CFrame.lookAlong(pos, d, orthoEdge(d, edge))
end

-- Rest pose: hands low and right of centre, blade angled up and to the right.
local IDLE_POS = v(0.42, -0.98, -1.3)
local IDLE_DIR = v(0.32, 0.88, -0.36).Unit
local IDLE_EDGE = v(-0.45, 0, -0.9)
local IDLE = sword(IDLE_POS, IDLE_DIR, IDLE_EDGE)
SwingMath.Idle = IDLE

-- Key helper. ease scales the key's tangent: 0 stops dead on it, below 1
-- lingers, above 1 rushes through.
local function K(at: number, pos: Vector3, dir: Vector3, ease: number?, edge: Vector3?): Key
	return { at = at, pos = pos, dir = dir, ease = ease, edge = edge }
end
local REST = function(at: number): Key
	return { at = at, ease = 0 }
end

-- Strikes give the axis the blade turns about; each key's cutting edge is
-- the way that turn moves the blade, so the edge always leads the cut.
type Spec = { axis: Vector3?, edge: Vector3?, keys: { Key } }

local SPECS: { [string]: Spec } = {
	-- blade travels from the right, across the centre line, out to the left
	Right = {
		axis = v(-0.25, 1, 0),
		keys = {
			REST(0),
			K(0.42, v(0.78, -0.72, -1.1), v(0.62, 0.76, 0.12)),
			K(0.82, v(0.92, -0.56, -0.98), v(0.72, 0.62, 0.14), 0.6),
			K(1.0, v(0.96, -0.54, -0.95), v(0.75, 0.58, 0.16), 0.5),
			K(1.3, v(0.62, -0.7, -1.3), v(0.95, 0.1, -0.3)),
			K(1.5, v(0.3, -0.78, -1.64), v(0.35, 0.02, -0.94)),
			K(1.62, v(0.14, -0.8, -1.7), v(-0.3, 0.04, -0.95)),
			K(1.8, v(-0.35, -0.82, -1.5), v(-0.85, -0.08, -0.5)),
			K(2.0, v(-0.78, -0.8, -1.08), v(-0.95, -0.22, 0.12)),
			K(2.28, v(-0.84, -0.86, -1.05), v(-0.9, -0.32, 0.2)),
			K(2.5, v(-0.56, -0.92, -1.16), v(-0.9, 0.15, -0.4)),
			K(2.75, v(0.0, -1.0, -1.25), v(-0.25, 0.7, -0.65)),
			REST(3),
		},
	},
	-- blade rises over the right shoulder and drives down the centre line
	Overhead = {
		axis = v(-1, 0, 0.05),
		keys = {
			REST(0),
			K(0.45, v(0.62, -0.72, -1.12), v(0.32, 0.92, 0.05)),
			K(0.82, v(0.66, -0.52, -1.08), v(0.3, 0.95, 0.1), 0.6),
			K(1.0, v(0.65, -0.5, -1.07), v(0.28, 0.95, 0.14), 0.5),
			K(1.3, v(0.42, -0.5, -1.35), v(0.12, 0.98, -0.1)),
			K(1.5, v(0.25, -0.6, -1.55), v(0.06, 0.62, -0.78)),
			K(1.62, v(0.16, -0.68, -1.58), v(0.02, 0.08, -1)),
			K(1.8, v(0.04, -0.82, -1.48), v(-0.08, -0.32, -0.95)),
			K(2.0, v(-0.12, -0.9, -1.38), v(-0.25, -0.5, -0.83)),
			K(2.3, v(-0.18, -0.95, -1.28), v(-0.38, -0.58, -0.72)),
			K(2.62, v(0.12, -1.0, -1.3), v(0.05, 0.1, -0.99)),
			REST(3),
		},
	},
	-- blade comes up from low right, rising through the centre to the left
	Under = {
		axis = v(1, 0.35, 0),
		keys = {
			REST(0),
			K(0.45, v(0.78, -0.95, -1.05), v(0.85, 0.25, -0.1)),
			K(0.82, v(0.84, -0.88, -1.0), v(0.75, -0.48, 0.3), 0.6),
			K(1.0, v(0.85, -0.9, -0.98), v(0.72, -0.52, 0.32), 0.5),
			K(1.3, v(0.62, -0.92, -1.3), v(0.55, -0.7, -0.45)),
			K(1.5, v(0.32, -0.88, -1.62), v(0.2, -0.3, -0.93)),
			K(1.62, v(0.18, -0.86, -1.7), v(-0.2, -0.05, -0.98)),
			K(1.8, v(-0.15, -0.68, -1.56), v(-0.42, 0.45, -0.78)),
			K(2.0, v(-0.45, -0.48, -1.3), v(-0.4, 0.85, -0.3)),
			K(2.3, v(-0.5, -0.5, -1.2), v(-0.35, 0.9, 0.15)),
			K(2.65, v(0.0, -0.85, -1.25), v(0.05, 0.95, -0.2)),
			REST(3),
		},
	},
	-- draw back to the hip, drive straight out along the centre line, hold
	Stab = {
		edge = v(-1, 0.2, 0),
		keys = {
			REST(0),
			K(0.5, v(0.6, -0.84, -0.85), v(-0.15, 0.15, -1)),
			K(1.0, v(0.55, -0.82, -0.62), v(-0.14, 0.0, -1), 0.4),
			K(1.5, v(0.34, -0.72, -1.62), v(-0.09, 0.03, -1)),
			K(1.68, v(0.3, -0.7, -1.78), v(-0.08, 0.03, -1), 0.4),
			K(2.0, v(0.3, -0.71, -1.74), v(-0.08, 0.03, -1), 0.3),
			K(2.25, v(0.32, -0.76, -1.62), v(-0.04, 0.15, -1)),
			K(2.65, v(0.42, -0.92, -1.32), v(0.22, 0.6, -0.75)),
			REST(3),
		},
	},
	-- snap up to a guard across the body, hold it firm, lower it
	Parry = {
		edge = v(0.55, 0.4, -0.7), -- half towards the eye, so the flat reads
		keys = {
			REST(0),
			K(1.0, v(0.32, -0.55, -1.12), v(-0.62, 0.78, -0.06), 0.4),
			K(1.25, v(0.3, -0.58, -1.15), v(-0.6, 0.8, -0.08), 0),
			K(2.0, v(0.31, -0.6, -1.15), v(-0.58, 0.8, -0.08), 0),
			K(2.4, v(0.38, -0.75, -1.2), v(-0.2, 0.9, -0.2)),
			REST(3),
		},
	},
}

-- Left is Right reflected through the centre line.
do
	local right = SPECS.Right
	local keys = {}
	for i, k in right.keys do
		keys[i] = {
			at = k.at,
			pos = k.pos and k.pos * v(-1, 1, 1),
			dir = k.dir and k.dir * v(-1, 1, 1),
			ease = k.ease,
			mirror = true,
		} :: any
	end
	SPECS.Left = { axis = right.axis, keys = keys, mirror = true } :: any
end

local function buildTrack(spec: Spec, cfg: any): Track
	local w, r, c = cfg.windup, cfg.release, cfg.recovery
	local function seconds(at: number): number
		if at <= 1 then
			return at * w
		elseif at <= 2 then
			return w + (at - 1) * r
		end
		return w + r + (at - 2) * c
	end
	local track: Track = { times = {}, pos = {}, dir = {}, edge = {}, ease = {} }
	for i, k in spec.keys do
		local pos, dir, edge = IDLE_POS, IDLE_DIR, IDLE_EDGE
		if k.pos and k.dir then
			pos, dir = k.pos, k.dir.Unit
			if k.edge then
				edge = k.edge
			elseif spec.axis then
				local axis = spec.axis
				local mirrored = (k :: any).mirror
				if mirrored then -- turn as Right does, then reflect the result
					local rd = dir * v(-1, 1, 1)
					edge = axis:Cross(rd) * v(-1, 1, 1)
				else
					edge = axis:Cross(dir)
				end
			elseif spec.edge then
				edge = spec.edge
			end
		end
		track.times[i] = seconds(k.at)
		track.pos[i] = pos
		track.dir[i] = dir
		track.edge[i] = orthoEdge(dir, edge)
		track.ease[i] = k.ease or 1
	end
	return track
end

local TRACKS: { [string]: Track } = {}
for name, spec in SPECS do
	local cfg = Config.Actions[name]
	if cfg then
		TRACKS[name] = buildTrack(spec, cfg)
	end
end

-- Non-uniform Catmull-Rom tangent at key i, scaled by the key's ease.
local function tangent(times: { number }, vals: { Vector3 }, ease: { number }, i: number): Vector3
	local n = #times
	if i == 1 or i == n or ease[i] == 0 then
		return Vector3.zero
	end
	local t0, t1, t2 = times[i - 1], times[i], times[i + 1]
	local a = (vals[i] - vals[i - 1]) / (t1 - t0)
	local b = (vals[i + 1] - vals[i]) / (t2 - t1)
	return (a * (t2 - t1) + b * (t1 - t0)) / (t2 - t0) * ease[i]
end

local function hermite(track: Track, vals: { Vector3 }, i: number, t: number): Vector3
	local t0, t1 = track.times[i], track.times[i + 1]
	local h = t1 - t0
	local s = (t - t0) / h
	local s2, s3 = s * s, s * s * s
	local m0 = tangent(track.times, vals, track.ease, i)
	local m1 = tangent(track.times, vals, track.ease, i + 1)
	return vals[i] * (2 * s3 - 3 * s2 + 1)
		+ m0 * (h * (s3 - 2 * s2 + s))
		+ vals[i + 1] * (-2 * s3 + 3 * s2)
		+ m1 * (h * (s3 - s2))
end

local function evaluate(track: Track, t: number): CFrame
	local times = track.times
	local i = 1
	while i < #times - 1 and t >= times[i + 1] do
		i += 1
	end
	local pos = hermite(track, track.pos, i, t)
	local dir = hermite(track, track.dir, i, t)
	local edge = hermite(track, track.edge, i, t)
	if dir.Magnitude < 1e-4 then
		dir = track.dir[i]
	end
	return sword(pos, dir, edge)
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
	local track = TRACKS[action]
	if not cfg or not track or t < 0 or t >= cfg.windup + cfg.release + cfg.recovery then
		return IDLE, "Idle", 0
	end
	local w, r, c = cfg.windup, cfg.release, cfg.recovery
	local pose = evaluate(track, t)
	if t < w then
		return pose, "Windup", t / w
	elseif t < w + r then
		return pose, "Release", (t - w) / r
	end
	return pose, "Recovery", (t - w - r) / c
end

function SwingMath.eyeFromRoot(rootCFrame: CFrame, pitch: number): CFrame
	return rootCFrame * CFrame.new(0, Config.EyeHeight, 0) * CFrame.Angles(pitch, 0, 0)
end

-- Furthest the grip ever gets from the eye, measured over every action.
local maxGrip = IDLE_POS.Magnitude
for action in TRACKS do
	local total = SwingMath.duration(action)
	for i = 0, 400 do
		local pose = SwingMath.poseAt(action, total * i / 400)
		maxGrip = math.max(maxGrip, pose.Position.Magnitude)
	end
end

-- Furthest the blade tip can get from the eye, for server range checks.
function SwingMath.maxReach(bladeTip: number): number
	return maxGrip + 0.05 + bladeTip
end

-- First-person arms ------------------------------------------------------------
-- Rigid R6 arms reaching in from below the screen: each fist sits on the
-- grip (right by the guard, left by the pommel) and the arm runs back toward
-- a shoulder anchor hidden below the view. Shoulders slide a little after the
-- hands, as a turning torso would carry them.
SwingMath.Arms = {
	Width = 0.5, -- arm part is Width x Length x Width; a 1x2x1 mesh is scaled to fit
	Length = 2.6,
	Hand = v(0.14, -1.26, 0), -- knuckles of the 2.0 arm mesh's fist, in unscaled mesh units
	RightHand = 0.2, -- grip point from the sword pivot towards the tip
	LeftHand = -0.2,
	RightShoulder = v(1.0, -1.75, 0.3),
	LeftShoulder = v(-0.8, -1.75, 0.3),
	Follow = v(0.35, 0.15, 0),
	Wrist = 0.3,
}

local function armAt(pose: CFrame, along: number, shoulder: Vector3, side: number): CFrame
	local A = SwingMath.Arms
	local hand = pose.Position + pose.LookVector * along
	local s = shoulder + hand * A.Follow
	local up = (s - hand).Unit
	-- the wrist keeps the forearm closer to square with the grip than a
	-- straight line to the shoulder would
	up -= pose.LookVector * up:Dot(pose.LookVector) * A.Wrist
	up = up.Magnitude > 1e-3 and up.Unit or Vector3.yAxis
	-- the grip runs through the fist front to back, blade out of the front
	local front = pose.LookVector - up * pose.LookVector:Dot(up)
	if front.Magnitude < 1e-3 then
		front = Vector3.new(0, 0, -1) - up * -up.Z
	end
	local rot = CFrame.lookAlong(Vector3.zero, front.Unit, up)
	local fist = Vector3.new(A.Hand.X * side * A.Width, A.Hand.Y * A.Length / 2, A.Hand.Z * A.Width)
	return rot + (hand - rot:VectorToWorldSpace(fist))
end

-- Eye-space CFrames for the right and left arm parts (R6 arm orientation:
-- +Y towards the shoulder) for a given eye-space sword pose.
function SwingMath.viewmodelArms(pose: CFrame): (CFrame, CFrame)
	local A = SwingMath.Arms
	return armAt(pose, A.RightHand, A.RightShoulder, 1), armAt(pose, A.LeftHand, A.LeftShoulder, -1)
end

return SwingMath
