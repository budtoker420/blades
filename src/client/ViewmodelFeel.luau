--!strict
-- Purely visual life for the first-person viewmodel. Nothing here touches
-- the pose the hit sweep uses: BladesClient sweeps with the authored pose and
-- only draws through these.
--
--   * Blend: whenever the authored pose jumps (a new action starts before the
--     last one settled, a feint, a morph, being parried, a combo) the drawn
--     pose keeps an offset to where it was and lets it fade, so the new
--     motion carries on underneath instead of the sword teleporting.
--   * Motion: the viewmodel trails camera turns and settles, leans against
--     the way the body moves, floats on a jump and dips on landing, bobs
--     with the walk, drifts and breathes at rest (harder when out of
--     breath), eases toward the screen centre when looking far up or down,
--     is drawn up into view when it comes out and recoils on a hit. Heavier
--     weapons trail further and settle slower. While a swing plays most of
--     it is turned down, so the drawn blade stays close to where it hits.
--
-- Springs are stepped in small fixed steps and every rate is in seconds, so
-- the feel is the same at any frame rate.

local ViewmodelFeel = {}

ViewmodelFeel.Tuning = {
	BlendTime = 0.16, -- seconds for a pose jump to fade out

	-- weight (MotionInput.weight, 1 = longsword; ViewmodelFeel.weaponWeight)
	WeightMin = 0.6, -- lightest weight used
	WeightMax = 1.6, -- heaviest weight used
	WeightSlow = 0.5, -- spring frequencies scale by weight ^ -this (heavy: slower)
	WeightLag = 0.5, -- turn lag and lean scale by weight ^ this (heavy: trails further)
	WeightEase = 0.25, -- seconds a new weight eases in over
	WeightWindup = 2, -- weaponWeight: (strike windup / the longsword's) ^ this...
	WeightReach = 0.5, -- ...times (blade tip / the longsword's) ^ this

	-- while a swing plays (MotionInput.swinging) the lean, float, look shift
	-- and idle drift keep this share, so the drawn blade stays near the sweep
	InSwing = 0.15,
	SwingEase = 0.08, -- seconds that share eases in and out over

	TurnLag = 0.02, -- the viewmodel trails a camera turn by this many seconds...
	TurnLagMax = math.rad(4.5), -- ...up to this angle
	TurnInSwing = 0.3, -- share of the turn lag kept while swinging (the drawn blade trails the sweep by the lag)
	TurnRoll = 0.35, -- it leans into a yaw by this share of the lag
	TurnShift = 0.25, -- and slides this many studs per radian of lag
	Pivot = Vector3.new(0.25, -0.8, -0.9), -- eye-space point the lag turns about
	SwayFreq = 5.5, -- lag spring, Hz
	SwayDamp = 0.82, -- lag spring damping ratio (1 = no overshoot; was 0.75: ~1% overshoot now, 3% before)

	BobStride = 0.105, -- walk bob cycles per stud travelled
	BobFull = 16, -- walk speed that gets the full bob
	Bob = Vector3.new(0.024, 0.032, 0.008), -- side, up and fore-aft amplitude, studs
	BobRoll = math.rad(0.8), -- roll with each stride
	BobPitch = math.rad(0.4), -- the blade nods forward as each foot lands
	BobInSwing = 0.3, -- share of the bob kept while swinging (was 0.6: it shook the drawn blade off the sweep)
	BobEase = 0.15, -- seconds the bob fades in and out over

	-- lean: the weapon trails the body's motion (eye-space velocity, through
	-- a spring so starts and stops carry weight)
	LeanFull = 16, -- speed that gets the full lean, studs/s
	LeanMax = 1.25, -- the lean stops growing past this share of LeanFull
	LeanFreq = 2.4, -- lean spring, Hz
	LeanDamp = 0.8, -- lean spring damping ratio
	LeanSide = 0.03, -- studs slid against a strafe at full speed
	LeanRoll = math.rad(2.2), -- roll against a strafe at full speed (the tip trails)
	LeanFore = 0.03, -- studs pulled back moving forward (pushed out backing off)
	LeanPitch = math.rad(1.2), -- the tip tips back moving forward at full speed

	-- airborne: the hands float up while rising and sink while falling
	AirLift = 0.0012, -- studs per stud/s of vertical speed...
	AirMax = 0.045, -- ...up to this far
	AirTilt = math.rad(1.5), -- the tip nods forward this much at full float (back when sinking)

	-- idle drift: slow sines at unrelated rates, so it never repeats; each
	-- channel is { Hz, phase, Hz, phase }, the two weighted 0.6 and 0.4
	IdleDrift = Vector3.new(0.004, 0.003, 0.002), -- peak studs, side / up / fore-aft
	IdleRoll = math.rad(0.3), -- peak roll
	IdlePitch = math.rad(0.2), -- peak pitch
	IdleWaves = {
		x = { 0.083, 0.0, 0.211, 1.3 },
		y = { 0.117, 2.1, 0.293, 0.4 },
		z = { 0.061, 4.0, 0.173, 2.6 },
		roll = { 0.071, 1.1, 0.239, 5.2 },
		pitch = { 0.097, 3.3, 0.257, 0.8 },
	},
	IdleEase = 0.6, -- seconds the drift fades in at rest and out on the move

	BreathRate = 0.26, -- Hz
	Breath = 0.007, -- studs
	BreathPitch = math.rad(0.35), -- pitch at the top of a breath
	BreathMoving = 0.25, -- share of the breath kept while moving or swinging
	BreathEase = 0.4, -- seconds the breath fades over
	TiredBelow = 0.35, -- stamina share under which breathing gets heavier
	TiredRate = 2.2, -- breath rate times this when out of stamina
	TiredDepth = 2.5, -- breath depth times this when out of stamina
	TiredEase = 1.0, -- seconds the heavy breathing eases in and out over

	-- looking far up or down: the weapon eases toward the screen centre and
	-- tilts a little as a weapon held level would
	LookDead = math.rad(15), -- pitch before the shift starts...
	LookFull = math.rad(75), -- ...and where it is full
	LookShift = Vector3.new(-0.035, 0.025, 0), -- studs at full (left and up: toward the centre)
	LookTilt = 0.04, -- the weapon is pitched back by this share of the look pitch
	LookEase = 0.05, -- seconds the look pitch is smoothed over (twice over, so a cut starts gently)

	-- drawing the weapon (Motion:equip): the arm swings up from hanging low,
	-- turning about the shoulder, and settles
	EquipFreq = 2.6, -- draw spring, Hz (settles in ~0.35 s)
	EquipDamp = 0.72, -- draw spring damping ratio (a ~4% settle past rest)
	EquipPivot = Vector3.new(0.5, -1.3, 0.4), -- eye-space point the draw turns about (the right shoulder, low)
	EquipTilt = Vector3.new(math.rad(-80), math.rad(5), math.rad(-20)), -- pitch, yaw, roll at the start (out of view)
	EquipDrop = Vector3.new(0.1, -0.5, 0), -- and studs moved, there
	EquipDip = 0.15, -- a weapon change while in view dips this share of the way down...
	EquipDipTime = 0.35, -- ...and is back up after this many seconds (eased both ways)

	KickFreq = 5, -- landing / hit spring, Hz
	KickDamp = 0.6, -- landing / hit spring damping ratio (was 0.5: a landing bounced 16%, now 9%)
	LandDip = 0.05, -- studs/s pushed down per stud/s of landing speed
	LandDipMax = 3, -- studs/s, the hardest landing push
	LandPitch = 0.012, -- rad/s of pitch per stud/s of landing speed
	HitRecoil = 1.6, -- studs/s the hands bounce back on a hit
	HitTwist = 1.2, -- rad/s the blade bounces back on a hit
}

local STEP = 1 / 240
local MAX_DT = 1 / 15

-- one damped spring step towards target (x and v are any vector type)
local function spring(x: Vector3, v: Vector3, target: Vector3, freq: number, damp: number, dt: number): (Vector3, Vector3)
	local w = 2 * math.pi * freq
	local a = (target - x) * (w * w) - v * (2 * damp * w)
	v += a * dt
	return x + v * dt, v
end

-- Blend --------------------------------------------------------------------------

export type Blend = {
	last: CFrame?,
	key: any,
	t: number,
	offsetPos: Vector3,
	offsetRot: CFrame,
	age: number,
	step: (self: Blend, dt: number, pose: CFrame, key: any, t: number) -> CFrame,
	jump: (self: Blend, from: CFrame?) -> (),
}

local Blend = {}
Blend.__index = Blend

function ViewmodelFeel.blend(): Blend
	local self = setmetatable({
		last = nil,
		key = nil,
		t = 0,
		offsetPos = Vector3.zero,
		offsetRot = CFrame.identity,
		age = math.huge,
	}, Blend)
	return self :: any
end

-- Start fading from `from` (default: what was drawn last).
function Blend.jump(self: Blend, from: CFrame?)
	self.key = {} -- forces the next step to treat its pose as a jump
	if from then
		self.last = from
	end
end

-- `key` names the motion being played (nil at rest) and `t` how far into it
-- it is; a new key, or t not moving on by about dt, is a jump.
function Blend.step(self: Blend, dt: number, pose: CFrame, key: any, t: number): CFrame
	local T = ViewmodelFeel.Tuning
	local continuous = key == self.key and (key == nil or (t >= self.t - 1e-4 and t <= self.t + dt * 1.5 + 0.02))
	local last = self.last
	if not continuous and last then
		-- where the sword was drawn, relative to where it is now
		self.offsetPos = last.Position - pose.Position
		self.offsetRot = last.Rotation * pose.Rotation:Inverse()
		self.age = 0
	end
	self.key, self.t = key, t
	local shown = pose
	if self.age < T.BlendTime then
		self.age += dt
		local u = math.clamp(self.age / T.BlendTime, 0, 1)
		local w = 1 - u * u * (3 - 2 * u)
		shown = CFrame.new(pose.Position + self.offsetPos * w) * CFrame.identity:Lerp(self.offsetRot, w) * pose.Rotation
	end
	self.last = shown
	return shown
end

-- Motion -------------------------------------------------------------------------

export type MotionInput = {
	speed: number, -- horizontal speed of the character, studs/s
	grounded: boolean,
	fall: number, -- downward speed, studs/s (positive when falling)
	swinging: boolean,
	hit: Vector3?, -- eye-space direction the blade was moving when it connected
	velocity: Vector3?, -- the character's velocity in eye space, studs/s (lean); nil: still
	stamina: number?, -- share of stamina left, 0..1 (breathing); nil: full
	weight: number?, -- how heavy the weapon is, 1 = longsword (ViewmodelFeel.weaponWeight); nil: 1
	hidden: boolean?, -- the viewmodel is out of sight (dead, down): drawn up again when it comes back
}

export type Motion = {
	lastEye: CFrame?,
	sway: Vector3, -- pitch, yaw, roll lag (radians)
	swayV: Vector3,
	kick: Vector3, -- eye-space offset (studs) from landing and hits
	kickV: Vector3,
	twist: Vector3, -- pitch, yaw, roll from landing and hits
	twistV: Vector3,
	lean: Vector3, -- smoothed velocity: eye-space side and fore-aft, world vertical while airborne (studs/s)
	leanV: Vector3,
	lift: number, -- how far down a draw is (1: out of view, 0: in place)
	liftV: number,
	dipAge: number, -- seconds into a weapon change's dip
	bobAmp: number,
	bobPhase: number,
	breath: number, -- share of the breathing shown
	breathPhase: number,
	tired: number, -- 0..1, how out of breath
	idle: number, -- share of the idle drift shown
	keep: number, -- share of lean, float, look shift kept (InSwing in a swing)
	lookIn: number, -- eye pitch smoothed once, radians (up positive)
	look: number, -- and twice
	weight: number, -- eased weapon weight
	hidden: boolean,
	airborne: boolean,
	fallSpeed: number,
	clock: number,
	step: (self: Motion, dt: number, eye: CFrame, input: MotionInput) -> CFrame,
	equip: (self: Motion, inView: boolean?) -> (),
}

local Motion = {}
Motion.__index = Motion

-- share of the way an eased value moves toward its target in dt (exact at any frame rate)
local function ease(dt: number, seconds: number): number
	return 1 - math.exp(-dt / seconds)
end

-- one damped spring step for a number
local function spring1(x: number, v: number, target: number, freq: number, damp: number, dt: number): (number, number)
	local w = 2 * math.pi * freq
	v += ((target - x) * (w * w) - v * (2 * damp * w)) * dt
	return x + v * dt, v
end

-- two slow sines at unrelated rates ({ Hz, phase, Hz, phase }), peak 1
local function drift(c: { number }, t: number): number
	return 0.6 * math.sin(2 * math.pi * c[1] * t + c[2]) + 0.4 * math.sin(2 * math.pi * c[3] * t + c[4])
end

function ViewmodelFeel.motion(): Motion
	local self = setmetatable({
		lastEye = nil,
		sway = Vector3.zero,
		swayV = Vector3.zero,
		kick = Vector3.zero,
		kickV = Vector3.zero,
		twist = Vector3.zero,
		twistV = Vector3.zero,
		lean = Vector3.zero,
		leanV = Vector3.zero,
		lift = 0,
		liftV = 0,
		dipAge = math.huge,
		bobAmp = 0,
		bobPhase = 0,
		breath = 1,
		breathPhase = 0,
		tired = 0,
		idle = 1,
		keep = 1,
		lookIn = 0,
		look = 0,
		weight = 1,
		hidden = false,
		airborne = false,
		fallSpeed = 0,
		clock = 0,
	}, Motion)
	return self :: any
end

-- How heavy a weapon feels next to the default one (1): a slower strike and
-- a longer blade weigh more. `P` is the weapon's parameters
-- (Config.forWeapon(name)), `base` the default weapon's (Config).
function ViewmodelFeel.weaponWeight(P: any, base: any): number
	local T = ViewmodelFeel.Tuning
	local function get(t: any, a: string, b: string, c: string?): number?
		local x = type(t) == "table" and t[a]
		x = type(x) == "table" and x[b]
		if c then
			x = type(x) == "table" and x[c]
		end
		return if type(x) == "number" and x > 0 then x else nil
	end
	local w = 1
	local windup, baseWindup = get(P, "Actions", "Right", "windup"), get(base, "Actions", "Right", "windup")
	if windup and baseWindup then
		w *= (windup / baseWindup) ^ T.WeightWindup
	end
	local tip, baseTip = get(P, "Blade", "Tip"), get(base, "Blade", "Tip")
	if tip and baseTip then
		w *= (tip / baseTip) ^ T.WeightReach
	end
	return math.clamp(w, T.WeightMin, T.WeightMax)
end

-- Draws the weapon up into view: from out of sight below (a respawn, a
-- stand-up, a first spawn), or, `inView`, a quick dip and back up from
-- where it is (a weapon change while it is on screen: no jump).
function Motion.equip(self: Motion, inView: boolean?)
	local T = ViewmodelFeel.Tuning
	if inView then
		-- a dip already under way carries on from where it is
		if self.dipAge >= T.EquipDipTime then
			self.dipAge = 0
		elseif self.dipAge > T.EquipDipTime / 2 then
			self.dipAge = T.EquipDipTime - self.dipAge
		end
	elseif self.lift < 0.95 then -- (a draw just begun carries on: no restart a frame in)
		self.lift, self.liftV, self.dipAge = 1, 0, math.huge
	end
end

-- Returns the eye-space transform to draw the viewmodel through this frame.
function Motion.step(self: Motion, dt: number, eye: CFrame, input: MotionInput): CFrame
	local T = ViewmodelFeel.Tuning
	dt = math.clamp(dt, 0, MAX_DT)
	self.clock += dt

	-- back in sight (a respawn, standing up): the weapon is drawn up again
	local hidden = input.hidden == true
	if self.hidden and not hidden then
		self:equip()
	end
	self.hidden = hidden

	-- the weapon's weight, eased in so a change never snaps the feel
	local wantWeight = math.clamp(input.weight or 1, T.WeightMin, T.WeightMax)
	self.weight += (wantWeight - self.weight) * ease(dt, T.WeightEase)
	local slow = self.weight ^ -T.WeightSlow -- spring frequencies
	local trail = self.weight ^ T.WeightLag -- lag and lean amounts

	-- in a swing most of the motion is turned down (eased, never snapped)
	self.keep += ((if input.swinging then T.InSwing else 1) - self.keep) * ease(dt, T.SwingEase)
	local swingShare = if T.InSwing < 1 then (1 - self.keep) / (1 - T.InSwing) else 0

	-- camera turn rate, in the camera's own axes
	local target = Vector3.zero
	local lastEye = self.lastEye
	if lastEye and dt > 0 then
		local axis, angle = (lastEye.Rotation:Inverse() * eye.Rotation):ToAxisAngle()
		if angle < 0.6 then -- ignore cuts and respawns
			local rate = axis * (angle / dt)
			target = -rate * (T.TurnLag * trail * (1 - swingShare * (1 - T.TurnInSwing)))
			if target.Magnitude > T.TurnLagMax then
				target = target.Unit * T.TurnLagMax
			end
		end
	end
	-- how far up or down the eye looks, smoothed (a cut eases over)
	local pitch = math.asin(math.clamp(eye.LookVector.Y, -1, 1))
	if lastEye then
		local k = ease(dt, T.LookEase)
		self.lookIn += (pitch - self.lookIn) * k
		self.look += (self.lookIn - self.look) * k
	else
		self.lookIn, self.look = pitch, pitch
	end
	self.lastEye = eye

	-- landing: the hands drop and the blade nods, then settle
	if not input.grounded then
		self.airborne = true
		self.fallSpeed = input.fall
	elseif self.airborne then
		self.airborne = false
		local impact = math.max(self.fallSpeed - 4, 0)
		self.kickV += Vector3.new(0, -math.min(impact * T.LandDip, T.LandDipMax), 0)
		self.twistV += Vector3.new(-impact * T.LandPitch, 0, 0)
	end

	-- a hit stops the blade dead: the hands bounce back against the cut
	if input.hit then
		local dir = input.hit
		self.kickV += (-dir + Vector3.new(0, 0, 0.5)) * T.HitRecoil
		self.twistV += Vector3.new(-dir.Y, dir.X, 0) * T.HitTwist
	end

	-- what the lean follows: the body's eye-space motion, and while in the
	-- air its vertical speed
	local vel = input.velocity or Vector3.zero
	local leanTarget = Vector3.new(vel.X, if input.grounded then 0 else -input.fall, vel.Z)

	-- springs, in fixed steps
	local swayF, kickF, leanF, liftF = T.SwayFreq * slow, T.KickFreq * slow, T.LeanFreq * slow, T.EquipFreq * slow
	local left = dt
	while left > 1e-6 do
		local h = math.min(STEP, left)
		left -= h
		self.sway, self.swayV = spring(self.sway, self.swayV, target, swayF, T.SwayDamp, h)
		self.kick, self.kickV = spring(self.kick, self.kickV, Vector3.zero, kickF, T.KickDamp, h)
		self.twist, self.twistV = spring(self.twist, self.twistV, Vector3.zero, kickF, T.KickDamp, h)
		self.lean, self.leanV = spring(self.lean, self.leanV, leanTarget, leanF, T.LeanDamp, h)
		self.lift, self.liftV = spring1(self.lift, self.liftV, 0, liftF, T.EquipDamp, h)
	end
	-- a weapon change in view: down and back up, eased at both ends
	self.dipAge += dt
	local dip = math.sin(math.pi * math.min(self.dipAge / T.EquipDipTime, 1)) ^ 2 * T.EquipDip

	-- walk bob, following the distance actually covered
	local want = input.grounded and math.clamp(input.speed / T.BobFull, 0, 1.25) or 0
	if input.swinging then
		want *= T.BobInSwing
	end
	self.bobAmp += (want - self.bobAmp) * ease(dt, T.BobEase)
	self.bobPhase = (self.bobPhase + input.speed * T.BobStride * 2 * math.pi * dt) % (2 * math.pi)
	local s = math.sin(self.bobPhase)
	local low = (1 - math.cos(2 * self.bobPhase)) * 0.5 -- 1 as each foot lands
	local bob = Vector3.new(s * T.Bob.X, -low * T.Bob.Y, math.sin(2 * self.bobPhase) * T.Bob.Z) * self.bobAmp
	local bobRoll = s * T.BobRoll * self.bobAmp
	local bobPitch = -low * T.BobPitch * self.bobAmp

	-- breathing, faded down while moving or swinging; deeper and quicker
	-- when out of stamina
	local busy = input.swinging or input.speed > 1
	self.breath += ((if busy then T.BreathMoving else 1) - self.breath) * ease(dt, T.BreathEase)
	local stamina = math.clamp(input.stamina or 1, 0, 1)
	local wantTired = if T.TiredBelow > 0 then math.clamp((T.TiredBelow - stamina) / T.TiredBelow, 0, 1) else 0
	self.tired += (wantTired - self.tired) * ease(dt, T.TiredEase)
	local rate = T.BreathRate * (1 + self.tired * (T.TiredRate - 1))
	self.breathPhase = (self.breathPhase + rate * 2 * math.pi * dt) % (2 * math.pi)
	local b = math.sin(self.breathPhase) * self.breath * (1 + self.tired * (T.TiredDepth - 1))

	-- idle drift, only when standing still
	local still = not busy and input.grounded
	self.idle += ((if still then 1 else 0) - self.idle) * ease(dt, T.IdleEase)
	local W, t, idle = T.IdleWaves, self.clock, self.idle
	local idlePos = Vector3.new(
		drift(W.x, t) * T.IdleDrift.X,
		drift(W.y, t) * T.IdleDrift.Y,
		drift(W.z, t) * T.IdleDrift.Z
	) * idle
	local idleRot = Vector3.new(drift(W.pitch, t) * T.IdlePitch, 0, drift(W.roll, t) * T.IdleRoll) * idle

	-- lean against the motion, float and sink in the air
	local lean = self.lean
	local lx = math.clamp(lean.X / T.LeanFull, -T.LeanMax, T.LeanMax) * trail
	local lz = math.clamp(lean.Z / T.LeanFull, -T.LeanMax, T.LeanMax) * trail
	local air = math.clamp(lean.Y * T.AirLift, -T.AirMax, T.AirMax)
	local leanPos = Vector3.new(-lx * T.LeanSide, air, -lz * T.LeanFore)
	local leanRot = Vector3.new(-lz * T.LeanPitch - air / T.AirMax * T.AirTilt, 0, lx * T.LeanRoll)

	-- looking far up or down: toward the centre, tilted as if held level
	local u = math.clamp((math.abs(self.look) - T.LookDead) / (T.LookFull - T.LookDead), 0, 1)
	local lookPos = T.LookShift * (u * u * (3 - 2 * u))
	local lookRot = Vector3.new(-self.look * T.LookTilt, 0, 0)

	local keep = self.keep
	local sway = self.sway
	local turn = CFrame.new(T.Pivot)
		* CFrame.Angles(sway.X, sway.Y, sway.Z + sway.Y * T.TurnRoll)
		* CFrame.new(-T.Pivot)
	local shift = Vector3.new(-sway.Y, sway.X, 0) * T.TurnShift
	local tw = self.twist
	local pos = bob
		+ shift
		+ self.kick
		+ Vector3.new(0, b * T.Breath, 0)
		+ (leanPos + lookPos) * keep
		+ idlePos
	local rot = Vector3.new(tw.X + b * T.BreathPitch + bobPitch, tw.Y, tw.Z + bobRoll)
		+ (leanRot + lookRot) * keep
		+ idleRot
	local L = self.lift + dip
	local draw = CFrame.new(T.EquipDrop * L + T.EquipPivot)
		* CFrame.Angles(T.EquipTilt.X * L, T.EquipTilt.Y * L, T.EquipTilt.Z * L)
		* CFrame.new(-T.EquipPivot)
	return draw
		* CFrame.new(pos)
		* turn
		* CFrame.new(T.Pivot)
		* CFrame.Angles(rot.X, rot.Y, rot.Z)
		* CFrame.new(-T.Pivot)
end

return ViewmodelFeel
