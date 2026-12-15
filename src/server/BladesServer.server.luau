--!strict
-- Server side of the combat prototype.
-- Players detect their own hits (they see the swing with no latency) and the
-- server validates each claim: right swing, inside the release window, in
-- range, in front, not parried. Dummies have no client, so the server sweeps
-- their blades itself with the same maths.

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Blades = ReplicatedStorage:WaitForChild("Blades")
local Config = require(Blades.Config)
local SwingMath = require(Blades.SwingMath)
local Sweep = require(Blades.Sweep)
local Remotes = Blades:WaitForChild("Remotes")
local ActionRemote = Remotes.Action :: RemoteEvent
local HitRemote = Remotes.Hit :: RemoteEvent
local FeedbackRemote = Remotes.Feedback :: RemoteEvent
local LookRemote = Remotes.Look :: UnreliableRemoteEvent

local swordAsset = ReplicatedStorage:WaitForChild("Assets"):WaitForChild("Longsword")
local BLADE_BASE = swordAsset:GetAttribute("BladeBase") :: number
local BLADE_TIP = swordAsset:GetAttribute("BladeTip") :: number
local MAX_REACH = SwingMath.maxReach(BLADE_TIP)

type State = {
	action: string?,
	start: number,
	seq: number,
	busyUntil: number,
	hit: { [Model]: boolean },
	sweep: any?,
	lastT: number,
}

local states: { [Model]: State } = {}

local function now(): number
	return workspace:GetServerTimeNow()
end

local function stateOf(model: Model): State
	local s = states[model]
	if not s then
		s = { action = nil, start = 0, seq = 0, busyUntil = 0, hit = {}, sweep = nil, lastT = 0 }
		states[model] = s
	end
	return s
end

local function alive(model: Model?): Humanoid?
	if not model or not model.Parent then
		return nil
	end
	local hum = model:FindFirstChildOfClass("Humanoid")
	if hum and hum.Health > 0 then
		return hum
	end
	return nil
end

local function begin(model: Model, action: string, seq: number)
	local s = stateOf(model)
	local t = now()
	s.action = action
	s.start = t
	s.seq = seq
	s.busyUntil = t + SwingMath.duration(action)
	s.hit = {}
	s.lastT = 0
	if s.sweep then
		s.sweep:reset()
	end
	model:SetAttribute("BladeAction", action)
	model:SetAttribute("BladeStart", t)
end

local function reject(player: Player?, reason: string)
	if player then
		print(`[Blades] rejected hit from {player.Name}: {reason}`)
		FeedbackRemote:FireClient(player, "Rejected", reason)
	end
end

-- Applies one hit after all checks that do not depend on who detected it.
local function applyHit(attacker: Model, target: Model, part: BasePart, player: Player?)
	local s = stateOf(attacker)
	local cfg = Config.Actions[s.action :: string]
	local hum = alive(target)
	if not hum then
		return reject(player, "target dead")
	end
	if s.hit[target] then
		return -- already struck by this swing
	end
	s.hit[target] = true

	local aRoot = attacker:FindFirstChild("HumanoidRootPart") :: BasePart?
	local tRoot = target:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not aRoot or not tRoot then
		return reject(player, "missing root")
	end

	-- parry: defender inside their block window and facing the attacker
	local ts = states[target]
	if ts and ts.action == "Parry" then
		local pc = Config.Actions.Parry
		local el = now() - ts.start
		local toAttacker = (aRoot.Position - tRoot.Position) * Vector3.new(1, 0, 1)
		local facing = toAttacker.Magnitude > 0.01 and tRoot.CFrame.LookVector:Dot(toAttacker.Unit) or 1
		if el >= 0 and el <= pc.windup + pc.release + 0.1 and facing >= Config.ParryFacingDot then
			s.busyUntil = now() + Config.ParriedStun
			FeedbackRemote:FireAllClients("Parried", attacker, target, 0, part.Position)
			return
		end
	end

	-- the root part overlaps the torso; which one a ray reports is arbitrary
	local zone = part.Name == "HumanoidRootPart" and "Torso" or part.Name
	local mult = Config.ZoneMultiplier[zone] or Config.LimbMultiplier
	local damage = math.floor(cfg.damage * mult + 0.5)
	if target:GetAttribute("IsDummy") and damage >= hum.Health then
		hum.Health = hum.MaxHealth -- dummies reset instead of dying
		FeedbackRemote:FireAllClients("Kill", attacker, target, damage, part.Position)
	else
		hum:TakeDamage(damage)
		FeedbackRemote:FireAllClients("Hit", attacker, target, damage, part.Position)
	end
end

ActionRemote.OnServerEvent:Connect(function(player, seq, action, pitch)
	if typeof(seq) ~= "number" or typeof(action) ~= "string" or not Config.Actions[action] then
		return
	end
	local character = player.Character
	if not alive(character) then
		return
	end
	local s = stateOf(character :: Model)
	if now() < s.busyUntil - Config.Validation.StartTolerance then
		print(`[Blades] {player.Name} started {action} while busy; ignored`)
		return
	end
	if typeof(pitch) == "number" and pitch == pitch then
		(character :: Model):SetAttribute("LookPitch", math.clamp(pitch, -1.5, 1.5))
	end
	begin(character :: Model, action, seq)
end)

LookRemote.OnServerEvent:Connect(function(player, pitch)
	local character = player.Character
	if character and typeof(pitch) == "number" and pitch == pitch then
		character:SetAttribute("LookPitch", math.clamp(pitch, -1.5, 1.5))
	end
end)

HitRemote.OnServerEvent:Connect(function(player, seq, target, partName)
	local character = player.Character
	if not alive(character) or typeof(seq) ~= "number" or typeof(partName) ~= "string" then
		return
	end
	if typeof(target) ~= "Instance" or not target:IsA("Model") or not CollectionService:HasTag(target, "Combatant") then
		return reject(player, "bad target")
	end
	if target == character then
		return reject(player, "self hit")
	end
	local s = stateOf(character :: Model)
	local cfg = s.action and Config.Actions[s.action]
	if not cfg or s.seq ~= seq or cfg.kind == "Parry" then
		return reject(player, "no matching swing")
	end
	local v = Config.Validation
	local el = now() - s.start
	if el < cfg.windup - v.EarlyTolerance or el > cfg.windup + cfg.release + v.LateTolerance then
		return reject(player, string.format("outside release window (%.0f ms into swing)", el * 1000))
	end
	local part = target:FindFirstChild(partName)
	local root = (character :: Model):FindFirstChild("HumanoidRootPart") :: BasePart?
	if not part or not part:IsA("BasePart") or not root then
		return reject(player, "bad part")
	end
	local offset = part.Position - root.Position
	if offset.Magnitude > MAX_REACH + v.RangeTolerance then
		return reject(player, string.format("out of range (%.1f studs)", offset.Magnitude))
	end
	local flat = offset * Vector3.new(1, 0, 1)
	if flat.Magnitude > 1.5 and root.CFrame.LookVector:Dot(flat.Unit) < -0.25 then
		return reject(player, "target behind attacker")
	end
	applyHit(character :: Model, target, part, player)
end)

local function onCharacter(character: Model)
	CollectionService:AddTag(character, "Combatant")
	character:SetAttribute("BladeAction", "")
	character:SetAttribute("BladeStart", 0)
	character:SetAttribute("LookPitch", 0)
	character.Destroying:Connect(function()
		states[character] = nil
	end)
end

local function onPlayer(player: Player)
	player.CharacterAdded:Connect(onCharacter)
	if player.Character then
		onCharacter(player.Character)
	end
end
Players.PlayerAdded:Connect(onPlayer)
for _, player in Players:GetPlayers() do
	onPlayer(player)
end

-- Dummies -------------------------------------------------------------------
local STRIKES = { "Right", "Left", "Overhead", "Under", "Stab" }
local nextDummyAttack: { [Model]: number } = {}

RunService.Heartbeat:Connect(function()
	local t = now()
	for _, dummy in CollectionService:GetTagged("Combatant") do
		if not dummy:GetAttribute("IsDummy") or not dummy:GetAttribute("AutoAttack") or not alive(dummy) then
			continue
		end
		local s = stateOf(dummy)
		if t >= s.busyUntil and t >= (nextDummyAttack[dummy] or 0) then
			nextDummyAttack[dummy] = t + Config.DummyAttackInterval
			begin(dummy, STRIKES[math.random(#STRIKES)], s.seq + 1)
		end
		local action = s.action
		local root = dummy:FindFirstChild("HumanoidRootPart") :: BasePart?
		if not action or not root then
			continue
		end
		if not s.sweep then
			local params = RaycastParams.new()
			params.FilterType = Enum.RaycastFilterType.Exclude
			params.FilterDescendantsInstances = { dummy }
			s.sweep = Sweep.new(params, BLADE_BASE, BLADE_TIP, Config.BladeSamples)
		end
		local el = t - s.start
		local eye = SwingMath.eyeFromRoot(root.CFrame, 0)
		local cfg = Config.Actions[action]
		local r0, r1 = cfg.windup, cfg.windup + cfg.release
		local results = {}
		if el > r0 and s.lastT < r1 then
			local t0, t1 = math.max(s.lastT, r0), math.min(el, r1 - 1e-6)
			local steps = math.clamp(math.ceil((t1 - t0) * Config.SubstepHz), 1, Config.MaxSubsteps)
			for i = (s.lastT < r0 and 0 or 1), steps do
				local pose = SwingMath.poseAt(action, t0 + (t1 - t0) * (i / steps))
				s.sweep:step(eye * pose, results)
			end
		end
		s.lastT = el
		for _, result in results do
			local target = Sweep.findCombatant(result.Instance)
			if target and target ~= dummy and not s.hit[target] and result.Instance:IsA("BasePart") then
				applyHit(dummy, target, result.Instance, nil)
			end
		end
	end
end)
