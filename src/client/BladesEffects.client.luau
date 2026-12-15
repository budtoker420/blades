--!strict
-- Sound and impact effects for the combat prototype.
-- Hooks only shared signals, never the other scripts:
--   * each combatant's BladeAction / BladeStart attributes: a swing whoosh is
--     scheduled for the start of release (BladeStart + windup, server time);
--   * the Feedback remote: Hit / Kill / Parried play an impact sound and a
--     particle burst at the contact point.
-- Audio uses the Audio API: per voice an AudioPlayer wired to an AudioEmitter.
-- The engine's camera AudioListener (SoundService.DefaultListenerLocation =
-- Camera) hears them; one is only created here if the engine will not.
-- Idle cost is zero: no per-frame work, everything is pooled and reused.
-- Gore (see the Gore section) dresses the server's dismemberment: stump
-- spurts, severed-limb trails, thuds and pools, ground splats, sever sound.

-- false turns every gore effect off (no instances, connections or sounds)
local GORE = true

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")

local player = Players.LocalPlayer

local Blades = ReplicatedStorage:WaitForChild("Blades")
local Config = require(Blades:WaitForChild("Config"))
local FeedbackRemote = Blades:WaitForChild("Remotes"):WaitForChild("Feedback") :: RemoteEvent
local Actions: { [string]: any } = Config.Actions :: any

-- Sounds ----------------------------------------------------------------------
-- Every id below is a Pro Sound Effects library sound, published free on the
-- Creator Store by the ProSoundEffects account. Leave a cue's ids empty to
-- keep that cue silent. pitch = random PlaybackSpeed range per play, range =
-- distance in studs from full volume to silence (InverseTapered roll-off).
-- gore = true: the cue is only built when GORE is on.
type Cue = { ids: { number }, volume: number, pitch: NumberRange, range: NumberRange, voices: number, gore: boolean? }

-- Dedicated sever sound: put its asset id(s) here once one is picked and
-- confirmed to load. While empty, the Sever cue reuses the meat chop.
local SEVER_SOUND_IDS: { number } = {}

local SOUNDS: { [string]: Cue } = {
	-- "Swish Med High End Sharp Swords Fast Punches"
	WhooshStrike = {
		ids = { 9126013811, 9126014008, 9126013382 },
		volume = 0.75,
		pitch = NumberRange.new(0.93, 1.05),
		range = NumberRange.new(6, 80),
		voices = 3,
	},
	-- "Swish Big Fat Short", pitched down: the overhead is the heavy one
	WhooshHeavy = {
		ids = { 9119691136, 9119691083 },
		volume = 0.85,
		pitch = NumberRange.new(0.8, 0.9),
		range = NumberRange.new(6, 90),
		voices = 2,
	},
	-- "Swish High End Thin Sharp Thick", pitched up: short and sharp
	WhooshStab = {
		ids = { 9119699897, 9119700022 },
		volume = 0.7,
		pitch = NumberRange.new(1.05, 1.18),
		range = NumberRange.new(6, 70),
		voices = 2,
	},
	-- "Meat Chop Big Meaty Impacts"
	Hit = {
		ids = { 9116483131, 9116481644 },
		volume = 1.1,
		pitch = NumberRange.new(0.92, 1.08),
		range = NumberRange.new(8, 140),
		voices = 3,
	},
	-- same chop, lower and louder, layered with KillSpurt
	Kill = {
		ids = { 9116483131, 9116481644 },
		volume = 1.4,
		pitch = NumberRange.new(0.78, 0.86),
		range = NumberRange.new(10, 160),
		voices = 1,
	},
	-- "Blood Spurt 1"
	KillSpurt = {
		ids = { 9113464462 },
		volume = 0.9,
		pitch = NumberRange.new(0.92, 1.05),
		range = NumberRange.new(8, 120),
		voices = 2,
	},
	-- "Sword Impact 102" / "Sword Impact 202" (Weapons - Knives & Swords)
	Parry = {
		ids = { 9119747120, 9119747138 },
		volume = 1.1,
		pitch = NumberRange.new(0.94, 1.08),
		range = NumberRange.new(10, 180),
		voices = 3,
	},
	-- Gore cues ----------------------------------------------------------
	-- a limb coming off, layered on Kill + KillSpurt: the dedicated sound if
	-- SEVER_SOUND_IDS has one, else the meat chop pitched up into a sharp crack
	Sever = {
		ids = if #SEVER_SOUND_IDS > 0 then SEVER_SOUND_IDS else { 9116483131, 9116481644 },
		volume = if #SEVER_SOUND_IDS > 0 then 1.1 else 0.95,
		pitch = if #SEVER_SOUND_IDS > 0 then NumberRange.new(0.94, 1.06) else NumberRange.new(1.22, 1.36),
		range = NumberRange.new(8, 140),
		voices = 2,
		gore = true,
	},
	-- a severed limb hitting the ground: the meat chop pitched far down, soft
	LimbThud = {
		ids = { 9116483131, 9116481644 },
		volume = 0.8,
		pitch = NumberRange.new(0.52, 0.62),
		range = NumberRange.new(6, 90),
		voices = 2,
		gore = true,
	},
}

local WHOOSH_FOR_ACTION: { [string]: string } = {
	Right = "WhooshStrike",
	Left = "WhooshStrike",
	Under = "WhooshStrike",
	Overhead = "WhooshHeavy",
	Stab = "WhooshStab",
	-- Parry has no whoosh
}

-- A release that should have started longer ago than this is skipped
-- (attribute arrived very late, or the swing was already under way).
local WHOOSH_LATE_LIMIT = 0.12

-- Voices ----------------------------------------------------------------------
-- Attachments under Terrain sit at plain world positions without a part.
local fxHost = workspace.Terrain

type Voice = {
	anchor: Attachment,
	audio: AudioPlayer,
	emitter: AudioEmitter,
	startedAt: number,
	follow: Model?,
}

local banks: { [string]: { { Voice } } } = {}
local allVoices: { Voice } = {}

local function newVoice(id: number, cue: Cue): Voice
	local anchor = Instance.new("Attachment")
	anchor.Name = "BladesFX_Voice"
	local audio = Instance.new("AudioPlayer")
	audio.Asset = "rbxassetid://" .. id
	audio.Volume = cue.volume
	audio.Parent = anchor
	local emitter = Instance.new("AudioEmitter")
	emitter.DistanceAttenuationMode = Enum.DistanceAttenuationMode.InverseTapered
	emitter.DistanceAttenuationBounds = cue.range
	emitter.Parent = anchor
	local wire = Instance.new("Wire")
	wire.SourceInstance = audio
	wire.TargetInstance = emitter
	wire.Parent = anchor
	anchor.Parent = fxHost
	local voice: Voice = { anchor = anchor, audio = audio, emitter = emitter, startedAt = 0, follow = nil }
	table.insert(allVoices, voice)
	return voice
end

for name, cue in SOUNDS do
	if cue.gore and not GORE then
		continue
	end
	local bank = {}
	for _, id in cue.ids do
		local list = {}
		for _ = 1, cue.voices do
			table.insert(list, newVoice(id, cue))
		end
		table.insert(bank, list)
	end
	banks[name] = bank
end

local function randomIn(r: NumberRange): number
	return r.Min + (r.Max - r.Min) * math.random()
end

-- Plays a cue at a fixed point, or riding on a model's root part if follow is
-- given. Takes an idle voice of a random variant, else steals the oldest.
local function play(name: string, at: Vector3, follow: Model?)
	local bank = banks[name]
	if not bank or #bank == 0 then
		return
	end
	local list = bank[math.random(#bank)]
	local voice: Voice? = nil
	for _, v in list do
		if not v.audio.IsPlaying then
			voice = v
			break
		end
		if not voice or v.startedAt < voice.startedAt then
			voice = v
		end
	end
	if not voice then
		return
	end
	local cue = SOUNDS[name]
	local audio = voice.audio
	audio:Stop()
	audio.TimePosition = 0
	audio.PlaybackSpeed = randomIn(cue.pitch)
	local root = follow and follow:FindFirstChild("HumanoidRootPart")
	-- AudioEmitter.PositionType is not enabled in the engine yet, so the voice
	-- is placed once at the source; the cues are too short to need following.
	if root and root:IsA("BasePart") then
		voice.follow = follow
		voice.anchor.WorldPosition = root.Position
	else
		voice.follow = nil
		voice.anchor.WorldPosition = at
	end
	voice.startedAt = os.clock()
	audio:Play()
end

local function releaseFollowers(model: Model)
	for _, voice in allVoices do
		if voice.follow == model then
			voice.audio:Stop()
			voice.follow = nil
		end
	end
end

-- Listener: rely on the engine's when it makes one, never add a second.
task.spawn(function()
	-- scripts may not be allowed to read this; the engine default is Camera
	local ok, location = pcall(function()
		return SoundService.DefaultListenerLocation
	end)
	if not ok then
		return
	end
	if location == Enum.ListenerLocation.Camera or location == Enum.ListenerLocation.Character then
		return
	end
	task.wait(2) -- Default makes one only when voice chat is on; give it time
	local camera = workspace.CurrentCamera
	if not camera or camera:FindFirstChildWhichIsA("AudioListener", true) then
		return
	end
	local character = player.Character
	if character and character:FindFirstChildWhichIsA("AudioListener", true) then
		return
	end
	local listener = Instance.new("AudioListener")
	listener.Name = "BladesFX_Listener"
	listener.Parent = camera
	local output = Instance.new("AudioDeviceOutput")
	output.Name = "BladesFX_Output"
	output.Parent = SoundService
	local wire = Instance.new("Wire")
	wire.SourceInstance = listener
	wire.TargetInstance = output
	wire.Parent = listener
end)

-- Particles -------------------------------------------------------------------
-- One attachment holds every burst emitter. Particles live in world space, so
-- moving it between bursts does not drag earlier particles along.
local SPARK_TEXTURE = "rbxasset://textures/particles/sparkles_main.dds"
local PUFF_TEXTURE = "rbxasset://textures/particles/smoke_main.dds"

local fxAnchor = Instance.new("Attachment")
fxAnchor.Name = "BladesFX_Burst"
fxAnchor.Parent = fxHost

local function emitter(name: string, props: { [string]: any }, parent: Instance?): ParticleEmitter
	local e = Instance.new("ParticleEmitter")
	e.Name = name
	e.Enabled = false
	for key, value in props do
		(e :: any)[key] = value
	end
	e.Parent = parent or fxAnchor
	return e
end

local sparks = emitter("Sparks", {
	Texture = SPARK_TEXTURE,
	Color = ColorSequence.new(Color3.fromRGB(255, 244, 200), Color3.fromRGB(255, 140, 40)),
	LightEmission = 1,
	LightInfluence = 0,
	Brightness = 6,
	Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.22),
		NumberSequenceKeypoint.new(1, 0),
	}),
	Squash = NumberSequence.new(2.2), -- long along the velocity: streaks
	Orientation = Enum.ParticleOrientation.VelocityParallel,
	Lifetime = NumberRange.new(0.12, 0.32),
	Speed = NumberRange.new(16, 34),
	SpreadAngle = Vector2.new(180, 180),
	Acceleration = Vector3.new(0, -45, 0),
	Drag = 3,
	ZOffset = 0.5,
})

local flash = emitter("Flash", {
	Texture = SPARK_TEXTURE,
	Color = ColorSequence.new(Color3.fromRGB(255, 250, 225)),
	LightEmission = 1,
	LightInfluence = 0,
	Brightness = 3,
	Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1.6),
		NumberSequenceKeypoint.new(1, 0.2),
	}),
	Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 1),
	}),
	Lifetime = NumberRange.new(0.08, 0.1),
	Speed = NumberRange.new(0, 0),
	Rotation = NumberRange.new(0, 360),
	ZOffset = 1,
})

local bloodPuff = emitter("BloodPuff", {
	Texture = PUFF_TEXTURE,
	Color = ColorSequence.new(Color3.fromRGB(95, 4, 6), Color3.fromRGB(45, 2, 3)),
	LightEmission = 0,
	LightInfluence = 0.35,
	Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.35),
		NumberSequenceKeypoint.new(1, 1.1),
	}),
	Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.15),
		NumberSequenceKeypoint.new(0.6, 0.55),
		NumberSequenceKeypoint.new(1, 1),
	}),
	Lifetime = NumberRange.new(0.25, 0.5),
	Speed = NumberRange.new(4, 10),
	SpreadAngle = Vector2.new(40, 40),
	EmissionDirection = Enum.NormalId.Front,
	Acceleration = Vector3.new(0, -8, 0),
	Drag = 5,
	Rotation = NumberRange.new(0, 360),
	RotSpeed = NumberRange.new(-90, 90),
})

local bloodDrops = emitter("BloodDrops", {
	Texture = PUFF_TEXTURE,
	Color = ColorSequence.new(Color3.fromRGB(110, 6, 8)),
	LightEmission = 0,
	LightInfluence = 0.35,
	Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.16),
		NumberSequenceKeypoint.new(1, 0.08),
	}),
	Squash = NumberSequence.new(0.8),
	Orientation = Enum.ParticleOrientation.VelocityParallel,
	Lifetime = NumberRange.new(0.35, 0.65),
	Speed = NumberRange.new(9, 18),
	SpreadAngle = Vector2.new(30, 30),
	EmissionDirection = Enum.NormalId.Front,
	Acceleration = Vector3.new(0, -60, 0),
	Drag = 1,
})

local sparkLight = Instance.new("PointLight")
sparkLight.Color = Color3.fromRGB(255, 200, 120)
sparkLight.Range = 10
sparkLight.Brightness = 4
sparkLight.Shadows = false
sparkLight.Enabled = false
sparkLight.Parent = fxAnchor

local lightToken = 0
local function aim(at: Vector3, dir: Vector3)
	if dir.Magnitude < 1e-3 then
		dir = Vector3.yAxis
	end
	fxAnchor.WorldCFrame = CFrame.lookAt(at, at + dir.Unit)
end

local function sparkBurst(at: Vector3, dir: Vector3)
	aim(at, dir)
	sparks:Emit(math.random(18, 26))
	flash:Emit(1)
	lightToken += 1
	local token = lightToken
	sparkLight.Enabled = true
	task.delay(0.08, function()
		if lightToken == token then
			sparkLight.Enabled = false
		end
	end)
end

local function bloodBurst(at: Vector3, dir: Vector3, strong: boolean)
	aim(at, dir)
	bloodPuff:Emit(strong and 7 or 4)
	bloodDrops:Emit(strong and math.random(14, 18) or math.random(6, 9))
end

-- Gore ------------------------------------------------------------------------
-- Dresses the server's dismemberment (BladesDismember), found by tag:
--   "BloodStump"  Attachment on the torso, Axis out of the wound: a spurt,
--                 strong for the first second, then weakening pulses, with
--                 drips and a few splats, until the attachment goes;
--   "SeveredLimb" the loose limb: a blood trail while it flies, a thud and a
--                 spreading pool when it first lands, a covered cut face.
-- Kills also throw a few drops that land as splats. A splat is a flat part
-- placed with one downward raycast and faded out. Everything is pooled and
-- capped (GORE_LIMITS). One Heartbeat connection runs only while a stump
-- bleeds or a limb is airborne. Gore parts never collide and take no
-- queries or touches, so blade sweeps and raycasts pass through them.
local DismemberCfg: { [string]: any } = (Config :: any).Dismember or {}
local LIMB_LIFETIME: number = DismemberCfg.Lifetime or 12
local BLEED_TIME: number = DismemberCfg.BleedTime or 6

local GORE_LIMITS = {
	Stumps = 6, -- stumps spurting at once (more are left dry)
	Limbs = 8, -- severed limbs dressed at once (the oldest is let go)
	Splats = 40, -- ground splats alive at once (the oldest is reused)
}
local SPURT_STRONG = 1.0 -- seconds of full, continuous spurt
local SPURT_RATE = 70 -- drops per second while strong
local STUMP_SPLATS = 8 -- splats one stump may leave
local SPLAT_LIFE = 10 -- seconds a splat stays, fade included
local SPLAT_FADE = 2 -- so it starts fading at 8 s
local POOL_FADE = 2.5 -- a limb's pool fades over the end of the limb's life
local FLIGHT_MAX = 4 -- an airborne limb is watched at most this long
local SPLAT_THICK = 0.04
-- Image for splats and pools ("rbxassetid://..."); "" draws plain discs.
local SPLAT_TEXTURE = ""

local BLOOD = Color3.fromRGB(110, 6, 8)
local BLOOD_DARK = Color3.fromRGB(62, 2, 4)
local BONE = Color3.fromRGB(226, 214, 190)

local goreFolder: Folder? = nil
local function goreHost(): Folder
	local f = goreFolder
	if not f then
		f = Instance.new("Folder")
		f.Name = "BladesFX_Gore"
		f.Parent = workspace
		goreFolder = f
	end
	return f :: Folder
end

-- Ground under a point: collidable world only; characters, the server's loose
-- limbs (they collide, so RespectCanCollide alone would not skip them) and
-- water excluded. Gore parts here never collide, so the ray ignores them.
local groundParams = RaycastParams.new()
groundParams.FilterType = Enum.RaycastFilterType.Exclude
groundParams.RespectCanCollide = true

local function groundBelow(from: Vector3, depth: number): RaycastResult?
	local skip: { Instance } = CollectionService:GetTagged("Combatant")
	local loose = workspace:FindFirstChild("BladesGore")
	if loose then
		table.insert(skip, loose)
	end
	groundParams.FilterDescendantsInstances = skip
	local hit = workspace:Raycast(from, Vector3.new(0, -depth, 0), groundParams)
	if hit and hit.Material == Enum.Material.Water then
		return nil
	end
	return hit
end

-- Splats ----------------------------------------------------------------------
type Splat = { part: Part, decal: Decal?, token: number, freeAt: number, fade: Tween?, grow: Tween? }
type SplatPool = { list: { Splat }, cap: number }

local splatPool: SplatPool = { list = {}, cap = GORE_LIMITS.Splats }
local poolPool: SplatPool = { list = {}, cap = GORE_LIMITS.Limbs } -- limb pools

local function newSplat(): Splat
	local part = Instance.new("Part")
	part.Name = "BloodSplat"
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Massless = true
	part.Material = Enum.Material.SmoothPlastic
	part.Reflectance = 0.1
	part.Color = BLOOD_DARK
	part.Transparency = 1
	local decal: Decal? = nil
	if SPLAT_TEXTURE ~= "" then
		part.Shape = Enum.PartType.Block
		local d = Instance.new("Decal")
		d.Texture = SPLAT_TEXTURE
		d.Face = Enum.NormalId.Top
		d.Color3 = BLOOD
		d.Transparency = 1
		d.Parent = part
		decal = d
	else
		part.Shape = Enum.PartType.Cylinder
	end
	part.Parent = goreHost()
	return { part = part, decal = decal, token = 0, freeAt = 0, fade = nil, grow = nil }
end

-- An idle splat, a new one below the cap, else the one closest to its end.
local function acquireSplat(pool: SplatPool): Splat
	local now = os.clock()
	local oldest: Splat? = nil
	for _, s in pool.list do
		if now >= s.freeAt then
			return s
		end
		if not oldest or s.freeAt < oldest.freeAt then
			oldest = s
		end
	end
	if oldest and #pool.list >= pool.cap then
		return oldest
	end
	local s = newSplat()
	table.insert(pool.list, s)
	return s
end

-- Fades a splat out over `time`, unless it has been reused since (token).
local function fadeSplat(s: Splat, token: number, time: number)
	if s.token ~= token then
		return
	end
	if s.fade then
		s.fade:Cancel()
	end
	local target: Instance = s.decal or s.part
	local tween = TweenService:Create(
		target,
		TweenInfo.new(time, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
		{ Transparency = 1 }
	)
	s.fade = tween
	s.freeAt = os.clock() + time
	tween:Play()
end

-- Lays a splat flat on a surface: it spreads over `grow` seconds and is gone
-- `life` seconds later, the last `fade` of them fading. Returns its token.
local function placeSplat(
	pool: SplatPool,
	at: Vector3,
	normal: Vector3,
	diameter: number,
	grow: number,
	life: number,
	fade: number
): (Splat, number)
	local s = acquireSplat(pool)
	s.token += 1
	local token = s.token
	if s.fade then
		s.fade:Cancel()
		s.fade = nil
	end
	if s.grow then
		s.grow:Cancel()
		s.grow = nil
	end
	local up = if normal.Magnitude > 1e-3 then normal.Unit else Vector3.yAxis
	local ref = if math.abs(up.Y) < 0.99 then Vector3.yAxis else Vector3.xAxis
	-- a random hair of lift so overlapping splats do not z-fight
	local lift = SPLAT_THICK * 0.5 + 0.01 + math.random() * 0.012
	local cf = CFrame.fromMatrix(at + up * lift, ref:Cross(up).Unit, up)
		* CFrame.Angles(0, math.random() * 2 * math.pi, 0)
	local size: Vector3, small: Vector3
	if s.decal then
		size = Vector3.new(diameter, SPLAT_THICK, diameter)
		small = Vector3.new(diameter * 0.25, SPLAT_THICK, diameter * 0.25)
	else
		cf *= CFrame.Angles(0, 0, math.pi * 0.5) -- the cylinder's axis is X
		size = Vector3.new(SPLAT_THICK, diameter, diameter)
		small = Vector3.new(SPLAT_THICK, diameter * 0.25, diameter * 0.25)
	end
	local part = s.part
	part.CFrame = cf
	local decal = s.decal
	if decal then
		decal.Transparency = 0.05
	else
		part.Transparency = 0.06
	end
	if grow > 0 then
		part.Size = small
		local g = TweenService:Create(
			part,
			TweenInfo.new(grow, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ Size = size }
		)
		s.grow = g
		g:Play()
	else
		part.Size = size
	end
	fade = math.min(fade, life)
	s.freeAt = os.clock() + life
	task.delay(life - fade, fadeSplat, s, token, fade)
	return s, token
end

-- A drop thrown from `from` that lands `dist` studs along `dir` (flattened,
-- with some scatter) after `delay` seconds and becomes a splat.
local function dropSplat(from: Vector3, dir: Vector3, dist: number, delay: number, diameter: number)
	local flat = dir * Vector3.new(1, 0, 1)
	flat = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.zero
	local scatter = Vector3.new(math.random() - 0.5, 0, math.random() - 0.5) * 1.2
	local spot = from + flat * dist + scatter
	task.delay(delay, function()
		local hit = groundBelow(spot + Vector3.new(0, 1, 0), 16)
		if hit then
			placeSplat(splatPool, hit.Position, hit.Normal, diameter, 0.15, SPLAT_LIFE, SPLAT_FADE)
		end
	end)
end

-- A killing blow: a few drops land around the victim.
local function splashGround(at: Vector3, dir: Vector3)
	for _ = 1, math.random(4, 6) do
		dropSplat(at, dir, 0.5 + math.random() * 3, 0.25 + math.random() * 0.3, 0.35 + math.random() * 0.55)
	end
end

-- Stumps -----------------------------------------------------------------------
type StumpRig = { anchor: Attachment, spurt: ParticleEmitter, drip: ParticleEmitter, busy: boolean }
type Bleeder = {
	stump: Attachment,
	rig: StumpRig,
	born: number, -- os.clock() of the cut
	acc: number,
	dripAcc: number,
	nextPulse: number,
	nextSplat: number,
	splatsLeft: number,
}

local stumpRigs: { StumpRig } = {}
local bleeders: { [Attachment]: Bleeder } = {}

local function newStumpRig(): StumpRig
	local anchor = Instance.new("Attachment")
	anchor.Name = "BladesFX_Stump"
	anchor.Parent = fxHost
	-- the jet: streaks out along the anchor's X axis (the stump's Axis)
	local spurt = emitter("Spurt", {
		Texture = PUFF_TEXTURE,
		Color = ColorSequence.new(BLOOD, BLOOD_DARK),
		LightEmission = 0,
		LightInfluence = 0.35,
		Size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.13),
			NumberSequenceKeypoint.new(0.4, 0.19),
			NumberSequenceKeypoint.new(1, 0.08),
		}),
		Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.05),
			NumberSequenceKeypoint.new(0.8, 0.15),
			NumberSequenceKeypoint.new(1, 1),
		}),
		Squash = NumberSequence.new(1.4),
		Orientation = Enum.ParticleOrientation.VelocityParallel,
		Lifetime = NumberRange.new(0.45, 0.8),
		Speed = NumberRange.new(10, 14),
		SpreadAngle = Vector2.new(9, 9),
		EmissionDirection = Enum.NormalId.Right,
		Acceleration = Vector3.new(0, -55, 0),
		Drag = 0.6,
	}, anchor)
	-- drips running off the wound
	local drip = emitter("Drip", {
		Texture = PUFF_TEXTURE,
		Color = ColorSequence.new(BLOOD_DARK),
		LightEmission = 0,
		LightInfluence = 0.35,
		Size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.09),
			NumberSequenceKeypoint.new(1, 0.06),
		}),
		Squash = NumberSequence.new(0.7),
		Orientation = Enum.ParticleOrientation.VelocityParallel,
		Lifetime = NumberRange.new(0.5, 0.9),
		Speed = NumberRange.new(0.4, 2),
		SpreadAngle = Vector2.new(60, 60),
		EmissionDirection = Enum.NormalId.Right,
		Acceleration = Vector3.new(0, -50, 0),
		Drag = 0.3,
	}, anchor)
	return { anchor = anchor, spurt = spurt, drip = drip, busy = false }
end

local function acquireStumpRig(): StumpRig?
	for _, rig in stumpRigs do
		if not rig.busy then
			return rig
		end
	end
	if #stumpRigs >= GORE_LIMITS.Stumps then
		return nil
	end
	local rig = newStumpRig()
	table.insert(stumpRigs, rig)
	return rig
end

-- Stops a stump's spurt; drops already in the air finish their fall.
local function releaseBleeder(stump: Attachment)
	local b = bleeders[stump]
	if b then
		bleeders[stump] = nil
		b.rig.busy = false
	end
end

-- One frame of a bleeding stump; false once it is gone.
local function stepBleeder(b: Bleeder, now: number, dt: number): boolean
	local stump = b.stump
	local age = now - b.born
	if age > BLEED_TIME + 1 or not stump:IsDescendantOf(workspace) then
		return false
	end
	local rig = b.rig
	local cf = stump.WorldCFrame
	rig.anchor.WorldCFrame = cf
	local strength = 1
	if age < SPURT_STRONG then
		b.acc += SPURT_RATE * dt
		local n = math.floor(b.acc)
		if n > 0 then
			b.acc -= n
			local speed = 14 + 4 * math.sin(age * 20) -- a throbbing jet
			rig.spurt.Speed = NumberRange.new(speed * 0.75, speed)
			rig.spurt:Emit(n)
		end
		if now >= b.nextSplat and b.splatsLeft > 0 then
			b.nextSplat = now + 0.22
			b.splatsLeft -= 1
			dropSplat(cf.Position, cf.RightVector, 1.5 + math.random() * 2.5, 0.35, 0.4 + math.random() * 0.5)
		end
	else
		strength = math.clamp(1 - (age - SPURT_STRONG) / math.max(BLEED_TIME - SPURT_STRONG, 0.1), 0, 1)
		if now >= b.nextPulse then
			b.nextPulse = now + 0.42 + 0.4 * (1 - strength) -- the heart slows
			local speed = 3 + 10 * strength
			rig.spurt.Speed = NumberRange.new(speed * 0.45, speed)
			rig.spurt:Emit(2 + math.floor(16 * strength))
			if strength > 0.3 and b.splatsLeft > 0 then
				b.splatsLeft -= 1
				dropSplat(cf.Position, cf.RightVector, speed * 0.25, 0.35, 0.3 + 0.4 * strength)
			end
		end
	end
	b.dripAcc += (3 + 12 * strength) * dt
	local d = math.floor(b.dripAcc)
	if d > 0 then
		b.dripAcc -= d
		rig.drip:Emit(d)
	end
	return true
end

-- Severed limbs -----------------------------------------------------------------
type LimbRig = {
	anchor: Attachment,
	t0: Attachment,
	t1: Attachment,
	trail: Trail,
	drops: ParticleEmitter,
	busy: boolean,
}
type Limb = {
	part: BasePart,
	born: number, -- os.clock() of the cut
	severedAt: number, -- server time of the cut
	cutSign: number, -- +1: the cut is the part's top face, -1: its bottom (head)
	rig: LimbRig?,
	face: SurfaceGui?,
	pool: Splat?,
	poolToken: number,
	flying: boolean,
	flightStart: number,
	prevVy: number,
	restSince: number?,
}

local limbRigs: { LimbRig } = {}
local limbs: { [BasePart]: Limb } = {}
local freeFaces: { SurfaceGui } = {}
local faceCount = 0

local function newLimbRig(): LimbRig
	local anchor = Instance.new("Attachment")
	anchor.Name = "BladesFX_Limb"
	anchor.Parent = fxHost
	local t0 = Instance.new("Attachment")
	t0.Name = "BladesFX_Trail0"
	t0.Parent = fxHost
	local t1 = Instance.new("Attachment")
	t1.Name = "BladesFX_Trail1"
	t1.Parent = fxHost
	local trail = Instance.new("Trail")
	trail.Enabled = false
	trail.Attachment0 = t0
	trail.Attachment1 = t1
	trail.FaceCamera = true
	trail.Lifetime = 0.35
	trail.MinLength = 0.05
	trail.Color = ColorSequence.new(BLOOD, BLOOD_DARK)
	trail.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.15),
		NumberSequenceKeypoint.new(1, 1),
	})
	trail.WidthScale = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(1, 0.3),
	})
	trail.LightEmission = 0
	trail.LightInfluence = 0.5
	trail.Parent = anchor
	-- drops flung off the cut face while it tumbles
	local drops = emitter("LimbDrops", {
		Texture = PUFF_TEXTURE,
		Color = ColorSequence.new(BLOOD),
		LightEmission = 0,
		LightInfluence = 0.35,
		Size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.12),
			NumberSequenceKeypoint.new(1, 0.07),
		}),
		Squash = NumberSequence.new(1),
		Orientation = Enum.ParticleOrientation.VelocityParallel,
		Lifetime = NumberRange.new(0.4, 0.7),
		Rate = 45,
		Speed = NumberRange.new(1, 5),
		SpreadAngle = Vector2.new(35, 35),
		EmissionDirection = Enum.NormalId.Right,
		Acceleration = Vector3.new(0, -50, 0),
		Drag = 0.5,
	}, anchor)
	return { anchor = anchor, t0 = t0, t1 = t1, trail = trail, drops = drops, busy = false }
end

local function acquireLimbRig(): LimbRig?
	for _, rig in limbRigs do
		if not rig.busy then
			return rig
		end
	end
	if #limbRigs >= GORE_LIMITS.Limbs then
		return nil
	end
	local rig = newLimbRig()
	table.insert(limbRigs, rig)
	return rig
end

-- Raw flesh with a bone over the cut face (a SurfaceGui adorning the limb).
local function newFace(): SurfaceGui
	local gui = Instance.new("SurfaceGui")
	gui.Name = "BladesFX_CutFace"
	gui.Enabled = false
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 32
	gui.LightInfluence = 1
	local flesh = Instance.new("Frame")
	flesh.Size = UDim2.fromScale(1, 1)
	flesh.BackgroundColor3 = BLOOD
	flesh.BorderSizePixel = 0
	flesh.Parent = gui
	local function disc(scale: number, color: Color3)
		local f = Instance.new("Frame")
		f.AnchorPoint = Vector2.new(0.5, 0.5)
		f.Position = UDim2.fromScale(0.5, 0.5)
		f.Size = UDim2.fromScale(scale, scale)
		f.BackgroundColor3 = color
		f.BorderSizePixel = 0
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0.5, 0)
		corner.Parent = f
		f.Parent = flesh
	end
	disc(0.66, BLOOD_DARK)
	disc(0.3, BONE)
	gui.Parent = goreHost()
	return gui
end

local function acquireFace(): SurfaceGui?
	local n = #freeFaces
	if n > 0 then
		local gui = freeFaces[n]
		freeFaces[n] = nil
		return gui
	end
	if faceCount >= GORE_LIMITS.Limbs then
		return nil
	end
	faceCount += 1
	return newFace()
end

-- Puts the trail and drops on the limb's cut end, X axis out of the cut.
local function placeLimbRig(l: Limb, rig: LimbRig)
	local cf = l.part.CFrame
	local half = l.part.Size.Y * 0.5 * l.cutSign
	rig.anchor.WorldCFrame = cf * CFrame.new(0, half, 0) * CFrame.Angles(0, 0, l.cutSign * math.pi * 0.5)
	rig.t0.WorldPosition = cf * Vector3.new(-0.3, half, 0)
	rig.t1.WorldPosition = cf * Vector3.new(0.3, half, 0)
end

local function releaseLimbRig(l: Limb)
	local rig = l.rig
	if rig then
		rig.trail.Enabled = false
		rig.drops.Enabled = false
		rig.busy = false
		l.rig = nil
	end
end

-- First touchdown (loud) or found already lying (quiet): thud, then a pool
-- that spreads under it and fades with the limb.
local function landLimb(l: Limb, loud: boolean)
	l.flying = false
	local pos = l.part.Position
	if loud then
		local rig = l.rig
		if rig then
			rig.drops:Emit(8)
		end
		play("LimbThud", pos)
		for _ = 1, 2 do
			dropSplat(pos, Vector3.zero, 0, 0.1 + math.random() * 0.15, 0.3 + math.random() * 0.3)
		end
	end
	releaseLimbRig(l)
	local hit = groundBelow(pos + Vector3.new(0, 1, 0), 8)
	if hit then
		local life = math.max(l.severedAt + LIMB_LIFETIME - workspace:GetServerTimeNow(), 1)
		local diameter = 1.7 + math.random() * 0.7
		local s, token = placeSplat(poolPool, hit.Position, hit.Normal, diameter, if loud then 1.8 else 0, life, POOL_FADE)
		l.pool = s
		l.poolToken = token
	end
end

-- Stops dressing a limb. gone = the limb left the world: its pool fades out
-- now; otherwise (let go at the cap) the pool keeps its own schedule.
local function untrackLimb(part: BasePart, gone: boolean)
	local l = limbs[part]
	if not l then
		return
	end
	limbs[part] = nil
	l.flying = false
	releaseLimbRig(l)
	local face = l.face
	if face then
		face.Enabled = false
		face.Adornee = nil
		table.insert(freeFaces, face)
		l.face = nil
	end
	local pool = l.pool
	if pool and gone then
		fadeSplat(pool, l.poolToken, 0.6)
	end
	l.pool = nil
end

-- One frame of an airborne limb; false once it has landed.
local function stepLimb(l: Limb, now: number): boolean
	local part = l.part
	if not part:IsDescendantOf(workspace) then
		untrackLimb(part, true)
		return false
	end
	local rig = l.rig
	if rig then
		placeLimbRig(l, rig)
	end
	local v = part.AssemblyLinearVelocity
	local age = now - l.flightStart
	-- touchdown: a falling limb's vertical speed jumps up at once...
	local impact = age > 0.1 and l.prevVy < -6 and v.Y - l.prevVy > 6
	l.prevVy = v.Y
	-- ...or it has (nearly) stopped for a moment
	if age > 0.3 and v.Magnitude < 1.5 then
		l.restSince = l.restSince or now
	else
		l.restSince = nil
	end
	local rested = l.restSince ~= nil and now - (l.restSince :: number) > 0.12
	if impact or rested or age > FLIGHT_MAX then
		landLimb(l, true)
		return false
	end
	return true
end

-- Frame loop: connected only while something bleeds or flies.
local stepConn: RBXScriptConnection? = nil

local function stepGore(dt: number)
	local now = os.clock()
	local active = false
	for stump, b in bleeders do
		if stepBleeder(b, now, dt) then
			active = true
		else
			releaseBleeder(stump)
		end
	end
	for _, l in limbs do
		if l.flying and stepLimb(l, now) then
			active = true
		end
	end
	if not active and stepConn then
		stepConn:Disconnect()
		stepConn = nil
	end
end

local function wakeGore()
	if not stepConn then
		stepConn = RunService.Heartbeat:Connect(stepGore)
	end
end

local function ageOf(inst: Instance): number
	local at = inst:GetAttribute("SeveredAt")
	return if typeof(at) == "number" then math.max(workspace:GetServerTimeNow() - at, 0) else 0
end

local function onStump(inst: Instance)
	if not inst:IsA("Attachment") then
		return
	end
	local stump = inst :: Attachment
	local age = ageOf(stump)
	if bleeders[stump] or age >= BLEED_TIME then
		return
	end
	local rig = acquireStumpRig()
	if not rig then
		return
	end
	rig.busy = true
	local now = os.clock()
	local born = now - age
	bleeders[stump] = {
		stump = stump,
		rig = rig,
		born = born,
		acc = 0,
		dripAcc = 0,
		nextPulse = born + SPURT_STRONG,
		nextSplat = now,
		splatsLeft = STUMP_SPLATS,
	}
	rig.anchor.WorldCFrame = stump.WorldCFrame
	if age < 0.5 then
		bloodBurst(stump.WorldPosition, stump.WorldAxis, true)
	end
	wakeGore()
end

local function onLimb(inst: Instance)
	if not inst:IsA("BasePart") then
		return
	end
	local part = inst :: BasePart
	local age = ageOf(part)
	if limbs[part] or age >= LIMB_LIFETIME then
		return
	end
	-- at the cap the oldest limb is let go (it keeps its pool)
	local count, oldest = 0, nil :: Limb?
	for _, other in limbs do
		count += 1
		if not oldest or other.born < oldest.born then
			oldest = other
		end
	end
	if oldest and count >= GORE_LIMITS.Limbs then
		untrackLimb(oldest.part, false)
	end
	local now = os.clock()
	local zone = part:GetAttribute("Zone")
	local severedAt = part:GetAttribute("SeveredAt")
	local l: Limb = {
		part = part,
		born = now - age,
		severedAt = if typeof(severedAt) == "number" then severedAt else workspace:GetServerTimeNow(),
		cutSign = if zone == "Head" then -1 else 1,
		rig = nil,
		face = nil,
		pool = nil,
		poolToken = 0,
		flying = false,
		flightStart = now,
		prevVy = 0,
		restSince = nil,
	}
	limbs[part] = l
	if zone ~= "Head" then -- the head's mesh hides its part's faces
		local face = acquireFace()
		if face then
			face.Face = Enum.NormalId.Top
			face.Adornee = part
			face.Enabled = true
			l.face = face
		end
	end
	if age < 0.75 then
		play("Sever", part.Position)
		local rig = acquireLimbRig()
		if rig then
			rig.busy = true
			l.rig = rig
			placeLimbRig(l, rig)
			rig.trail:Clear()
			rig.trail.Enabled = true
			rig.drops.Enabled = true
			rig.drops:Emit(10)
		end
		l.flying = true
		wakeGore()
	else
		landLimb(l, false) -- already lying there (joined late, streamed in)
	end
end

if GORE then
	CollectionService:GetInstanceAddedSignal("BloodStump"):Connect(onStump)
	CollectionService:GetInstanceRemovedSignal("BloodStump"):Connect(function(inst)
		if inst:IsA("Attachment") then
			releaseBleeder(inst :: Attachment)
		end
	end)
	CollectionService:GetInstanceAddedSignal("SeveredLimb"):Connect(onLimb)
	CollectionService:GetInstanceRemovedSignal("SeveredLimb"):Connect(function(inst)
		if inst:IsA("BasePart") then
			untrackLimb(inst :: BasePart, true)
		end
	end)
	for _, inst in CollectionService:GetTagged("BloodStump") do
		onStump(inst)
	end
	for _, inst in CollectionService:GetTagged("SeveredLimb") do
		onLimb(inst)
	end
end

-- Feedback: impacts -------------------------------------------------------------
local function rootOf(model: any): BasePart?
	if typeof(model) ~= "Instance" or not model:IsA("Model") then
		return nil
	end
	local root = model:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root :: BasePart else nil
end

FeedbackRemote.OnClientEvent:Connect(function(kind, attacker, _target, _damage, worldPosition)
	if kind ~= "Hit" and kind ~= "Kill" and kind ~= "Parried" then
		return
	end
	if typeof(worldPosition) ~= "Vector3" then
		return
	end
	-- spray away from the attacker, roughly level
	local dir = Vector3.zero
	local aRoot = rootOf(attacker)
	if aRoot then
		dir = (worldPosition - aRoot.Position) * Vector3.new(1, 0.35, 1)
	end
	if dir.Magnitude < 1e-3 then
		local camera = workspace.CurrentCamera
		dir = camera and camera.CFrame.LookVector or Vector3.zAxis
	end
	if kind == "Parried" then
		play("Parry", worldPosition)
		sparkBurst(worldPosition, -dir)
	elseif kind == "Hit" then
		play("Hit", worldPosition)
		bloodBurst(worldPosition, dir, false)
	else
		play("Kill", worldPosition)
		play("KillSpurt", worldPosition)
		bloodBurst(worldPosition, dir, true)
		if GORE then
			splashGround(worldPosition, dir)
		end
	end
end)

-- Swings: whoosh at release ---------------------------------------------------
type Tracked = { token: number, conns: { RBXScriptConnection } }
local tracked: { [Model]: Tracked } = {}

local function onSwingStart(model: Model)
	local entry = tracked[model]
	if not entry then
		return
	end
	entry.token += 1
	local token = entry.token
	local action = model:GetAttribute("BladeAction")
	local startedAt = model:GetAttribute("BladeStart")
	if typeof(action) ~= "string" or typeof(startedAt) ~= "number" or startedAt <= 0 then
		return
	end
	local cfg = Actions[action]
	local cueName = WHOOSH_FOR_ACTION[action]
	if not cfg or not cueName then
		return
	end
	local untilRelease = startedAt + cfg.windup - workspace:GetServerTimeNow()
	if model == player.Character then
		-- our own swing began on this client half a round trip before the
		-- server stamped BladeStart; release here is that much earlier
		untilRelease -= player:GetNetworkPing() * 0.5
	end
	if untilRelease < -WHOOSH_LATE_LIMIT then
		return
	end
	task.delay(math.max(untilRelease, 0), function()
		if tracked[model] ~= entry or entry.token ~= token then
			return -- untracked, or a newer action replaced this one
		end
		local root = rootOf(model)
		local hum = model:FindFirstChildOfClass("Humanoid")
		if not root or (hum and hum.Health <= 0) then
			return
		end
		local camera = workspace.CurrentCamera
		if camera and (camera.CFrame.Position - root.Position).Magnitude > SOUNDS[cueName].range.Max then
			return -- out of earshot
		end
		play(cueName, root.Position, model)
	end)
end

local function untrack(inst: Instance)
	local model = inst :: Model
	local entry = tracked[model]
	if not entry then
		return
	end
	tracked[model] = nil
	for _, conn in entry.conns do
		conn:Disconnect()
	end
	releaseFollowers(model)
end

local function track(inst: Instance)
	if not inst:IsA("Model") then
		return
	end
	local model = inst :: Model
	if tracked[model] then
		return
	end
	local entry: Tracked = { token = 0, conns = {} }
	tracked[model] = entry
	table.insert(
		entry.conns,
		model:GetAttributeChangedSignal("BladeStart"):Connect(function()
			onSwingStart(model)
		end)
	)
	table.insert(
		entry.conns,
		model.Destroying:Connect(function()
			untrack(model)
		end)
	)
end

CollectionService:GetInstanceAddedSignal("Combatant"):Connect(track)
CollectionService:GetInstanceRemovedSignal("Combatant"):Connect(untrack)
for _, model in CollectionService:GetTagged("Combatant") do
	track(model)
end
