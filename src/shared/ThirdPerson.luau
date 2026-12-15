--!strict
-- Third-person body for R6 combatants. Turns the eye-space sword pose from
-- SwingMath into a whole-body pose: the torso twists and leans through the
-- swing (RootJoint), the head keeps looking where the eye looks (Neck), the
-- legs take a staggered stance (hips) and both rigid arms grip the sword.
--
-- Everything is solved in root space (HumanoidRootPart at the origin, -Z
-- forward, +X right), then written as Motor6D.Transform. The sword keeps the
-- eye-space pose's orientation exactly; when the rigid arms cannot reach
-- where the pose puts the grip, the whole sword is slid (never turned) to
-- the nearest place both hands can hold it. `shift` is that slide, so it is
-- also how far the drawn tip is from the tip the hit sweep uses.

local Config = require(script.Parent.Config)
local SwingMath = require(script.Parent.SwingMath)

local ThirdPerson = {}

local EYE = Vector3.new(0, Config.EyeHeight, 0)

-- R6 geometry. Index 1 is the right side, 2 the left.
local SHOULDER = { Vector3.new(1, 0.5, 0), Vector3.new(-1, 0.5, 0) } -- shoulder pivots, torso space
local ARM_PIVOT = { Vector3.new(-0.5, 0.5, 0), Vector3.new(0.5, 0.5, 0) } -- the same pivots, arm space
local HAND = Vector3.new(0, -0.8, 0) -- where the grip passes through the fist, arm space
local GRIP = { -0.13, 0.16 } -- sword-space Z of the right (upper) and left (lower) hand, as in first person
local REACH = (HAND - ARM_PIVOT[1]).Magnitude
local REACH_MAX = REACH + 0.3 -- shoulder pushed forward
local REACH_MIN = REACH - 0.35 -- shoulder shrugged
local ARM_REST = CFrame.Angles(math.pi / 2, 0, 0) -- arm raised straight forward: the roll reference
local HIP_LINE = Vector3.new(0, -1, 0) -- the torso leans about the hips
local HEAD = Vector3.new(0, 1.5, 0)

-- Body tuning
local LEAD = 0.06 -- the body moves this far (seconds) ahead of the sword
local YAW_HANDS = 1.3 -- chest turns toward the hands
local YAW_BLADE = 0.2 -- and coils with the blade (radians per unit of blade X)
local YAW_LIMIT = math.rad(70)
local LEG_FOLLOW = 0.3 -- share of the torso yaw the legs take
local STANCE_FRONT = 0.2 -- left leg forward, radians
local STANCE_BACK = 0.17 -- right leg back
local STANCE_DRIVE = 0.12 -- extra stance depth at the peak of a release
local LEAN_DRIVE = 0.06 -- extra forward lean at the peak of a release
local SHIFT_SMOOTH = 0.03 -- seconds; eases the sword slide when given a Memory
local ACTION_BLEND = 0.12 -- seconds to blend into a new action from the drawn pose
-- Out of a strike the hands rest lower and more central than the first-person
-- guard puts them (rigid arms held level at the chest read as a hug); the
-- carry blends out through the windup so the release is the true pose.
local CARRY = Vector3.new(-0.25, -0.7, 0.05)

export type Solution = {
	torso: CFrame, -- root space
	head: CFrame,
	arms: { CFrame }, -- right, left
	sword: CFrame,
	shift: Vector3, -- sword slide away from the true pose
	legYaw: number,
	stance: Vector2, -- right leg swing, left leg swing (radians, + forward)
}

export type Memory = {
	dt: number, -- seconds since the last solve, set by the caller
	shift: Vector3?,
	pose: CFrame?,
	action: string?,
	t: number?,
	from: CFrame?,
	blend: number?,
}

local function bodyAngles(sword: CFrame, pitch: number): (number, number, number)
	local mid = sword * Vector3.new(0, 0, (GRIP[1] + GRIP[2]) / 2)
	local blade = sword.LookVector
	-- the chest turns toward the hands and coils with the blade; the
	-- denominator never reaches zero, so hands behind the body stay smooth
	local yaw = YAW_HANDS * math.atan2(mid.X, 0.45 + math.max(-mid.Z, 0)) + YAW_BLADE * blade.X
	yaw = YAW_LIMIT * math.tanh(yaw / YAW_LIMIT)
	-- lean into hands that are far out in front, back from hands overhead,
	-- and partly follow the look pitch
	local lean = math.clamp((-mid.Z - 1.0) * 0.3, -0.12, 0.3)
		- math.clamp((mid.Y - 1.4) * 0.3, 0, 0.18)
		- pitch * 0.3
	-- the shoulder on the sword's side drops a little
	local roll = math.clamp(-mid.X * 0.1 - blade.X * 0.06, -0.2, 0.2)
	return yaw, lean, roll
end

local function smooth(u: number): number
	u = math.clamp(u, 0, 1)
	return u * u * (3 - 2 * u)
end

local function torsoFrame(yaw: number, lean: number, roll: number, drop: number): CFrame
	return CFrame.new(0, -drop, 0)
		* CFrame.new(HIP_LINE)
		* CFrame.Angles(-lean, 0, 0)
		* CFrame.Angles(0, 0, roll)
		* CFrame.Angles(0, -yaw, 0)
		* CFrame.new(-HIP_LINE)
end

-- Push a hand out of the body. Hands stay in front of the chest: a hand
-- inside or behind the torso is pushed straight forward (never out the back,
-- which would make the result jump as the pose crosses the body), onto a
-- curve that hugs the chest (half an arm's thickness off it) and lets the
-- hands drift behind the chest plane only out at the sides. The band fades
-- out above the shoulders and below the hips, so it is continuous everywhere.
local function keepOut(torso: CFrame, p: Vector3): Vector3
	local push = Vector3.zero
	local q = torso:PointToObjectSpace(p)
	local band = math.clamp((q.Y + 1.7) / 0.6, 0, 1) * math.clamp((1.3 - q.Y) / 0.4, 0, 1)
	if band > 0 then
		local x = math.abs(q.X)
		local front = -0.95 * math.sqrt(math.max(0, 1 - (x / 1.45) ^ 2)) + 0.6 * math.max(0, x - 1.45)
		local limit = front + (1 - band) * 3
		if q.Z > limit then
			push += torso:VectorToWorldSpace(Vector3.new(0, 0, limit - q.Z))
		end
	end
	-- head
	local h = p - torso * HEAD
	local r = 0.9
	if h.Magnitude < r then
		local dir = h.Magnitude > 1e-4 and h.Unit or -torso.LookVector
		push += dir * (r - h.Magnitude)
	end
	return push
end

-- Slide the sword until both hands are within arm's reach and outside the body.
local function solveShift(torso: CFrame, sword: CFrame): Vector3
	local shift = Vector3.zero
	local pivots = { torso * SHOULDER[1], torso * SHOULDER[2] }
	local hands = { sword * Vector3.new(0, 0, GRIP[1]), sword * Vector3.new(0, 0, GRIP[2]) }
	for _ = 1, 10 do
		for i = 1, 2 do
			local d = hands[i] + shift - pivots[i]
			local m = d.Magnitude
			if m > REACH_MAX then
				shift -= d * (1 - REACH_MAX / m)
			elseif m < REACH_MIN then
				local dir = m > 1e-4 and d / m or torso.LookVector
				shift += dir * (REACH_MIN - m)
			end
		end
		for i = 1, 2 do
			shift += keepOut(torso, hands[i] + shift)
		end
	end
	-- if the limits cannot all be met, keeping the hands on the arms wins
	for i = 1, 2 do
		local d = hands[i] + shift - pivots[i]
		local m = d.Magnitude
		if m > REACH_MAX then
			shift -= d * (1 - REACH_MAX / m)
		end
	end
	return shift
end

-- A rigid arm whose fist is at `hand`, rolled continuously: the rotation
-- from "raised straight forward" is the shortest one, which is only
-- undefined for a hand straight behind the shoulder.
local function armFrame(torso: CFrame, side: number, hand: Vector3): CFrame
	local pivot = torso * SHOULDER[side]
	local u = hand - pivot
	u = if u.Magnitude > 1e-4 then u.Unit else torso.LookVector
	local rest = torso.Rotation * ARM_REST
	local v0 = rest:VectorToWorldSpace((HAND - ARM_PIVOT[side]).Unit)
	local axis = v0:Cross(u)
	local s, c = axis.Magnitude, v0:Dot(u)
	local turn = if s > 1e-6
		then CFrame.fromAxisAngle(axis / s, math.atan2(s, c))
		elseif c > 0 then CFrame.identity
		else CFrame.fromAxisAngle(torso.UpVector, math.pi)
	local rot = turn * rest
	return CFrame.new(hand - rot:VectorToWorldSpace(HAND)) * rot
end

-- Solve the body for an eye-space sword pose. `lead` is the pose a moment
-- later (the body leads the sword), `drive` 0..1 how hard the swing is
-- pushing right now, `still` 0..1 how much the feet are planted (1 when not
-- walking), `carry` 0..1 how much of the resting carry offset to apply.
-- `memory` (one per character, kept by the caller, `dt` set each frame)
-- smooths the sword slide over time; without it the solve is stateless.
function ThirdPerson.solve(
	pose: CFrame,
	pitch: number,
	lead: CFrame?,
	drive: number?,
	still: number?,
	carry: number?,
	memory: Memory?
): Solution
	local eye = CFrame.new(CARRY * (carry or 0)) * CFrame.new(EYE) * CFrame.Angles(pitch, 0, 0)
	local sword = eye * pose
	local planted = still or 1
	local push = drive or 0

	local stanceR = -(STANCE_BACK + STANCE_DRIVE * 0.6 * push) * planted
	local stanceL = (STANCE_FRONT + STANCE_DRIVE * push) * planted
	local drop = 2 * (1 - math.cos(math.min(-stanceR, stanceL)))

	local yaw, lean, roll = bodyAngles(eye * (lead or pose), pitch)
	lean += LEAN_DRIVE * push -- weight goes into the cut
	local torso = torsoFrame(yaw, lean, roll, drop)
	local shift = solveShift(torso, sword)
	-- The reach and body limits are not all convex, so the slide can switch
	-- branch abruptly on rare frames; with a Memory it is eased instead.
	if memory then
		if memory.shift then
			shift = memory.shift:Lerp(shift, 1 - math.exp(-math.max(memory.dt, 0) / SHIFT_SMOOTH))
		end
		memory.shift = shift
	end
	sword = CFrame.new(shift) * sword

	local arms = {
		armFrame(torso, 1, sword * Vector3.new(0, 0, GRIP[1])),
		armFrame(torso, 2, sword * Vector3.new(0, 0, GRIP[2])),
	}

	-- head looks along the eye, turning only a little with the chest
	local look = CFrame.Angles(0, -yaw * 0.2, 0) * CFrame.Angles(pitch * 0.7, 0, 0)
	local neck = torso * CFrame.new(0, 1, 0)
	local head = CFrame.new(neck.Position) * look * CFrame.new(0, 0.5, 0)

	return {
		torso = torso,
		head = head,
		arms = arms,
		sword = sword,
		shift = shift,
		legYaw = -yaw * LEG_FOLLOW,
		stance = Vector2.new(stanceR, stanceL),
	}
end

-- Solve for an action `t` seconds in (any unknown action or out-of-range
-- time is the idle guard). `speed` is the root's horizontal speed.
function ThirdPerson.solveAction(action: string, t: number, pitch: number, speed: number?, memory: Memory?): Solution
	local pose, phase, progress = SwingMath.poseAt(action, t)
	-- the lead fades in over the first LEAD seconds so starting an action
	-- does not snap the body
	local lead = SwingMath.poseAt(action, t + math.clamp(t, 0, LEAD))
	-- An action that starts before the last one has settled (input buffer,
	-- early start) would snap the sword; with a Memory, blend out of
	-- whatever was drawn last frame instead.
	if memory then
		if memory.pose and (memory.action ~= action or t < (memory.t or 0)) then
			memory.from, memory.blend = memory.pose, 0
		end
		memory.action, memory.t = action, t
		local from = memory.from
		if from then
			memory.blend = (memory.blend or 0) + math.max(memory.dt, 0)
			local u = (memory.blend :: number) / ACTION_BLEND
			if u >= 1 then
				memory.from = nil
			else
				pose = from:Lerp(pose, smooth(u))
				lead = from:Lerp(lead, smooth(u))
			end
		end
		memory.pose = pose
	end
	local drive = if phase == "Release" then math.sin(math.pi * progress) else 0
	local still = 1 - math.clamp(((speed or 0) - 1) / 5, 0, 1)
	local carry = if phase == "Windup"
		then 1 - smooth(progress)
		elseif phase == "Release" then 0
		elseif phase == "Recovery" then smooth(progress)
		else 1
	return ThirdPerson.solve(pose, pitch, lead, drive, still, carry, memory)
end

-- Joint bookkeeping: what we wrote last frame and what it was built on, so a
-- joint the Animator did not touch this frame is not compounded.
type JointState = { written: CFrame, base: CFrame }
local jointState: { [Motor6D]: JointState } = setmetatable({}, { __mode = "k" }) :: any

local function same(a: CFrame, b: CFrame): boolean
	return (a.Position - b.Position).Magnitude < 1e-4
		and a.LookVector:Dot(b.LookVector) > 0.99999
		and a.UpVector:Dot(b.UpVector) > 0.99999
end

local function baseOf(joint: Motor6D): CFrame
	local st = jointState[joint]
	local t = joint.Transform
	if st and same(t, st.written) then
		return st.base
	end
	return t
end

local function joint(parent: Instance?, name: string): Motor6D?
	local j = parent and parent:FindFirstChild(name)
	return if j and j:IsA("Motor6D") then j else nil
end

-- Root-space CFrames for every R6 body part, given a solution. Leg poses keep
-- the Animator's current leg pose (walking) and add the stance on top. With
-- `write`, also writes the Motor6D Transforms. Returns nil if the rig is not
-- a complete R6 rig.
local LIMBS = { { "Right Shoulder", "Right Arm" }, { "Left Shoulder", "Left Arm" } }
local LEGS = { { "Right Hip", "Right Leg" }, { "Left Hip", "Left Leg" } }

function ThirdPerson.apply(model: Model, sol: Solution, write: boolean, writeLegs: boolean?): { [string]: CFrame }?
	local root = model:FindFirstChild("HumanoidRootPart")
	local torsoPart = model:FindFirstChild("Torso")
	local rootJoint = joint(root, "RootJoint")
	local neck = joint(torsoPart, "Neck")
	if not rootJoint or not neck then
		return nil
	end
	local parts: { [string]: CFrame } = { Torso = sol.torso, Head = sol.head }
	local writes: { [Motor6D]: CFrame } = {}
	local bases: { [Motor6D]: CFrame } = {}

	writes[rootJoint] = rootJoint.C0:Inverse() * sol.torso * rootJoint.C1
	writes[neck] = neck.C0:Inverse() * sol.torso:Inverse() * sol.head * neck.C1

	for i, names in LIMBS do
		local j = joint(torsoPart, names[1])
		if not j then
			return nil
		end
		parts[names[2]] = sol.arms[i]
		writes[j] = j.C0:Inverse() * sol.torso:Inverse() * sol.arms[i] * j.C1
	end

	for i, names in LEGS do
		local j = joint(torsoPart, names[1])
		if not j then
			return nil
		end
		-- Never read Transform back: a read-back that differs by a rounding error
		-- gets mistaken for the Animator's pose and the stance stacks every frame.
		local base = CFrame.identity
		local hip = j.C0.Position
		-- the animated leg about its own hip, in the unturned torso's space
		local rel = CFrame.new(-hip) * j.C0 * base * j.C1:Inverse()
		local swing = if i == 1 then sol.stance.X else sol.stance.Y
		local leg = CFrame.new(sol.torso * hip) * CFrame.Angles(0, sol.legYaw, 0) * CFrame.Angles(swing, 0, 0) * rel
		parts[names[2]] = leg
		if writeLegs ~= false then
			writes[j] = j.C0:Inverse() * sol.torso:Inverse() * leg * j.C1
		end
	end

	if write then
		for j, t in writes do
			j.Transform = t
		end
	end
	return parts
end

return ThirdPerson
