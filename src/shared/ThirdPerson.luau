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
-- also how far the drawn tip is from the tip the hit sweep uses: apart from
-- it the drawn sword IS the sweep's pose (eye * SwingMath pose), at rest too
-- (the weapon's own SwingMath.idleOf stance), so what is seen is where the
-- rules think the blade is.
--
-- A one-handed weapon (Config.Weapons[...].Hands = 1) is held by the right
-- arm alone, at its pivot: only that hand has to reach the grip, and the left
-- arm is carried free, as a counterweight to the sword arm (offHand).

local Config = require(script.Parent.Config)
local SwingMath = require(script.Parent.SwingMath)

local ThirdPerson = {}

local EYE = Vector3.new(0, Config.EyeHeight, 0)

-- R6 geometry. Index 1 is the right side, 2 the left.
local SHOULDER = { Vector3.new(1, 0.5, 0), Vector3.new(-1, 0.5, 0) } -- shoulder pivots, torso space
local ARM_PIVOT = { Vector3.new(-0.5, 0.5, 0), Vector3.new(0.5, 0.5, 0) } -- the same pivots, arm space
local HAND = Vector3.new(0, -0.8, 0) -- where the grip passes through the fist, arm space
local GRIP = { -0.13, 0.16 } -- sword-space Z of the right (upper) and left (lower) hand, as in first person
ThirdPerson.Grip = GRIP -- (read by tests: both hands must land on every two-handed weapon's grip)
local GRIP_ONE = { 0 } -- a one-handed weapon: the right hand, at the pivot
-- The free arm of a one-handed weapon: the way it points from its shoulder
-- (torso space) with the sword arm at rest on the right, what is added as the
-- sword hand crosses the body to the left (the free arm swings back and out)
-- and as the sword hand is drawn back beside or behind the chest (it reaches
-- forward and up, the shoulders coiling).
local OFF_REST = Vector3.new(-0.12, -0.8, -0.62)
local OFF_CROSS = Vector3.new(-0.3, 0.08, 0.85)
local OFF_COIL = Vector3.new(0.1, 0.25, -0.3)
local OFF_CLEAR = 0.7 -- the free hand keeps this far from the weapon...
local OFF_BACK, OFF_BLADE = 0.3, 3 -- ...from this far behind its pivot to this far up it

-- Sword-space Z of the hands on a weapon's grip: right, then left (none for
-- a one-handed weapon). Do not write to what it returns.
function ThirdPerson.gripOf(weapon: string?): { number }
	return if Config.forWeapon(weapon).Hands == 1 then GRIP_ONE else GRIP
end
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
-- Reaching for a sword the arms cannot hold where it is (see bodyOf): per
-- step, radians of lean per stud the sword would slide back and of turn per
-- stud it would slide sideways, and how far either may go.
local REACH_STEPS = 6
local REACH_LEAN = 0.6
local REACH_LEAN_IN = 0.35
local REACH_LEAN_BACK = 0.2
local REACH_TURN = 0.6
local REACH_TURN_MAX = 0.45
local FEINT_LEAD_TURN = 0.15 -- seconds; a feint turns the body's lead round this gently
-- Pose jumps (given a Memory). Whenever the action pose lands somewhere its
-- motion was not heading (a morph, combo, riposte, feint, flinch, parry, hit
-- stop, a late start...), the body keeps an offset to what was drawn last
-- frame and fades it out while the new motion plays on underneath.
-- The offset is a critically damped spring stepped exactly, so the fade is
-- the same at any frame rate and a second jump mid-fade just restarts from
-- what is on screen, without resetting a clock.
local BLEND_TIME = 0.18 -- seconds for a jump to be 98% faded out (90% by 0.12 s)
local BLEND_RATE = 6 / BLEND_TIME -- spring rate (1/s)
-- The check guesses each signal (grip, tip, the lead pose's grip and tip,
-- rest and drive as studs) on a straight line from the last two frames.
-- Normal motion strays from that guess by its change in speed (sharp starts
-- and stops) times dt, its acceleration times dt^2, and on a curve by the
-- step squared over the curve's radius.
local JUMP_BLADE = 3 -- the tip the check watches, studs from the grip
local JUMP_TOL = 0.03 -- studs
local JUMP_KINK = 8 -- studs/s of sudden speed change the check allows for
local JUMP_ACCEL = 150 -- studs/s^2
local JUMP_BEND = 1 -- studs, the tightest curve the check allows for
local JUMP_SPEED = 45 -- studs/s allowed on the frame after a jump (no velocity yet)
-- `rest` (0..1) is how much the fighter is at rest rather than swinging: 1
-- idle, fading out through the windup and back in through the recovery. It
-- only weights the walk's torso sway. (The sword used to be carried lower at
-- rest, CARRY (-0.25, -0.7, 0.05) studs off the sweep's pose, fading out
-- through the windup: the drawn blade and the hitbox then disagreed by up to
-- 0.75 studs at rest and half that mid-windup. Each weapon's rest stance
-- (SwingMath.idleOf) is now the look at rest, drawn where it is.)
local REST_SIGNAL = 0.75 -- studs the jump check counts a whole change of `rest` as

-- Walking, for characters with no walk animation of their own (dummies: an
-- anchored root slid by the server, so no velocity and no Animate). The cycle
-- advances with distance travelled, not time. Each foot is planted for DUTY
-- of a cycle and stays where it was put on the ground (the drawn body moves
-- and turns over it), then swings, lifted, to where the next step lands.
-- Stopping, the cycle runs on until both feet are back where the stance has
-- them; standing, the feet go with the stance as they always did.
local LEG = 2 -- R6 leg, hip to sole
local HOME = { Vector3.new(0.5, -3, 0), Vector3.new(-0.5, -3, 0) } -- soles under the hips, root space
local LEG_HIP = { Vector3.new(1, -1, 0), Vector3.new(-1, -1, 0) } -- hip pivots, torso space
local LEG_TOP = { Vector3.new(-0.5, 0, 0), Vector3.new(0.5, 0, 0) } -- top of each leg from its pivot
local STEP_SCALE = 0.7 -- half-cycle stride (studs) = STEP_SCALE * sqrt(speed)...
local STEP_MAX = 2.3 -- ...up to this
local STEP_SIDE = 0.6 -- side steps are this much shorter
local STEP_BACK = 0.8 -- and back steps this much
local DUTY = 0.55 -- share of a cycle each foot is planted
local FOOT_REACH = 1.6 -- studs a planted foot may trail before it is dragged
local SETTLE_RATE = 1.8 -- cycles/s at least, while the feet are not home
local SETTLE_EPS = 0.03 -- studs: home
local CATCH_UP = 3 -- cycles/s the cycle may hurry to lift a trailing foot
local LIFT = 0.1 -- swing foot lift: studs, plus...
local LIFT_STRIDE = 0.1 -- ...this much per stud the foot travels
local SWAY = 0.02 -- torso roll over the planted foot, radians per stud of sweep
local WALK_FULL = 1.2 -- studs/s at which the sway is fully in
local WALK_EASE = 0.12 -- seconds; the sway eases in and out
local BOB = 0.08 -- studs: most the walk dips the body (see bodyOf)
-- Motion of an anchored root, as drawn
local FLAT = Vector3.new(1, 0, 1)
local VEL_SMOOTH = 0.08 -- seconds; eases the stepped MoveVelocity
local EST_SMOOTH = 0.12 -- seconds; the estimate from root steps when there is none
local TELEPORT_STEP = 4 -- studs in one frame: a teleport, not a step
local DRAW_SMOOTH = 0.06 -- seconds; the drawn root closes on the replicated one
local DRAW_SNAP = 1.5 -- studs; further than this and it just snaps

-- One walk pose: each foot's step (X/Z: how far the walk moves the sole from
-- where the stance puts it, root space studs; Y: lift) and the torso roll.
export type Gait = {
	legs: { Vector3 }, -- right, left
	sway: number,
	rest: { Vector3 }?, -- set by the solve: where the stance puts each sole, off HOME (flat)
}

export type Solution = {
	torso: CFrame, -- root space
	head: CFrame,
	arms: { CFrame }, -- right, left
	sword: CFrame,
	shift: Vector3, -- sword slide away from the true pose
	legYaw: number,
	stance: Vector2, -- right leg swing, left leg swing (radians, + forward)
	gait: Gait?, -- walk steps on top of the stance
}

-- What the body is posed from: the sword before any slide (root space), the
-- torso angles and the leg stance. Everything else is solved from these.
-- `grip`: where the hands hold it (gripOf).
type Targets = { sword: CFrame, yaw: number, lean: number, roll: number, stance: Vector2, grip: { number } }
-- drawn minus solved, for each target: the sword's grip, its turn (a
-- rotation vector, the short way round), yaw / lean / roll and the stance
type Offset = { Vector3 }

-- One per character, kept by the caller. Start a fresh one (or none) after a
-- respawn or when the character streams in, so nothing blends from garbage.
export type Memory = {
	dt: number, -- seconds since the last solve, set by the caller
	shift: Vector3?,
	sig: { Vector3 }?, -- jump check: last frame's signals...
	sigBefore: { Vector3 }?, -- ...the frame before's (nil right after a jump)...
	sigDt: number?, -- ...and the time between them
	drawn: Targets?, -- what was drawn last frame
	offset: Offset?, -- the jump being faded out...
	offsetVel: Offset?, -- ...and how fast it is fading
}

local function bodyAngles(sword: CFrame, pitch: number, grip: { number }): (number, number, number)
	local mid = sword * Vector3.new(0, 0, (grip[1] + grip[#grip]) / 2)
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

-- The walk's turn of a leg about its top (root-space axes): the shortest turn
-- that moves the sole of a leg hanging along `down` (top to sole, studs) by
-- `foot` (X/Z) across the ground. Also returns how far that sole is then off
-- flat ground, the lift not counted.
local function stepTurn(down: Vector3, foot: Vector3): (CFrame, number)
	local x, z = down.X + foot.X, down.Z + foot.Z
	local m = math.sqrt(x * x + z * z)
	local reach = LEG * 0.95
	if m > reach then
		x, z, m = x * reach / m, z * reach / m, reach
	end
	local want = Vector3.new(x, -math.sqrt(LEG * LEG - m * m), z)
	local axis = down:Cross(want)
	local s = axis.Magnitude
	local turn = if s > 1e-6 then CFrame.fromAxisAngle(axis / s, math.atan2(s, down:Dot(want))) else CFrame.identity
	return turn, LEG + want.Y
end

-- How far a leg's sole is off flat ground before the body drops: the stance
-- swing, turned with the legs, then the walk step and its lift.
local function legRise(swing: number, legYaw: number, foot: Vector3): number
	local down = (CFrame.Angles(0, legYaw, 0) * CFrame.Angles(swing, 0, 0)):VectorToWorldSpace(Vector3.new(0, -LEG, 0))
	local _, rise = stepTurn(down, foot)
	return rise + foot.Y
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

-- Slide the sword until every hand on it is within arm's reach and outside the body.
local function solveShift(torso: CFrame, sword: CFrame, grip: { number }): Vector3
	local shift = Vector3.zero
	local n = #grip
	local pivots, hands = table.create(n), table.create(n)
	for i = 1, n do
		pivots[i], hands[i] = torso * SHOULDER[i], sword * Vector3.new(0, 0, grip[i])
	end
	for _ = 1, 10 do
		for i = 1, n do
			local d = hands[i] + shift - pivots[i]
			local m = d.Magnitude
			if m > REACH_MAX then
				shift -= d * (1 - REACH_MAX / m)
			elseif m < REACH_MIN then
				local dir = m > 1e-4 and d / m or torso.LookVector
				shift += dir * (REACH_MIN - m)
			end
		end
		for i = 1, n do
			shift += keepOut(torso, hands[i] + shift)
		end
	end
	-- if the limits cannot all be met, keeping the hands on the arms wins
	for i = 1, n do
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

-- Where the free hand of a one-handed weapon is carried (root space), from
-- where the sword hand is against the chest: a smooth function of the two,
-- so it never jumps while they do not. The rigid arm only takes its direction.
local function offHand(torso: CFrame, swordHand: Vector3, sword: CFrame): Vector3
	local q = torso:PointToObjectSpace(swordHand)
	local cross = smooth((0.5 - q.X) / 1.5)
	local coil = smooth((q.Z + 0.9) / 0.9)
	local dir = OFF_REST + OFF_CROSS * cross + OFF_COIL * coil
	local at = torso * (SHOULDER[2] + dir.Unit * REACH)
	-- out of the weapon's way: straight away from the nearest point of it
	local look = sword.LookVector
	local along = math.clamp((at - sword.Position):Dot(look), -OFF_BACK, OFF_BLADE)
	local away = at - (sword.Position + look * along)
	local gap = away.Magnitude
	if gap < OFF_CLEAR then
		at += (if gap > 1e-4 then away / gap else -torso.RightVector) * (OFF_CLEAR - gap)
	end
	return at + keepOut(torso, at) -- and never inside the body
end

-- The targets for an eye-space sword pose. `lead` is the pose a moment
-- later (the body leads the sword), `drive` 0..1 how hard the swing is
-- pushing right now, `still` 0..1 how much the feet are planted (1 when not
-- walking). The sword is the pose seen from the eye, exactly as the sweep
-- places it.
local function targetsOf(pose: CFrame, pitch: number, lead: CFrame?, drive: number?, still: number?, weapon: string?): Targets
	local eye = CFrame.new(EYE) * CFrame.Angles(pitch, 0, 0)
	local planted = still or 1
	local push = drive or 0
	local grip = ThirdPerson.gripOf(weapon)
	local yaw, lean, roll = bodyAngles(eye * (lead or pose), pitch, grip)
	return {
		grip = grip,
		sword = eye * pose,
		yaw = yaw,
		lean = lean + LEAN_DRIVE * push, -- weight goes into the cut
		roll = roll,
		stance = Vector2.new(
			-(STANCE_BACK + STANCE_DRIVE * 0.6 * push) * planted,
			(STANCE_FRONT + STANCE_DRIVE * push) * planted
		),
	}
end

-- The whole body from its targets: the torso, the sword slid to where the
-- rigid arms can hold it, the arms on the grip (a one-handed weapon: the
-- right arm, the left carried free) and the head. `memory`
-- smooths the sword slide over time; without it the solve is stateless.
local function bodyOf(tg: Targets, pitch: number, memory: Memory?, gait: Gait?): Solution
	local stance = tg.stance
	local legYaw = -tg.yaw * LEG_FOLLOW
	-- the body drops until the lower sole is on the ground (with a walk, the
	-- planted foot: the swinging one is lifted)
	local drop = 2 * (1 - math.cos(math.min(-stance.X, stance.Y)))
	if gait then
		-- rigid legs: a long step can only touch down if the body dips, twice a
		-- cycle, which reads as bouncing; only BOB of that dip is let through
		-- (softly) and the foot at the end of its step sits a little off the
		-- ground instead, as a heel or toe would
		local stand = math.max(0, math.min(legRise(stance.X, legYaw, Vector3.zero), legRise(stance.Y, legYaw, Vector3.zero)))
		local walk = math.max(0, math.min(legRise(stance.X, legYaw, gait.legs[1]), legRise(stance.Y, legYaw, gait.legs[2])))
		drop = stand + BOB * math.tanh((walk - stand) / BOB)
	end
	local torso = torsoFrame(tg.yaw, tg.lean, tg.roll, drop)
	local sword = tg.sword
	local grip = tg.grip
	local shift = solveShift(torso, sword, grip)
	-- Reach: where the rigid arms cannot hold the sword where the pose puts
	-- it (looking well up or down, a wide cut), the chest leans and turns
	-- toward it first, within limits, and only what is left over slides the
	-- sword; so the drawn blade stays on the pose the hit sweep uses.
	local lean, yaw = tg.lean, tg.yaw
	for _ = 1, REACH_STEPS do
		if shift.Magnitude < 1e-3 then
			break
		end
		-- the sword pushed back (+Z) means the hands are too far forward: lean
		-- in; pushed right (+X), they are too far left: turn left
		lean = math.clamp(lean + shift.Z * REACH_LEAN, tg.lean - REACH_LEAN_BACK, tg.lean + REACH_LEAN_IN)
		yaw = math.clamp(yaw - shift.X * REACH_TURN, tg.yaw - REACH_TURN_MAX, tg.yaw + REACH_TURN_MAX)
		torso = torsoFrame(yaw, lean, tg.roll, drop)
		shift = solveShift(torso, sword, grip)
	end
	if gait then
		-- where the stance alone puts the soles, for the next step of the walk
		local rest = table.create(2)
		for i = 1, 2 do
			local turn = CFrame.Angles(0, legYaw, 0) * CFrame.Angles(if i == 1 then stance.X else stance.Y, 0, 0)
			local sole = torso * LEG_HIP[i] + turn * (LEG_TOP[i] + Vector3.new(0, -LEG, 0))
			rest[i] = (sole - HOME[i]) * FLAT
		end
		gait.rest = rest
	end
	-- The reach and body limits are not all convex, so the slide can switch
	-- branch abruptly on rare frames; with a Memory it is eased instead.
	if memory then
		if memory.shift then
			shift = memory.shift:Lerp(shift, 1 - math.exp(-math.max(memory.dt, 0) / SHIFT_SMOOTH))
		end
		memory.shift = shift
	end
	sword = CFrame.new(shift) * sword

	local rightHand = sword * Vector3.new(0, 0, grip[1])
	local arms = {
		armFrame(torso, 1, rightHand),
		armFrame(torso, 2, if grip[2] then sword * Vector3.new(0, 0, grip[2]) else offHand(torso, rightHand, sword)),
	}

	-- head looks along the eye, turning only a little with the chest
	local look = CFrame.Angles(0, -tg.yaw * 0.2, 0) * CFrame.Angles(pitch * 0.7, 0, 0)
	local neck = torso * CFrame.new(0, 1, 0)
	local head = CFrame.new(neck.Position) * look * CFrame.new(0, 0.5, 0)

	return {
		torso = torso,
		head = head,
		arms = arms,
		sword = sword,
		shift = shift,
		legYaw = legYaw,
		stance = stance,
		gait = gait,
	}
end

-- Solve the body for an eye-space sword pose (see targetsOf). Pose jumps are
-- only blended by solveAction. (`_carry` is no longer used: the sword is
-- never carried off its pose.) `weapon`: the weapon held (nil = the default),
-- for how many hands hold it.
function ThirdPerson.solve(
	pose: CFrame,
	pitch: number,
	lead: CFrame?,
	drive: number?,
	still: number?,
	_carry: number?,
	memory: Memory?,
	weapon: string?
): Solution
	return bodyOf(targetsOf(pose, pitch, lead, drive, still, weapon), pitch, memory)
end

-- Jumps ---------------------------------------------------------------------------

-- What the jump check watches: only what the action timeline drives, so
-- looking around and walking never count as a jump.
local function signalsOf(pose: CFrame, lead: CFrame, rest: number, drive: number): { Vector3 }
	local tip = Vector3.new(0, 0, -JUMP_BLADE)
	return {
		pose.Position,
		pose * tip,
		lead.Position,
		lead * tip,
		Vector3.new(rest * REST_SIGNAL, drive * 0.5, 0),
	}
end

-- Whether this frame's signals land further from where last frame's motion
-- was heading than normal motion can.
local function jumped(memory: Memory, sig: { Vector3 }, dt: number): boolean
	local last, before = memory.sig, memory.sigBefore
	if not last then
		return false
	end
	local base = JUMP_TOL + JUMP_KINK * dt + JUMP_ACCEL * dt * dt
	local scale = if before then dt / math.max(memory.sigDt or dt, 1e-3) else 0
	for i, s in sig do
		local guess, tol = last[i], base + JUMP_SPEED * dt
		if before then
			local step = (last[i] - before[i]) * scale
			guess += step
			tol = base + step:Dot(step) / JUMP_BEND
		end
		if (s - guess).Magnitude > tol then
			return true
		end
	end
	return false
end

-- drawn minus now
local function offsetOf(drawn: Targets, now: Targets): Offset
	local axis, angle = (drawn.sword.Rotation * now.sword.Rotation:Inverse()):ToAxisAngle()
	if angle ~= angle or axis.Magnitude < 0.5 then
		axis, angle = Vector3.xAxis, 0
	elseif angle > math.pi then
		axis, angle = -axis, 2 * math.pi - angle
	end
	return {
		drawn.sword.Position - now.sword.Position,
		axis * angle,
		Vector3.new(drawn.yaw - now.yaw, drawn.lean - now.lean, drawn.roll - now.roll),
		Vector3.new(drawn.stance.X - now.stance.X, drawn.stance.Y - now.stance.Y, 0),
	}
end

-- now plus the offset; the sword turns about its grip
local function withOffset(tg: Targets, off: Offset): Targets
	local rot = tg.sword.Rotation
	local turn = off[2]
	local angle = turn.Magnitude
	if angle > 1e-6 then
		rot = CFrame.fromAxisAngle(turn / angle, angle) * rot
	end
	local body, legs = off[3], off[4]
	return {
		grip = tg.grip,
		sword = rot + (tg.sword.Position + off[1]),
		yaw = tg.yaw + body.X,
		lean = tg.lean + body.Y,
		roll = tg.roll + body.Z,
		stance = tg.stance + Vector2.new(legs.X, legs.Y),
	}
end

-- Steps the offset spring by dt (exact, so any frame rate fades the same);
-- returns false once it has settled.
local function fade(off: Offset, vel: Offset, dt: number): boolean
	local w = BLEND_RATE
	local e = math.exp(-w * dt)
	local moving = false
	for i, x in off do
		local v = vel[i]
		local k = (v + x * w) * dt
		x, v = (x + k) * e, (v - k * w) * e
		off[i], vel[i] = x, v
		if x.Magnitude > 1e-3 or v.Magnitude > 1e-2 then
			moving = true
		end
	end
	return moving
end

-- A feint being drawn: `action` was dropped `cut` seconds into its windup,
-- `since` seconds ago (see SwingMath.feintPose). Only the caller can tell a
-- feint from a flinch or a disarm, which cancel the same way and should snap.
-- `late`: the caller had already drawn the swing past `cut` (it saw the
-- cancel after the windup had ended), so the pull-back does not carry on
-- from what is on screen and the usual jump fade joins the two up.
export type Feint = { action: string, cut: number, since: number, late: boolean? }

-- Solve for an action `t` seconds in (any unknown action or out-of-range
-- time is the idle guard). `speed` is the root's horizontal speed. With
-- `feint` and no action, the sword checks the feinted swing and returns to
-- guard (SwingMath.feintPose) instead of falling back to rest at once.
-- With a Memory, a jump in the pose (judged from the pose itself, whatever
-- caused it) is faded out over BLEND_TIME from what was drawn last frame,
-- while the new motion plays on underneath: nothing pops and nothing is late.
-- The targets are blended and the body re-solved, so the hands stay on the
-- grip throughout. `gait` (from stepMotion) walks the legs under whatever the
-- action does; its torso sway fades out through a strike. `weapon`: the
-- fighter's weapon, whose timing the action and the feint follow (nil = the
-- default weapon); every weapon swings the same paths, and a one-handed one
-- is held in the right hand alone.
function ThirdPerson.solveAction(
	action: string,
	t: number,
	pitch: number,
	speed: number?,
	memory: Memory?,
	gait: Gait?,
	feint: Feint?,
	weapon: string?
): Solution
	local pose, phase, progress = SwingMath.poseAt(action, t, weapon)
	-- the lead fades in over the first LEAD seconds so starting an action
	-- does not snap the body
	local lead = SwingMath.poseAt(action, t + math.clamp(t, 0, LEAD), weapon)
	local drive = if phase == "Release" then math.sin(math.pi * progress) else 0
	local still = 1 - math.clamp(((speed or 0) - 1) / 5, 0, 1)
	local rest = if phase == "Windup"
		then 1 - smooth(progress)
		elseif phase == "Release" then 0
		elseif phase == "Recovery" then smooth(progress)
		else 1
	local feintCfg = feint and Config.forWeapon(weapon).Actions[feint.action]
	local feinting = false
	if feint and feintCfg and phase == "Idle" and feint.since < SwingMath.feintRecoverTime() then
		-- the pull-back carries on from the windup without a break (its sharp
		-- check is meant), so the jump check stands down while it plays
		feinting = not feint.late
		local back
		pose, back = SwingMath.feintPose(feint.action, feint.cut, feint.since, weapon)
		-- the lead turns from the swing that was coming to the pull-back over
		-- FEINT_LEAD_TURN seconds; that swing stops at the end of its windup
		-- (or where the lead already was), so the body never lurches into
		-- the release
		local function leadTime(at: number): number
			return at + math.clamp(at, 0, LEAD)
		end
		local stop = math.max(feintCfg.windup, leadTime(feint.cut))
		local ahead = SwingMath.poseAt(feint.action, math.min(leadTime(feint.cut + feint.since), stop), weapon)
		lead = ahead:Lerp(
			SwingMath.feintPose(feint.action, feint.cut, feint.since + LEAD, weapon),
			smooth(feint.since / FEINT_LEAD_TURN)
		)
		-- back at rest as the sword comes home, from where the windup had it
		local from = 1 - smooth(feint.cut / feintCfg.windup)
		rest = from + (1 - from) * back
	end
	local tg = targetsOf(pose, pitch, lead, drive, still, weapon)
	if gait then
		tg.roll += gait.sway * rest
	end
	if memory then
		local dt = math.max(memory.dt, 0)
		local sig = signalsOf(pose, lead, rest, drive)
		local drawn = memory.drawn
		local step = dt
		if not feinting and jumped(memory, sig, dt) then
			-- the motion that led here is no guide to the next frame
			memory.sigBefore, memory.sigDt = nil, nil
			if drawn then
				-- start from what is on screen; a fade in progress keeps its speed
				memory.offset = offsetOf(drawn, tg)
				memory.offsetVel = memory.offsetVel or { Vector3.zero, Vector3.zero, Vector3.zero, Vector3.zero }
				-- it happened some time in the last frame: half a frame ago on average
				step = dt / 2
			end
		else
			memory.sigBefore, memory.sigDt = memory.sig, dt
		end
		memory.sig = sig
		local off, vel = memory.offset, memory.offsetVel
		if off and vel then
			if fade(off, vel, step) then
				tg = withOffset(tg, off)
			else
				memory.offset, memory.offsetVel = nil, nil
			end
		end
		memory.drawn = tg
	end
	return bodyOf(tg, pitch, memory, gait)
end

-- Walking -------------------------------------------------------------------------

-- One foot: its step off home (root space, flat), where it lifted off, where
-- it is planted (world; nil while swinging) and its lift.
type Foot = { o: Vector3, from: Vector3, at: Vector3?, lift: number }

-- Per character, kept by the caller (fresh after a respawn or stream-in).
export type Motion = {
	pos: Vector3?, -- the root's position last frame
	est: Vector3, -- velocity estimated from the root's steps (world, flat)
	vel: Vector3, -- smoothed velocity the walk and the drawing use
	draw: Vector3?, -- where the root is drawn (world)
	teleport: number?, -- the last MoveTeleport seen
	dir: Vector3, -- direction of travel, root space (flat, unit)
	phase: number, -- walk cycle, in cycles (the right foot plants at 0)
	weight: number, -- 0 standing .. 1 walking (eased)
	feet: { Foot }, -- right, left
	gait: Gait?, -- last frame's walk pose (with the stance soles the solve put on it)
	rest: { Vector3 }?, -- the stance soles the frame before
}

local NO_REST = { Vector3.zero, Vector3.zero }

function ThirdPerson.newMotion(): Motion
	local function foot(): Foot
		return { o = Vector3.zero, from = Vector3.zero, lift = 0 }
	end
	return {
		est = Vector3.zero,
		vel = Vector3.zero,
		dir = Vector3.new(0, 0, -1),
		phase = 0,
		weight = 0,
		feet = { foot(), foot() },
	}
end

-- Follows an anchored root that the server slides along (its velocity reads
-- zero): returns where to draw the body (a root-space offset from the
-- replicated root), the walk pose and the speed the solve should use.
-- `moveVel` / `teleport` are the model's MoveVelocity / MoveTeleport
-- attributes (anything else: the velocity is estimated from the root's
-- steps). The replicated root moves in steps, not every frame, so the body
-- is drawn from a root that runs on at the smoothed velocity and closes on
-- the replicated one; the walk cycle runs off that same velocity.
function ThirdPerson.stepMotion(m: Motion, root: CFrame, moveVel: any, teleport: any, dt: number): (CFrame, Gait, number)
	dt = math.max(dt, 0)
	local pos = root.Position
	local last = m.pos
	local reset = last == nil
		or ((pos - last) * FLAT).Magnitude > TELEPORT_STEP
		or (typeof(teleport) == "number" and m.teleport ~= nil and teleport ~= m.teleport)
	if typeof(teleport) == "number" then
		m.teleport = teleport
	end
	m.pos = pos
	if reset then
		m.est, m.vel, m.draw, m.weight = Vector3.zero, Vector3.zero, pos, 0
	elseif dt > 0 then
		local raw = (pos - last :: Vector3) * FLAT / dt
		m.est += (raw - m.est) * (1 - math.exp(-dt / EST_SMOOTH))
		local target = if typeof(moveVel) == "Vector3" then moveVel * FLAT else m.est
		m.vel += (target - m.vel) * (1 - math.exp(-dt / VEL_SMOOTH))
		local draw = (m.draw or pos) + m.vel * dt
		local err = pos - draw
		if err.Magnitude > DRAW_SNAP then
			draw = pos
		else
			draw += err * (1 - math.exp(-dt / DRAW_SMOOTH))
		end
		m.draw = draw
	end

	local drawn = CFrame.new(m.draw or pos) * root.Rotation
	-- where the stance (last frame's solve) puts each sole, off HOME: the feet
	-- settle there, and a planted foot follows it as far as the body is
	-- standing rather than walking
	local known = if m.gait then m.gait.rest else nil
	local before = m.rest
	m.rest = known
	local rest = known or NO_REST
	local lastRest = before or rest
	if reset or (known and not before) then
		for i, f in m.feet do
			f.o, f.from, f.lift, f.at = rest[i], rest[i], 0, drawn * (HOME[i] + rest[i])
		end
	end

	local v = root:VectorToObjectSpace(m.vel) * FLAT
	local speed = v.Magnitude
	if speed > 0.05 then
		m.dir = v / speed
	end
	local walking = smooth(speed / WALK_FULL)
	m.weight += (walking - m.weight) * (1 - math.exp(-dt / WALK_EASE))
	local dir = m.dir
	-- side and back steps are shorter (and quicker)
	local scale = 1 - (1 - STEP_SIDE) * dir.X * dir.X - (1 - STEP_BACK) * math.max(dir.Z, 0) ^ 2
	local half = math.min(STEP_SCALE * math.sqrt(speed), STEP_MAX) * scale
	local sweep = DUTY * 2 * half
	local rate = if half > 1e-4 then speed / (2 * half) else 0 -- cycles/s
	-- slowing to a stop, the cycle runs on to bring the feet home
	for i, f in m.feet do
		if (f.o - lastRest[i]).Magnitude > SETTLE_EPS or f.lift > 1e-3 then
			rate = math.max(rate, SETTLE_RATE * (1 - walking))
			break
		end
	end
	m.phase = (m.phase + rate * dt) % 1
	-- the next step lands half a sweep ahead; stepping sideways the feet only
	-- ever move outward, so they never cross
	local lands = table.create(2)
	for i, f in m.feet do
		local side = if i == 1 then 1 else -1
		local land = rest[i] + dir * (sweep / 2) + Vector3.new(side * sweep / 2 * math.abs(dir.X), 0, 0)
		lands[i] = land
		-- however the speed or heading changed, a planted foot lifts off once
		-- it has trailed a whole sweep from where its step landed (the cycle
		-- hurries, so the swinging foot does not jump)
		local u = (m.phase + (i - 1) * 0.5) % 1
		if f.at and u < DUTY and speed > 0.05 then
			local along = (drawn:PointToObjectSpace(f.at :: Vector3) - HOME[i]):Dot(dir)
			local due = DUTY * math.min((land:Dot(dir) - along) / math.max(sweep, 1e-3), 1)
			if due > u then
				m.phase = (m.phase + math.min(due - u, CATCH_UP * dt)) % 1
			end
		end
	end
	local legs = table.create(2)
	for i, f in m.feet do
		local land = lands[i]
		local u = (m.phase + (i - 1) * 0.5) % 1
		if u < DUTY then
			if not f.at then
				-- just landed: where the swing ended, carried back since
				f.at = drawn * (HOME[i] + land - v * (if rate > 0 then u / rate else 0))
			end
			-- planted: it stays put on the ground while the body moves over it
			local o = (drawn:PointToObjectSpace(f.at :: Vector3) - HOME[i]) * FLAT
				+ (rest[i] - lastRest[i]) * (1 - m.weight)
			local off = o - rest[i]
			if off.Magnitude > FOOT_REACH then
				o = rest[i] + off.Unit * FOOT_REACH
			end
			f.at = drawn * (HOME[i] + o)
			f.o, f.from, f.lift = o, o, 0
		else
			-- swinging: a cubic from lift-off to the landing spot that leaves and
			-- lands at the planted foot's speed, so it never jerks
			f.at = nil
			local w = (u - DUTY) / (1 - DUTY)
			local slope = if rate > 0 then v * (-(1 - DUTY) / rate) else Vector3.zero
			local w2, w3 = w * w, w * w * w
			f.o = (2 * w3 - 3 * w2 + 1) * f.from
				+ (w3 - 2 * w2 + w) * slope
				+ (3 * w2 - 2 * w3) * land
				+ (w3 - w2) * slope
			local travel = (land - f.from).Magnitude
			f.lift = (LIFT + LIFT_STRIDE * travel) * math.min(1, travel / 0.3) * math.sin(math.pi * w)
		end
		legs[i] = Vector3.new(f.o.X - rest[i].X, f.lift, f.o.Z - rest[i].Z)
	end
	-- the torso rolls a little over the planted foot (the right one at DUTY / 2)
	local sway = -SWAY * sweep * m.weight * math.cos(2 * math.pi * (m.phase - DUTY / 2))
	local gait: Gait = { legs = legs, sway = sway }
	m.gait = gait -- the solve records the stance soles on it
	return root:ToObjectSpace(drawn), gait, speed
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

-- Root-space CFrames for every R6 body part, given a solution: the stance
-- legs (plus the solution's walk steps, if any), the rest as solved. With
-- `write`, also writes the Motor6D Transforms. `at` (root space, from
-- stepMotion) moves the whole drawn body off the root. Returns nil if the rig
-- is not a complete R6 rig.
local LIMBS = { { "Right Shoulder", "Right Arm" }, { "Left Shoulder", "Left Arm" } }
local LEGS = { { "Right Hip", "Right Leg" }, { "Left Hip", "Left Leg" } }

function ThirdPerson.apply(
	model: Model,
	sol: Solution,
	write: boolean,
	writeLegs: boolean?,
	at: CFrame?
): { [string]: CFrame }?
	local root = model:FindFirstChild("HumanoidRootPart")
	local torsoPart = model:FindFirstChild("Torso")
	local rootJoint = joint(root, "RootJoint")
	local neck = joint(torsoPart, "Neck")
	if not rootJoint or not neck then
		return nil
	end
	local torso = if at then at * sol.torso else sol.torso
	local parts: { [string]: CFrame } = { Torso = torso, Head = if at then at * sol.head else sol.head }
	local writes: { [Motor6D]: CFrame } = {}

	writes[rootJoint] = rootJoint.C0:Inverse() * torso * rootJoint.C1
	writes[neck] = neck.C0:Inverse() * sol.torso:Inverse() * sol.head * neck.C1

	for i, names in LIMBS do
		local j = joint(torsoPart, names[1])
		if not j then
			return nil
		end
		parts[names[2]] = if at then at * sol.arms[i] else sol.arms[i]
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
		local foot = if sol.gait then sol.gait.legs[i] else nil
		if foot then
			-- the walk step turns the leg about its top, then lifts it into the hip
			local top = leg * Vector3.new(0, LEG / 2, 0)
			local turn = stepTurn(leg:VectorToWorldSpace(Vector3.new(0, -LEG, 0)), foot)
			leg = CFrame.new(top + Vector3.new(0, foot.Y, 0)) * turn * CFrame.new(-top) * leg
		end
		parts[names[2]] = if at then at * leg else leg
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
