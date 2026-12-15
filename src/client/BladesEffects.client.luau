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

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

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
type Cue = { ids: { number }, volume: number, pitch: NumberRange, range: NumberRange, voices: number }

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

local function emitter(name: string, props: { [string]: any }): ParticleEmitter
	local e = Instance.new("ParticleEmitter")
	e.Name = name
	e.Enabled = false
	for key, value in props do
		(e :: any)[key] = value
	end
	e.Parent = fxAnchor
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
