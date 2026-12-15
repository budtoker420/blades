--!strict
-- Server side of the combat prototype.
-- Every fighter (player or dummy) has a CombatRules state; the server is the
-- authority on it. Players send inputs (Action) tagged with what their own
-- prediction made of them; the server applies them leniently with the same
-- rules and publishes the result as character attributes (BladeAction,
-- BladeStart, BladeStamina...) that every client renders from.
-- Players detect their own hits (they see the swing with no latency) and the
-- server validates each claim: right swing, inside the release window, in
-- range, in front, plausible turn speed; then CombatRules settles parry,
-- chamber or hit. Dummies have no client, so the server sweeps their blades
-- itself with the same maths and drives them with a small AI.

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Blades = ReplicatedStorage:WaitForChild("Blades")
local Config = require(Blades.Config)
local SwingMath = require(Blades.SwingMath)
local Sweep = require(Blades.Sweep)
local Rules = require(Blades.CombatRules)
local DebugBus = require(Blades:WaitForChild("DebugBus")) -- no-op hooks unless BladesDebugServer is on
local Remotes = Blades:WaitForChild("Remotes")
local ActionRemote = Remotes.Action :: RemoteEvent
local HitRemote = Remotes.Hit :: RemoteEvent
local FeedbackRemote = Remotes.Feedback :: RemoteEvent
local LookRemote = Remotes.Look :: UnreliableRemoteEvent

local swordAsset = ReplicatedStorage:WaitForChild("Assets"):WaitForChild("Longsword")
local BLADE_BASE = swordAsset:GetAttribute("BladeBase") :: number
local BLADE_TIP = swordAsset:GetAttribute("BladeTip") :: number
local MAX_REACH = SwingMath.maxReach(BLADE_TIP)
local THREAT_ALONG = BLADE_BASE + (BLADE_TIP - BLADE_BASE) * 0.6 -- blade point used for parry aim

local CLAIMS = { Start = true, Queued = true, Combo = true, Morph = true, Feint = true, FeintParry = true }

type Plan = { at: number, input: string }
type Info = {
	rules: Rules.State,
	hit: { [Model]: boolean }, -- targets struck by the current swing
	hitSeq: number,
	sweep: any?,
	sweepKey: string,
	lastT: number,
	published: { [string]: any },
	turnSeq: number, -- yaw travel since the current attack began (degrees)
	turnFrom: number,
	turn: number,
	yaw: number?,
	-- dummy AI
	nextAttack: number,
	plans: { Plan },
	judged: { [Model]: string },
}

local infos: { [Model]: Info } = {}

local function now(): number
	return workspace:GetServerTimeNow()
end

local function infoOf(model: Model): Info
	local info = infos[model]
	if not info then
		info = {
			rules = Rules.new(now(), Config),
			hit = {},
			hitSeq = -1,
			sweep = nil,
			sweepKey = "",
			lastT = 0,
			published = {},
			turnSeq = -1,
			turnFrom = 0,
			turn = 0,
			yaw = nil,
			nextAttack = 0,
			plans = {},
			judged = {},
		}
		infos[model] = info
	end
	return info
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

local function setIfChanged(model: Model, pub: { [string]: any }, name: string, value: any)
	if pub[name] ~= value then
		pub[name] = value
		model:SetAttribute(name, value)
	end
end

-- Publishes the rules state as attributes. BladeAction is written before
-- BladeStart: BladesEffects reads the action when the start changes.
local function publish(model: Model, info: Info)
	local s = info.rules
	local pub = info.published
	if info.hitSeq ~= s.seq then
		info.hitSeq = s.seq
		info.hit = {}
	end
	setIfChanged(model, pub, "BladeAction", s.action or "")
	setIfChanged(model, pub, "BladeStart", s.start)
	setIfChanged(model, pub, "BladeStamina", s.stamina)
	setIfChanged(model, pub, "BladeStaminaAt", s.staminaAt)
	setIfChanged(model, pub, "BladeRegenAt", s.regenAt)
	setIfChanged(model, pub, "BladeDisarmedUntil", s.disarmedUntil)
end

local function reject(player: Player?, reason: string)
	DebugBus.serverReject(player, reason)
	if player then
		print(`[Blades] rejected hit from {player.Name}: {reason}`)
		FeedbackRemote:FireClient(player, "Rejected", reason)
	end
end

local function eyeOf(model: Model, root: BasePart): CFrame
	local pitch = model:GetAttribute("LookPitch")
	return SwingMath.eyeFromRoot(root.CFrame, typeof(pitch) == "number" and pitch or 0)
end

local function yawOf(cf: CFrame): number
	local look = cf.LookVector
	return math.atan2(-look.X, -look.Z)
end

-- Applies one hit after all checks that do not depend on who detected it.
local function applyHit(attacker: Model, target: Model, part: BasePart, player: Player?)
	local info = infoOf(attacker)
	local s = info.rules
	local hum = alive(target)
	if not hum then
		return reject(player, "target dead")
	end
	if info.hit[target] then
		return -- already struck by this swing
	end
	local aRoot = attacker:FindFirstChild("HumanoidRootPart") :: BasePart?
	local tRoot = target:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not aRoot or not tRoot or not s.action then
		return reject(player, "missing root")
	end
	info.hit[target] = true

	local t = now()
	local tinfo = infoOf(target)
	Rules.tick(tinfo.rules, t, Config)
	-- parry aim: where the attacker's blade is now, seen from the defender's eye
	local sword = eyeOf(attacker, aRoot) * SwingMath.poseAt(s.action :: string, t - s.start)
	local threat = sword.Position + sword.LookVector * THREAT_ALONG
	local eye = eyeOf(target, tRoot)
	local covered = Rules.parryCovers(eye.LookVector, eye.Position, aRoot.Position, threat, Config)
	local cfg = Config.Actions[s.action :: string]
	local outcome = Rules.resolveHit(s, tinfo.rules, t, covered, Config)
	publish(attacker, info)
	publish(target, tinfo)

	if outcome.kind == "None" then
		return reject(player, "swing already stopped")
	elseif outcome.kind == "Parried" or outcome.kind == "Chambered" then
		-- one "Parried" event for both, so BladesEffects plays the clash;
		-- the sixth argument tells the HUD a chamber from a parry
		local how = if outcome.kind == "Chambered" then "Chamber" else nil
		FeedbackRemote:FireAllClients("Parried", attacker, target, 0, part.Position, how)
		if outcome.disarmed then
			FeedbackRemote:FireAllClients("Disarmed", attacker, target, 0, part.Position)
		end
		return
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
	if outcome.flinched then
		FeedbackRemote:FireAllClients("Flinched", attacker, target, 0, part.Position)
	end
end

ActionRemote.OnServerEvent:Connect(function(player, seq, input, pitch, claim)
	if typeof(seq) ~= "number" or seq ~= seq or typeof(input) ~= "string" then
		return
	end
	if input ~= "Feint" and not Config.Actions[input] then
		return
	end
	if typeof(claim) ~= "string" or not CLAIMS[claim] then
		claim = nil
	end
	local character = player.Character
	if not alive(character) then
		return
	end
	local model = character :: Model
	if typeof(pitch) == "number" and pitch == pitch then
		model:SetAttribute("LookPitch", math.clamp(pitch, -1.5, 1.5))
	end
	local info = infoOf(model)
	local s = info.rules
	local result = Rules.input(s, input, now(), seq, Config, claim, true)
	if result.kind == "Ignored" then
		print(`[Blades] {player.Name}: {input} ({claim or "?"}) ignored: {result.reason}`)
		-- let the client fall back to what the server has
		FeedbackRemote:FireClient(player, "Denied", seq, result.reason, s.action or "", s.start, s.seq)
	end
	publish(model, info)
end)

LookRemote.OnServerEvent:Connect(function(player, pitch)
	local character = player.Character
	if character and typeof(pitch) == "number" and pitch == pitch then
		character:SetAttribute("LookPitch", math.clamp(pitch, -1.5, 1.5))
	end
end)

HitRemote.OnServerEvent:Connect(function(player, seq, target, partName)
	DebugBus.serverHit(player, seq, target, partName)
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
	local info = infoOf(character :: Model)
	local s = info.rules
	local t = now()
	Rules.tick(s, t, Config)
	publish(character :: Model, info)
	local cfg = s.action and Config.Actions[s.action]
	if not cfg or s.seq ~= seq or cfg.kind == "Parry" then
		return reject(player, "no matching swing")
	end
	if s.stopped then
		return reject(player, "swing was parried")
	end
	local v = Config.Validation
	local el = t - s.start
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
	-- the camera turn cap, seen through the character's facing
	if info.turnSeq == seq then
		local limit = Rules.maxTurn(cfg.kind, t - info.turnFrom, Config)
		if info.turn > limit then
			return reject(player, string.format("turned %.0f deg in %.2f s", info.turn, t - info.turnFrom))
		end
	end
	applyHit(character :: Model, target, part, player)
end)

local function onCharacter(character: Model)
	CollectionService:AddTag(character, "Combatant")
	infos[character] = nil
	local info = infoOf(character)
	character:SetAttribute("LookPitch", 0)
	publish(character, info)
	local hum = character:WaitForChild("Humanoid", 10)
	if hum and hum:IsA("Humanoid") then
		hum.StateChanged:Connect(function(_, new)
			if new == Enum.HumanoidStateType.Jumping and infos[character] then
				Rules.spend(info.rules, now(), Config.Stamina.JumpCost, Config)
				publish(character, info)
			end
		end)
	end
	character.Destroying:Connect(function()
		infos[character] = nil
	end)
end

local function onPlayer(player: Player)
	player.CharacterAdded:Connect(onCharacter)
	if player.Character then
		task.spawn(onCharacter, player.Character)
	end
end
Players.PlayerAdded:Connect(onPlayer)
for _, player in Players:GetPlayers() do
	onPlayer(player)
end

-- Dummies -----------------------------------------------------------------------
local STRIKES = { "Right", "Left", "Overhead", "Under" }
local D = Config.Dummy
local rng = Random.new()

local function pick(list: { string }): string
	return list[rng:NextInteger(1, #list)]
end

local function randomAttack(): string
	return if rng:NextNumber() < D.StabChance then "Stab" else pick(STRIKES)
end

local function act(dummy: Model, info: Info, input: string, t: number)
	local s = info.rules
	local seq = if input == "Feint" or Rules.classify(s, input, t, Config) == "Morph" then s.seq else s.seq + 1
	Rules.input(s, input, t, seq, Config)
	publish(dummy, info)
end

local function nearestFoe(dummy: Model, root: BasePart): (Model?, BasePart?)
	local best, bestRoot, bestDist = nil, nil, D.SightRange
	for _, model in CollectionService:GetTagged("Combatant") do
		if model ~= dummy and model:IsA("Model") and not model:GetAttribute("IsDummy") and alive(model) then
			local r = model:FindFirstChild("HumanoidRootPart")
			if r and r:IsA("BasePart") then
				local d = (r.Position - root.Position).Magnitude
				if d < bestDist then
					best, bestRoot, bestDist = model, r, d
				end
			end
		end
	end
	return best, bestRoot
end

-- Turns an anchored dummy about its root, at most TurnRate deg/s.
local function face(dummy: Model, root: BasePart, at: Vector3, dt: number)
	local to = (at - root.Position) * Vector3.new(1, 0, 1)
	if to.Magnitude < 0.5 then
		return
	end
	local want = math.atan2(-to.X, -to.Z)
	local diff = (want - yawOf(root.CFrame) + math.pi) % (2 * math.pi) - math.pi
	local stepMax = math.rad(D.TurnRate) * dt
	local turn = math.clamp(diff, -stepMax, stepMax)
	if math.abs(turn) < 1e-4 then
		return
	end
	local pivot = dummy:GetPivot()
	local p = root.Position
	dummy:PivotTo(CFrame.new(p) * CFrame.Angles(0, turn, 0) * CFrame.new(-p) * pivot)
end

-- Plans a reaction to each attack aimed at this dummy, once per swing.
local function defend(dummy: Model, info: Info, root: BasePart, t: number)
	for model, other in infos do
		if model == dummy or not model.Parent then
			continue
		end
		local os_ = other.rules
		local kind = Rules.kindOf(os_.action, Config)
		if not kind or kind == "Parry" or os_.stopped then
			continue
		end
		local key = `{os_.seq}:{os_.action}:{os_.start}`
		if info.judged[model] == key then
			continue
		end
		local phase = Rules.phaseOf(os_, t, Config)
		local oRoot = model:FindFirstChild("HumanoidRootPart")
		if phase ~= "Windup" or not oRoot or not oRoot:IsA("BasePart") then
			continue
		end
		local offset = root.Position - oRoot.Position
		if offset.Magnitude > MAX_REACH + 1.5 then
			continue
		end
		info.judged[model] = key
		local cfg = Config.Actions[os_.action :: string]
		local releaseAt = os_.start + cfg.windup
		local roll = rng:NextNumber()
		local jitter = (rng:NextNumber() * 2 - 1) * D.ReactJitter
		if roll < D.ParryChance then
			table.insert(info.plans, { at = releaseAt - 0.1 + jitter, input = "Parry" })
		elseif roll < D.ParryChance + D.ChamberChance and not info.rules.action then
			table.insert(info.plans, { at = releaseAt - 0.05 + jitter, input = os_.action :: string })
		end
	end
end

local function think(dummy: Model, info: Info, root: BasePart, t: number, dt: number)
	local s = info.rules
	local foe, foeRoot = nearestFoe(dummy, root)
	if foeRoot and dummy:GetAttribute("FaceTarget") then
		face(dummy, root, foeRoot.Position, dt)
	end
	if dummy:GetAttribute("AutoDefend") then
		defend(dummy, info, root, t)
	end
	-- carry out plans that are due (oldest first)
	table.sort(info.plans, function(a, b)
		return a.at < b.at
	end)
	while info.plans[1] and info.plans[1].at <= t do
		local plan = table.remove(info.plans, 1) :: Plan
		if t - plan.at < 0.25 then
			act(dummy, info, plan.input, t)
		end
	end
	if dummy:GetAttribute("AutoAttack") and not s.action and t >= info.nextAttack then
		local range = D.AttackInterval
		info.nextAttack = t + range[1] + rng:NextNumber() * (range[2] - range[1])
		if foe and dummy:GetAttribute("FaceTarget") and ((foeRoot :: BasePart).Position - root.Position).Magnitude > MAX_REACH + 4 then
			return -- nobody close enough to swing at
		end
		local action = DebugBus.dummyAction(dummy) or randomAttack()
		act(dummy, info, action, t)
		if s.action ~= action then
			return
		end
		local cfg = Config.Actions[action]
		local windupLeft = s.start + cfg.windup - t
		local roll = rng:NextNumber()
		if roll < D.FeintChance then
			table.insert(info.plans, { at = t + windupLeft * (0.3 + 0.4 * rng:NextNumber()), input = "Feint" })
		elseif roll < D.FeintChance + D.MorphChance then
			local other = if cfg.kind == "Stab" then pick(STRIKES) else "Stab"
			table.insert(info.plans, { at = t + windupLeft * (0.2 + 0.3 * rng:NextNumber()), input = other })
		elseif roll < D.FeintChance + D.MorphChance + D.ComboChance then
			table.insert(info.plans, { at = t + windupLeft + cfg.release * 0.5, input = randomAttack() })
		end
	end
end

local function sweepDummy(dummy: Model, info: Info, root: BasePart, t: number)
	local s = info.rules
	local action = s.action
	if not action then
		info.sweepKey = ""
		return
	end
	if not info.sweep then
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = { dummy }
		info.sweep = Sweep.new(params, BLADE_BASE, BLADE_TIP, Config.BladeSamples)
	end
	local el = t - s.start
	local key = `{s.seq}:{action}:{s.start}`
	if key ~= info.sweepKey then
		info.sweepKey = key
		info.sweep:reset()
		info.lastT = el
	end
	local cfg = Config.Actions[action]
	local r0, r1 = cfg.windup, cfg.windup + cfg.release
	local results = {}
	if cfg.kind ~= "Parry" and not s.stopped and el > r0 and info.lastT < r1 then
		local eye = SwingMath.eyeFromRoot(root.CFrame, 0)
		local t0, t1 = math.max(info.lastT, r0), math.min(el, r1 - 1e-6)
		local steps = math.clamp(math.ceil((t1 - t0) * Config.SubstepHz), 1, Config.MaxSubsteps)
		for i = (info.lastT < r0 and 0 or 1), steps do
			local pose = SwingMath.poseAt(action, t0 + (t1 - t0) * (i / steps))
			info.sweep:step(eye * pose, results)
		end
	end
	info.lastT = el
	for _, result in results do
		local target = Sweep.findCombatant(result.Instance)
		if target and target ~= dummy and not info.hit[target] and result.Instance:IsA("BasePart") then
			applyHit(dummy, target, result.Instance, nil)
			if s.stopped then
				break
			end
		end
	end
end

RunService.Heartbeat:Connect(function(dt)
	local t = now()
	for _, model in CollectionService:GetTagged("Combatant") do
		if not model:IsA("Model") or not alive(model) then
			continue
		end
		local info = infoOf(model)
		local s = info.rules
		Rules.tick(s, t, Config)
		local root = model:FindFirstChild("HumanoidRootPart") :: BasePart?
		if model:GetAttribute("IsDummy") then
			if root then
				think(model, info, root, t, dt)
				sweepDummy(model, info, root, t)
			end
		elseif root then
			-- yaw travelled since the current attack began, for the turn check
			local kind = Rules.kindOf(s.action, Config)
			if kind and kind ~= "Parry" then
				local yaw = yawOf(root.CFrame)
				if info.turnSeq ~= s.seq then
					info.turnSeq, info.turnFrom, info.turn = s.seq, s.began, 0
				elseif info.yaw then
					info.turn += math.deg(math.abs((yaw - info.yaw + math.pi) % (2 * math.pi) - math.pi))
				end
				info.yaw = yaw
			else
				info.yaw = nil
			end
		end
		publish(model, info)
	end
end)
