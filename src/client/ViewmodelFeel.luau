--!strict
-- Purely visual life for the first-person viewmodel. Nothing here touches
-- the pose the hit sweep uses: BladesClient sweeps with the authored pose and
-- only draws through these.
--
--   * Blend: whenever the authored pose jumps (a new action starts before the
--     last one settled, a feint, a morph, being parried, a combo) the drawn
--     pose keeps an offset to where it was and lets it fade, so the new
--     motion carries on underneath instead of the sword teleporting.
--   * Motion: the viewmodel trails camera turns and settles, bobs with the
--     walk, dips on landing, breathes at rest and recoils on a hit.
--
-- Springs are stepped in small fixed steps and every rate is in seconds, so
-- the feel is the same at any frame rate.

local ViewmodelFeel = {}

ViewmodelFeel.Tuning = {
	BlendTime = 0.16, -- seconds for a pose jump to fade out

	TurnLag = 0.02, -- the viewmodel trails a camera turn by this many seconds...
	TurnLagMax = math.rad(4.5), -- ...up to this angle
	TurnRoll = 0.35, -- it leans into a yaw by this share of the lag
	TurnShift = 0.25, -- and slides this many studs per radian of lag
	Pivot = Vector3.new(0.25, -0.8, -0.9), -- eye-space point the lag turns about
	SwayFreq = 5.5, -- lag spring, Hz
	SwayDamp = 0.75, -- lag spring damping ratio (1 = no overshoot)

	BobStride = 0.105, -- walk bob cycles per stud travelled
	BobFull = 16, -- walk speed that gets the full bob
	Bob = Vector3.new(0.024, 0.032, 0), -- side and up amplitude, studs
	BobRoll = math.rad(0.8),
	BobInSwing = 0.6, -- share of the bob kept while swinging

	BreathRate = 0.26, -- Hz
	Breath = 0.007, -- studs
	BreathPitch = math.rad(0.35),

	KickFreq = 5, -- landing / hit spring, Hz
	KickDamp = 0.5,
	LandDip = 0.05, -- studs/s pushed down per stud/s of landing speed
	LandDipMax = 3,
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
}

export type Motion = {
	lastEye: CFrame?,
	sway: Vector3, -- pitch, yaw, roll lag (radians)
	swayV: Vector3,
	kick: Vector3, -- eye-space offset (studs) from landing and hits
	kickV: Vector3,
	twist: Vector3, -- pitch, yaw, roll from landing and hits
	twistV: Vector3,
	bobAmp: number,
	bobPhase: number,
	breath: number,
	airborne: boolean,
	fallSpeed: number,
	clock: number,
	step: (self: Motion, dt: number, eye: CFrame, input: MotionInput) -> CFrame,
}

local Motion = {}
Motion.__index = Motion

function ViewmodelFeel.motion(): Motion
	local self = setmetatable({
		lastEye = nil,
		sway = Vector3.zero,
		swayV = Vector3.zero,
		kick = Vector3.zero,
		kickV = Vector3.zero,
		twist = Vector3.zero,
		twistV = Vector3.zero,
		bobAmp = 0,
		bobPhase = 0,
		breath = 1,
		airborne = false,
		fallSpeed = 0,
		clock = 0,
	}, Motion)
	return self :: any
end

-- Returns the eye-space transform to draw the viewmodel through this frame.
function Motion.step(self: Motion, dt: number, eye: CFrame, input: MotionInput): CFrame
	local T = ViewmodelFeel.Tuning
	dt = math.clamp(dt, 0, MAX_DT)
	self.clock += dt

	-- camera turn rate, in the camera's own axes
	local target = Vector3.zero
	local lastEye = self.lastEye
	if lastEye and dt > 0 then
		local axis, angle = (lastEye.Rotation:Inverse() * eye.Rotation):ToAxisAngle()
		if angle < 0.6 then -- ignore cuts and respawns
			local rate = axis * (angle / dt)
			target = -rate * T.TurnLag
			if target.Magnitude > T.TurnLagMax then
				target = target.Unit * T.TurnLagMax
			end
		end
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

	-- springs, in fixed steps
	local left = dt
	while left > 1e-6 do
		local h = math.min(STEP, left)
		left -= h
		self.sway, self.swayV = spring(self.sway, self.swayV, target, T.SwayFreq, T.SwayDamp, h)
		self.kick, self.kickV = spring(self.kick, self.kickV, Vector3.zero, T.KickFreq, T.KickDamp, h)
		self.twist, self.twistV = spring(self.twist, self.twistV, Vector3.zero, T.KickFreq, T.KickDamp, h)
	end

	-- walk bob, following the distance actually covered
	local want = input.grounded and math.clamp(input.speed / T.BobFull, 0, 1.25) or 0
	if input.swinging then
		want *= T.BobInSwing
	end
	self.bobAmp += (want - self.bobAmp) * (1 - math.exp(-dt / 0.15))
	self.bobPhase = (self.bobPhase + input.speed * T.BobStride * 2 * math.pi * dt) % (2 * math.pi)
	local s = math.sin(self.bobPhase)
	local bob = Vector3.new(s * T.Bob.X, -(1 - math.cos(2 * self.bobPhase)) * 0.5 * T.Bob.Y, 0) * self.bobAmp
	local bobRoll = s * T.BobRoll * self.bobAmp

	-- breathing, faded out while moving or swinging
	local still = (input.swinging or input.speed > 1) and 0.25 or 1
	self.breath += (still - self.breath) * (1 - math.exp(-dt / 0.4))
	local b = math.sin(self.clock * T.BreathRate * 2 * math.pi) * self.breath

	local sway = self.sway
	local turn = CFrame.new(T.Pivot)
		* CFrame.Angles(sway.X, sway.Y, sway.Z + sway.Y * T.TurnRoll)
		* CFrame.new(-T.Pivot)
	local shift = Vector3.new(-sway.Y, sway.X, 0) * T.TurnShift
	local tw = self.twist
	return CFrame.new(bob + shift + self.kick + Vector3.new(0, b * T.Breath, 0))
		* turn
		* CFrame.new(T.Pivot)
		* CFrame.Angles(tw.X + b * T.BreathPitch, tw.Y, tw.Z + bobRoll)
		* CFrame.new(-T.Pivot)
end

return ViewmodelFeel
