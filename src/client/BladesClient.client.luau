--!strict
-- Client side of the combat prototype: first-person viewmodel, input,
-- local hit detection, and drawing everyone else's sword and arms.

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local player = Players.LocalPlayer
local camera = workspace.CurrentCamera :: Camera

local Blades = ReplicatedStorage:WaitForChild("Blades")
local Config = require(Blades:WaitForChild("Config"))
local SwingMath = require(Blades:WaitForChild("SwingMath"))
local Sweep = require(Blades:WaitForChild("Sweep"))
local Remotes = Blades:WaitForChild("Remotes")
local ActionRemote = Remotes:WaitForChild("Action") :: RemoteEvent
local HitRemote = Remotes:WaitForChild("Hit") :: RemoteEvent
local FeedbackRemote = Remotes:WaitForChild("Feedback") :: RemoteEvent
local LookRemote = Remotes:WaitForChild("Look") :: UnreliableRemoteEvent

local context = ReplicatedStorage:WaitForChild("Inputs"):WaitForChild("CombatContext")
local attackAction = context:WaitForChild("Attack") :: InputAction
local parryAction = context:WaitForChild("Parry") :: InputAction
local stabAction = context:WaitForChild("Stab") :: InputAction
local directionAction = context:WaitForChild("SwingDirection") :: InputAction

local swordAsset = ReplicatedStorage:WaitForChild("Assets"):WaitForChild("Longsword") :: Model
local BLADE_BASE = swordAsset:GetAttribute("BladeBase") :: number
local BLADE_TIP = swordAsset:GetAttribute("BladeTip") :: number

player.CameraMode = Enum.CameraMode.LockFirstPerson
camera.FieldOfView = 85

local function makeSword(parent: Instance): Model
	local sword = swordAsset:Clone()
	for _, d in sword:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
		end
	end
	sword.Parent = parent
	return sword
end

-- Viewmodel -------------------------------------------------------------------
local viewmodel = Instance.new("Model")
viewmodel.Name = "Viewmodel"
viewmodel.Parent = camera

local vmSword = makeSword(viewmodel)
for _, d in vmSword:GetDescendants() do
	if d:IsA("BasePart") then
		d.CastShadow = false
	end
end

local function makeArm(): Part
	local arm = Instance.new("Part")
	arm.Size = Vector3.new(0.72, 0.72, 2.3)
	arm.Anchored = true
	arm.CanCollide = false
	arm.CanQuery = false
	arm.CanTouch = false
	arm.CastShadow = false
	arm.Material = Enum.Material.SmoothPlastic
	arm.Parent = viewmodel
	return arm
end
local rightArm, leftArm = makeArm(), makeArm()
local RIGHT_SHOULDER = Vector3.new(0.85, -1.0, 0.3)
local LEFT_SHOULDER = Vector3.new(-0.85, -1.0, 0.3)

local function colourArms(character: Model)
	local r = character:WaitForChild("Right Arm", 5)
	local l = character:WaitForChild("Left Arm", 5)
	if r and r:IsA("BasePart") then
		rightArm.Color = r.Color
	end
	if l and l:IsA("BasePart") then
		leftArm.Color = l.Color
	end
end

-- blade trail, visible only while the swing can hit
vmSword:PivotTo(CFrame.identity)
local trailHost = vmSword.PrimaryPart :: BasePart
local a0, a1 = Instance.new("Attachment"), Instance.new("Attachment")
a0.Parent, a1.Parent = trailHost, trailHost
a0.WorldPosition = Vector3.new(0, 0, -(BLADE_BASE + (BLADE_TIP - BLADE_BASE) * 0.35))
a1.WorldPosition = Vector3.new(0, 0, -BLADE_TIP)
local trail = Instance.new("Trail")
trail.Attachment0, trail.Attachment1 = a0, a1
trail.Lifetime = 0.11
trail.LightEmission = 0.4
trail.Color = ColorSequence.new(Color3.fromRGB(235, 238, 245))
trail.Transparency = NumberSequence.new(0.55, 1)
trail.Enabled = false
trail.Parent = trailHost

-- HUD ---------------------------------------------------------------------------
local gui = Instance.new("ScreenGui")
gui.Name = "BladesHud"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.Parent = player:WaitForChild("PlayerGui")

local crosshair = Instance.new("Frame")
crosshair.AnchorPoint = Vector2.new(0.5, 0.5)
crosshair.Position = UDim2.fromScale(0.5, 0.5)
crosshair.Size = UDim2.fromOffset(4, 4)
crosshair.BackgroundColor3 = Color3.new(1, 1, 1)
crosshair.BorderSizePixel = 0
crosshair.Parent = gui

local feedbackLabel = Instance.new("TextLabel")
feedbackLabel.AnchorPoint = Vector2.new(0.5, 0)
feedbackLabel.Position = UDim2.fromScale(0.5, 0.58)
feedbackLabel.Size = UDim2.fromOffset(500, 28)
feedbackLabel.BackgroundTransparency = 1
feedbackLabel.Font = Enum.Font.GothamBold
feedbackLabel.TextSize = 20
feedbackLabel.TextColor3 = Color3.new(1, 1, 1)
feedbackLabel.TextStrokeTransparency = 0.4
feedbackLabel.Text = ""
feedbackLabel.Parent = gui

local helpLabel = Instance.new("TextLabel")
helpLabel.AnchorPoint = Vector2.new(0, 1)
helpLabel.Position = UDim2.new(0, 12, 1, -12)
helpLabel.Size = UDim2.fromOffset(520, 20)
helpLabel.BackgroundTransparency = 1
helpLabel.Font = Enum.Font.Gotham
helpLabel.TextSize = 14
helpLabel.TextXAlignment = Enum.TextXAlignment.Left
helpLabel.TextColor3 = Color3.fromRGB(220, 220, 220)
helpLabel.TextStrokeTransparency = 0.5
helpLabel.Text = "LMB strike (flick the mouse to pick the side)   F / MMB stab   RMB parry"
helpLabel.Parent = gui

local hurtFlash = Instance.new("Frame")
hurtFlash.Size = UDim2.fromScale(1, 1)
hurtFlash.BackgroundColor3 = Color3.fromRGB(170, 20, 20)
hurtFlash.BackgroundTransparency = 1
hurtFlash.BorderSizePixel = 0
hurtFlash.Parent = gui

local feedbackUntil = 0
local function showFeedback(text: string, colour: Color3)
	feedbackLabel.Text = text
	feedbackLabel.TextColor3 = colour
	feedbackUntil = os.clock() + 1.4
end

-- Local swing state ---------------------------------------------------------
type Swing = { action: string, elapsed: number, seq: number, total: number, hit: { [Model]: boolean } }

local current: Swing? = nil
local buffered: { action: string, at: number }? = nil
local seq = 0
local hitStopUntil = 0
local shake = 0
local directionAccum = Vector2.zero
local lastEye: CFrame? = nil

local sweepParams = RaycastParams.new()
sweepParams.FilterType = Enum.RaycastFilterType.Exclude
local sweep = Sweep.new(sweepParams, BLADE_BASE, BLADE_TIP, Config.BladeSamples)

local function onCharacter(character: Model)
	sweepParams.FilterDescendantsInstances = { character, viewmodel }
	current = nil
	task.spawn(colourArms, character)
end
player.CharacterAdded:Connect(onCharacter)
if player.Character then
	onCharacter(player.Character)
end

local function lookPitch(): number
	return math.asin(math.clamp(camera.CFrame.LookVector.Y, -1, 1))
end

local function start(action: string)
	local character = player.Character
	local hum = character and character:FindFirstChildOfClass("Humanoid")
	if not hum or hum.Health <= 0 then
		return
	end
	seq += 1
	current = { action = action, elapsed = 0, seq = seq, total = SwingMath.duration(action), hit = {} }
	sweep:reset()
	lastEye = nil
	ActionRemote:FireServer(seq, action, lookPitch())
end

local function request(action: string)
	if current then
		buffered = { action = action, at = os.clock() }
	else
		start(action)
	end
end

local function strikeFromMouse(): string
	local d = directionAccum
	if d.Magnitude < 4 then
		return "Right"
	end
	if math.abs(d.X) >= math.abs(d.Y) then
		return d.X < 0 and "Right" or "Left" -- the blade travels the way the mouse moved
	end
	return d.Y > 0 and "Overhead" or "Under"
end

attackAction.Pressed:Connect(function()
	request(strikeFromMouse())
end)
stabAction.Pressed:Connect(function()
	request("Stab")
end)
parryAction.Pressed:Connect(function()
	request("Parry")
end)

local KICK: { [string]: Vector3 } = { -- pitch, yaw, roll in degrees at mid-release
	Right = Vector3.new(-0.6, 1.2, 2.2),
	Left = Vector3.new(-0.6, -1.2, -2.2),
	Overhead = Vector3.new(-2.4, 0, 0),
	Under = Vector3.new(1.8, 0, 0.6),
	Stab = Vector3.new(0, 0, 0),
}

local function placeArm(arm: Part, eye: CFrame, shoulder: Vector3, hand: Vector3)
	local from = eye * shoulder
	local d = hand - from
	if d.Magnitude < 1e-3 then
		return
	end
	arm.CFrame = CFrame.lookAlong(hand - d.Unit * (arm.Size.Z / 2 - 0.15), d.Unit, eye.UpVector)
end

local function registerHit(swing: Swing, result: RaycastResult)
	local target = Sweep.findCombatant(result.Instance)
	if not target or swing.hit[target] or target == player.Character then
		return
	end
	local hum = target:FindFirstChildOfClass("Humanoid")
	if not hum or hum.Health <= 0 then
		return
	end
	swing.hit[target] = true
	HitRemote:FireServer(swing.seq, target, result.Instance.Name)
	hitStopUntil = os.clock() + Config.HitStop
	shake = 1
end

RunService:BindToRenderStep("BladesViewmodel", Enum.RenderPriority.Camera.Value + 1, function(dt)
	local d = directionAction:GetState()
	if typeof(d) == "Vector2" then
		directionAccum = directionAccum * math.exp(-dt / 0.12) + d
	end

	local swing = current
	local pose, phase, progress = SwingMath.Idle, "Idle", 0
	local prevT = 0
	if swing then
		local scale = os.clock() < hitStopUntil and 0.04 or 1
		prevT = swing.elapsed
		swing.elapsed += dt * scale
		if swing.elapsed >= swing.total then
			current = nil
			swing = nil
		else
			pose, phase, progress = SwingMath.poseAt(swing.action, swing.elapsed)
		end
	end
	if not current and buffered then
		if os.clock() - buffered.at <= Config.InputBuffer then
			start(buffered.action)
		end
		buffered = nil
	end

	-- camera kick and impact shake; the default camera resets it every frame
	local kick = swing and phase == "Release" and KICK[swing.action]
	if kick or shake > 0.01 then
		local k = kick and math.sin(math.pi * progress) or 0
		local kv = kick or Vector3.zero
		local s = shake * 0.012
		camera.CFrame *= CFrame.Angles(
			math.rad(kv.X) * k + (math.random() - 0.5) * s,
			math.rad(kv.Y) * k + (math.random() - 0.5) * s,
			math.rad(kv.Z) * k
		)
	end
	shake *= math.exp(-dt / 0.08)

	local eye = camera.CFrame

	if swing and phase == "Release" and Config.Actions[swing.action].kind ~= "Parry" then
		local span = swing.elapsed - prevT
		local steps = math.clamp(math.ceil(span * Config.SubstepHz), 1, Config.MaxSubsteps)
		local results = {}
		for i = 1, steps do
			local a = i / steps
			local p, ph = SwingMath.poseAt(swing.action, prevT + span * a)
			if ph == "Release" then
				local e = lastEye and lastEye:Lerp(eye, a) or eye
				sweep:step(e * p, results)
			end
		end
		for _, result in results do
			registerHit(swing, result)
		end
	end
	lastEye = eye

	local bob = CFrame.new(0, math.sin(os.clock() * 1.7) * 0.012, 0)
	local swordCF = eye * bob * pose
	vmSword:PivotTo(swordCF)
	placeArm(rightArm, eye, RIGHT_SHOULDER, swordCF * Vector3.new(0, 0, -0.1))
	placeArm(leftArm, eye, LEFT_SHOULDER, swordCF * Vector3.new(0, 0, 0.22))
	trail.Enabled = phase == "Release" and swing ~= nil and Config.Actions[swing.action].kind ~= "Parry"

	if os.clock() > feedbackUntil then
		feedbackLabel.Text = ""
	end
	hurtFlash.BackgroundTransparency = math.min(1, hurtFlash.BackgroundTransparency + dt * 2.5)
end)

task.spawn(function()
	while true do
		task.wait(1 / 15)
		LookRemote:FireServer(lookPitch())
	end
end)

FeedbackRemote.OnClientEvent:Connect(function(kind, attacker, target, damage)
	local me = player.Character
	if kind == "Rejected" then
		showFeedback("hit rejected: " .. tostring(attacker), Color3.fromRGB(255, 190, 90))
	elseif kind == "Parried" then
		if attacker == me then
			showFeedback("PARRIED", Color3.fromRGB(255, 190, 90))
			local swing = current
			if swing then -- knocked straight into recovery
				local cfg = Config.Actions[swing.action]
				swing.elapsed = math.max(swing.elapsed, cfg.windup + cfg.release)
			end
			shake = 1.5
		elseif target == me then
			showFeedback("BLOCKED", Color3.fromRGB(140, 220, 255))
			shake = 0.8
		end
	elseif kind == "Hit" or kind == "Kill" then
		if attacker == me then
			local name = typeof(target) == "Instance" and target.Name or "?"
			showFeedback(`{kind == "Kill" and "KILL" or "HIT"} {name}  -{damage}`, Color3.fromRGB(255, 255, 255))
		elseif target == me then
			hurtFlash.BackgroundTransparency = 0.55
			shake = 1.5
		end
	end
end)

-- Everyone else's sword and arms ----------------------------------------------
local remoteFolder = Instance.new("Folder")
remoteFolder.Name = "BladesRemote"
remoteFolder.Parent = workspace

local remoteSwords: { [Model]: Model } = {}

local function track(model: Instance)
	if model:IsA("Model") and not remoteSwords[model] then
		remoteSwords[model] = makeSword(remoteFolder)
	end
end
local function untrack(model: Instance)
	local sword = remoteSwords[model :: Model]
	if sword then
		sword:Destroy()
		remoteSwords[model :: Model] = nil
	end
end
CollectionService:GetInstanceAddedSignal("Combatant"):Connect(track)
CollectionService:GetInstanceRemovedSignal("Combatant"):Connect(untrack)
for _, model in CollectionService:GetTagged("Combatant") do
	track(model)
end

local HIDDEN = CFrame.new(0, -500, 0)

local function aimArm(torso: BasePart, jointName: string, side: number, hand: Vector3)
	local joint = torso:FindFirstChild(jointName)
	if not joint or not joint:IsA("Motor6D") then
		return
	end
	local shoulder = torso.CFrame * Vector3.new(side, 0.5, 0)
	local d = hand - shoulder
	local len = d.Magnitude
	if len < 1e-3 then
		return
	end
	local dir = d / len
	local up = -dir
	local hint = torso.CFrame.LookVector
	local right = up:Cross(hint)
	if right.Magnitude < 1e-3 then
		right = up:Cross(torso.CFrame.RightVector)
	end
	right = right.Unit
	local centre = shoulder + dir * (math.clamp(len, 1.1, 2.1) - 1.0)
	local armCF = CFrame.fromMatrix(centre, right, up)
	joint.Transform = (torso.CFrame * joint.C0):Inverse() * armCF * joint.C1
end

RunService.PreSimulation:Connect(function()
	local serverNow = workspace:GetServerTimeNow()
	for model, sword in remoteSwords do
		local root = model:FindFirstChild("HumanoidRootPart")
		local torso = model:FindFirstChild("Torso")
		if model == player.Character or not root or not torso or not root:IsA("BasePart") or not torso:IsA("BasePart") then
			sword:PivotTo(HIDDEN)
			continue
		end
		local action = model:GetAttribute("BladeAction")
		local startedAt = model:GetAttribute("BladeStart")
		local pose = SwingMath.Idle
		if typeof(action) == "string" and action ~= "" and typeof(startedAt) == "number" then
			pose = SwingMath.poseAt(action, serverNow - startedAt)
		end
		local pitch = model:GetAttribute("LookPitch")
		local eye = SwingMath.eyeFromRoot(root.CFrame, typeof(pitch) == "number" and pitch or 0)
		local swordCF = eye * pose
		sword:PivotTo(swordCF)
		aimArm(torso, "Right Shoulder", 1.5, swordCF * Vector3.new(0, 0, -0.1))
		aimArm(torso, "Left Shoulder", -1.5, swordCF * Vector3.new(0, 0, 0.22))
	end
end)
