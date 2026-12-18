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
-- itself with the same maths and drives them with a small AI. Two dummies can
-- also duel each other (see "Bot duels" below).

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Blades = ReplicatedStorage:WaitForChild("Blades")
local Config = require(Blades.Config)
local SwingMath = require(Blades.SwingMath)
local Sweep = require(Blades.Sweep)
local Weapons = require(Blades.Weapons)
local Rules = require(Blades.CombatRules)
local BotBrain = require(Blades.BotBrain)
local ManipControl = require(Blades:WaitForChild("ManipControl"))
local BattleTactics = require(Blades.BattleTactics)
local Footwork = require(Blades:WaitForChild("Footwork"))
local DebugBus = require(Blades:WaitForChild("DebugBus")) -- no-op hooks unless BladesDebugServer is on
local Dismember = require(script.Parent:WaitForChild("BladesDismember"))
local Armor = require(script.Parent:WaitForChild("BladesArmor"))
local Ragdoll = require(script.Parent:WaitForChild("BladesRagdoll"))
local WeaponDrop = require(script.Parent:WaitForChild("BladesWeaponDrop"))
local Remotes = Blades:WaitForChild("Remotes")
local ActionRemote = Remotes.Action :: RemoteEvent
local HitRemote = Remotes.Hit :: RemoteEvent
local FeedbackRemote = Remotes.Feedback :: RemoteEvent
local LookRemote = Remotes.Look :: UnreliableRemoteEvent
-- team battle requests (Config.Battle); made here if setup.luau has not been rerun
local BattleRemote: RemoteEvent = (function(): RemoteEvent
	local r = Remotes:FindFirstChild("Battle")
	if r and r:IsA("RemoteEvent") then
		return r
	end
	local made = Instance.new("RemoteEvent")
	made.Name = "Battle"
	made.Parent = Remotes
	return made
end)()
local BATTLE = Config.Battle

-- Weapons differ (Config.Weapons): every fighter's Info carries its weapon,
-- that weapon's parameters (P) and where it hits (geom), and the rules are
-- always handed the parameters of the fighter they act for.

local CLAIMS = { Start = true, Queued = true, Combo = true, Morph = true, Feint = true, FeintParry = true }

type Plan = { at: number, input: string }
-- a duelling bot's plan: a defence against attack `key`, a riposte, or a
-- follow-up (feint / morph / combo) on its own attack `seq`
-- (a "Punish" is retried until `until_` while the bot is not yet free to attack)
-- (a "Follow" feint may carry then_: the attack to throw when its lockout ends)
-- (a guard carries hit: the blow it was timed on, so a new read can move it)
type DuelPlan = { at: number, input: string, kind: string, key: string?, seq: number?, until_: number?, then_: string?, hit: number? }
-- the opponent's swing it is reading (BotBrain "Reading a swing on its way"):
-- whether it reads their turn and its roll to step out (once a swing), what
-- it is doing about it (nil: nothing yet, "Evade" stepping out, "Guard"),
-- their turn off facing it and how fast it is going, and its reads so far
type Threat = {
	key: string,
	read: boolean,
	roll: number,
	mode: string?,
	yaw: number?,
	pitch: number?,
	yawRate: number,
	pitchRate: number,
	reads: { BotBrain.Read },
	ends: number, -- when its release is over
}
type Bot = {
	base: BotBrain.Traits, -- personality from the dummy's name
	traits: BotBrain.Traits, -- this round's mood of it
	rng: Random,
	opp: Model,
	original: CFrame, -- pivot before the duel, restored after it
	spot: CFrame, -- root CFrame at the start of every round
	plans: { DuelPlan },
	watchKey: string?, -- the opponent's attack being watched...
	watchAt: number, -- ...since when...
	watchReact: number, -- ...and how long this bot takes to notice it
	judgedKey: string?,
	threat: Threat?,
	nextAttack: number,
	idleFrom: number?,
	regen: boolean, -- backing off to regenerate stamina
	parryAt: number, -- last successful parry already answered
	stoppedSeq: number, -- last own swing seen parried / chambered
	chainSeq: number, -- last chained swing a combo follow-up was decided for
	memory: BotBrain.Memory, -- which of its attacks have been landing in this duel
	openKey: string?, -- the opponent's opening last judged (once each)
	pressUntil: number, -- closing in to punish an opening
	mind: BotBrain.Mind, -- intent, set-ups and what it has learned of the opponent
	event: string?, -- what just happened to it (hurt / landed / stuffed / blocked), for its next intent
	feintAt: number?, -- its last feint, until the opponent's answer is known
	forced: string?, -- the attack to throw as soon as it can (after a feint)
	guard: { key: string?, began: number, checkAt: number }?, -- its last guard, until judged
	baitAt: number, -- the Bait intent it has already shown its fake in
	guardUntil: number, -- when its last guard's window closed (or will)
	manip: string?, -- "Accel" / "Drag": how it is turning its current attack `manipSeq`
	manipSeq: number,
	manipAction: string?, -- the attack it was rolled for (a Morph keeps the seq, not the attack)
	manipState: ManipControl.State, -- where its drag is (holding or sweeping back)
	manipLog: any?, -- what it planned for that swing, for the debug log (DebugBus.botManip)
	oppParts: { model: Model, at: number, list: { BasePart } }?, -- what its blade can hit of the opponent
	ownParts: { at: number, list: { BasePart } }?, -- what their blade can hit of it (a read's target)
	pitch: number, -- its look pitch (LookPitch attribute), eased; only manipulation moves it
	sentPitch: number,
	rangeNow: number, -- eased fighting distance...
	circleNow: number, -- ...and circling speed
	backoffUntil: number, -- stepping out after being parried
	dodgeUntil: number, -- stepping out of reach of a swing it saw coming
	evadeUntil: number, -- stepping out so a swing passes short...
	evadeRange: number, -- ...to this far off
	whiffSeq: number, -- last own swing seen miss (judged once each)
	footwork: Footwork.State, -- how it closes for each attack and circles while blades are out...
	fw: Footwork.Out?, -- ...and what that asked for last frame (a duel's only; nil in a battle)
	oppYaw: number?, -- their heading last frame...
	oppTurn: number, -- ...and how fast it is turning (deg/s, + to their left), eased
	aimPhase: number,
	circleSign: number,
	circleFlipAt: number,
	walkSmooth: number, -- eased walk speed scale (CombatRules.moveStep)
	vel: Vector3, -- eased walk velocity, before the lunge (BotBrain.accelerate)
	oppSeen: Vector3, -- the opponent's velocity as it reads their footwork (BotBrain.trackVelocity)...
	oppLast: Vector3?, -- ...from where they were last step
	sentVel: Vector3, -- MoveVelocity last written...
	sentAt: number, -- ...and when
	stats: { [string]: number },
}
type Info = {
	rules: Rules.State,
	hit: { [Model]: boolean }, -- targets struck by the current swing
	hitSeq: number,
	weapon: string, -- what it carries (Weapons.of)...
	P: any, -- ...that weapon's parameters (Config.forWeapon)...
	geom: Weapons.Geometry, -- ...and where it hits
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
	bot: Bot?, -- set while duelling another dummy
}

local infos: { [Model]: Info } = {}

local function now(): number
	return workspace:GetServerTimeNow()
end

local function infoOf(model: Model): Info
	local info = infos[model]
	if not info then
		local weapon = Weapons.of(model)
		info = {
			weapon = weapon,
			P = Config.forWeapon(weapon),
			geom = Weapons.geometry(weapon),
			rules = Rules.new(now(), Config.forWeapon(weapon)),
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
			bot = nil,
		}
		infos[model] = info
		-- a new weapon: its parameters and reach, and a fresh combat state
		model:GetAttributeChangedSignal(Weapons.Attribute):Connect(function()
			local i = infos[model]
			if i and i.weapon ~= Weapons.of(model) then
				i.weapon = Weapons.of(model)
				i.P = Config.forWeapon(i.weapon)
				i.geom = Weapons.geometry(i.weapon)
				i.sweep = nil
				i.rules = Rules.new(now(), i.P)
				i.plans = {}
			end
		end)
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
	setIfChanged(model, pub, "BladeSeq", s.seq) -- before the action: a client compares both with its own
	setIfChanged(model, pub, "BladeAction", s.action or "")
	setIfChanged(model, pub, "BladeStart", s.start)
	setIfChanged(model, pub, "BladeStamina", s.stamina)
	setIfChanged(model, pub, "BladeStaminaAt", s.staminaAt)
	setIfChanged(model, pub, "BladeRegenAt", s.regenAt)
	setIfChanged(model, pub, "BladeDisarmedUntil", s.disarmedUntil)
	-- the named combo the current attack finishes ("" when none), for tells
	local finisher = Rules.finisher(s, info.P)
	setIfChanged(model, pub, "BladeFinisher", if finisher then finisher.name else "")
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

-- Told about every settled hit ("Parried", "Chambered", "Hit", "Kill");
-- set by the bot duel code further down.
local duelNote: (attacker: Model, target: Model, kind: string, flag: boolean) -> () = function() end

-- Applies one hit after all checks that do not depend on who detected it.
-- Returns true when the blow landed (was not parried, chambered or refused).
local function applyHit(attacker: Model, target: Model, part: BasePart, player: Player?): any
	local info = infoOf(attacker)
	local s = info.rules
	if Ragdoll.isDown(target) then
		return -- a body on the ground: the blade passes through, a plain miss
	end
	local team = attacker:GetAttribute("BattleTeam")
	if team ~= nil and team == target:GetAttribute("BattleTeam") then
		return -- a teammate: the blade passes through (no friendly fire in a battle)
	end
	WeaponDrop.note(target) -- the pose its weapon is drawn in, should this blow drop it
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
	Rules.tick(tinfo.rules, t, tinfo.P)
	-- parry aim: where the attacker's blade is now, seen from the defender's eye
	local sword = eyeOf(attacker, aRoot) * SwingMath.poseAt(s.action :: string, t - s.start, info.weapon)
	local threat = sword.Position + sword.LookVector * info.geom.threat + sword.UpVector * info.geom.edge
	local eye = eyeOf(target, tRoot)
	local covered = Rules.parryCovers(eye.LookVector, eye.Position, aRoot.Position, threat, tinfo.P)
	local cfg = info.P.Actions[s.action :: string]
	local outcome = Rules.resolveHit(s, tinfo.rules, t, covered, info.P, tinfo.P)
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
		duelNote(attacker, target, outcome.kind, outcome.disarmed)
		return
	end

	-- the root part overlaps the torso; which one a ray reports is arbitrary
	local zone = part.Name == "HumanoidRootPart" and "Torso" or part.Name
	local mult = Config.ZoneMultiplier[zone] or Config.LimbMultiplier
	-- the target's armour takes its share (Config.Armor), so it can save a life and a limb
	mult *= Rules.armorDamage(target:GetAttribute("Armor"), cfg.kind, info.P)
	-- an empowered combo finisher (Config.Combos) hits harder
	mult *= Rules.finisherDamage(s, info.P)
	local damage = math.floor(cfg.damage * mult + 0.5)
	damage = DebugBus.hitDamage(attacker, target, damage) or damage -- god mode (debug menu); nil in play
	local lethal = damage >= hum.Health
	if lethal then
		-- a killing cut takes the limb it landed on (before death breaks the rig)
		local aRoot = attacker:FindFirstChild("HumanoidRootPart")
		local from = if aRoot and aRoot:IsA("BasePart") then aRoot.Position else nil
		Dismember.sever(target, zone, cfg.kind, from, Config)
	end
	if target:GetAttribute("IsDummy") and lethal then
		-- a dummy does not die: it drops as a ragdoll, idle and out of the
		-- fight, and stands up whole after Config.Ragdoll.DownTime (a duel
		-- holds it down until the round resets it: duelNote, resetBot)
		tinfo.rules = Rules.new(t, tinfo.P)
		tinfo.plans = {}
		tinfo.nextAttack = t + Config.Ragdoll.DownTime + 1
		publish(target, tinfo)
		Ragdoll.down(target, aRoot.Position, Config, Config.Ragdoll.DownTime)
		FeedbackRemote:FireAllClients("Kill", attacker, target, damage, part.Position)
		duelNote(attacker, target, "Kill", outcome.flinched)
	else
		hum:TakeDamage(damage)
		if hum.Health <= 0 then
			Ragdoll.down(target, aRoot.Position, Config) -- lies there until the respawn
		end
		FeedbackRemote:FireAllClients(if lethal then "Kill" else "Hit", attacker, target, damage, part.Position)
		duelNote(attacker, target, if lethal then "Kill" else "Hit", outcome.flinched)
	end
	if outcome.flinched then
		FeedbackRemote:FireAllClients("Flinched", attacker, target, 0, part.Position)
	end
	if outcome.finisher then
		-- ("Finisher", attacker, target, damage, position, combo name)
		FeedbackRemote:FireAllClients("Finisher", attacker, target, damage, part.Position, outcome.finisher)
	end
	if outcome.wrongGuard then
		-- the parry was in time and aimed, but held on the wrong side
		local defender = Players:GetPlayerFromCharacter(target)
		if defender then
			FeedbackRemote:FireClient(defender, "WrongGuard", attacker, target, 0, part.Position)
		end
	end
	return true
end

ActionRemote.OnServerEvent:Connect(function(player, seq, input, pitch, claim)
	if typeof(seq) ~= "number" or seq ~= seq or typeof(input) ~= "string" then
		return
	end
	if input ~= "Feint" and not Config.Actions[input] then
		return
	end
	if not Rules.inputAllowed(input, Config) then
		return -- the undirected parry is not a player's while guards are directional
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
	local result = Rules.input(s, input, now(), seq, info.P, claim, true)
	if result.kind == "Ignored" then
		print(`[Blades] {player.Name}: {input} ({claim or "?"}) ignored: {result.reason}`)
		-- let the client fall back to what the server has; it drops whatever
		-- it had waiting to start when it does, so the same is dropped here
		Rules.dropPending(s)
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
	Rules.tick(s, t, info.P)
	publish(character :: Model, info)
	local cfg = s.action and info.P.Actions[s.action]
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
	if offset.Magnitude > info.geom.reach + v.RangeTolerance then
		return reject(player, string.format("out of range (%.1f studs)", offset.Magnitude))
	end
	local flat = offset * Vector3.new(1, 0, 1)
	if flat.Magnitude > 1.5 and root.CFrame.LookVector:Dot(flat.Unit) < -0.25 then
		return reject(player, "target behind attacker")
	end
	-- the camera turn cap, seen through the character's facing
	if info.turnSeq == seq then
		local limit = Rules.maxTurn(cfg.kind, t - info.turnFrom, info.P)
		if info.turn > limit then
			return reject(player, string.format("turned %.0f deg in %.2f s", info.turn, t - info.turnFrom))
		end
	end
	if applyHit(character :: Model, target, part, player) then
		-- the blow landed: the player's own swing freezes for the hit-stop on
		-- their screen, so this copy of it waits the same (or it would run
		-- ahead by that much per hit, and a long combo would be turned down)
		Rules.delay(s, info.P.HitStop * 0.96)
		publish(character :: Model, info)
	end
end)

-- Combat movement: a player's WalkSpeed follows CombatRules.moveStep. Their
-- own client predicts the same every frame (it owns the character's physics,
-- so its value is the one felt); this is the authority and the fallback.
local walkSmooth: { [Model]: number } = {}
local function stepWalk(model: Model, info: Info, root: BasePart, t: number, dt: number)
	local hum = model:FindFirstChildOfClass("Humanoid")
	if not hum then
		return
	end
	local v = root.AssemblyLinearVelocity * Vector3.new(1, 0, 1)
	local look = root.CFrame.LookVector * Vector3.new(1, 0, 1)
	local forward = if v.Magnitude > 0.5 and look.Magnitude > 1e-3 then look.Unit:Dot(v.Unit) else nil
	local mult, eased = Rules.moveStep(walkSmooth[model] or 1, info.rules, t, dt, info.P, forward, model:GetAttribute("Armor"))
	walkSmooth[model] = eased
	local speed = math.floor(Config.Movement.WalkSpeed * mult * 10 + 0.5) / 10
	if math.abs(hum.WalkSpeed - speed) >= 0.1 then
		hum.WalkSpeed = speed
	end
end

local function onCharacter(character: Model)
	-- a player keeps the weapon they chose across respawns (Player attribute)
	local owner = Players:GetPlayerFromCharacter(character)
	local chosen = owner and owner:GetAttribute(Weapons.Attribute)
	if chosen ~= nil then
		character:SetAttribute(Weapons.Attribute, Weapons.resolve(chosen))
	end
	CollectionService:AddTag(character, "Combatant")
	infos[character] = nil
	local info = infoOf(character)
	character:SetAttribute("LookPitch", 0)
	publish(character, info)
	local hum = character:WaitForChild("Humanoid", 10)
	if hum and hum:IsA("Humanoid") then
		-- only a real jump costs stamina (never spawning or landing)
		hum.StateChanged:Connect(function(old, new)
			if infos[character] == info and Rules.onMoveState(info.rules, old.Name, new.Name, now(), info.P) then
				publish(character, info)
			end
		end)
		-- any death drops the body as a ragdoll (a blade kill already did,
		-- with its push); the respawn takes it away
		hum.BreakJointsOnDeath = false
		hum.Died:Connect(function()
			Ragdoll.down(character, nil, Config)
		end)
	end
	character.Destroying:Connect(function()
		infos[character] = nil
		walkSmooth[character] = nil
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

-- A clean copy of the training dummy battle bots are cloned from, taken
-- before anything dresses or moves it.
local battleTemplate: Model? = nil
do
	local ground = workspace:FindFirstChild("TrainingGround")
	local dummies = ground and ground:FindFirstChild("Dummies")
	local source = dummies and dummies:FindFirstChild(BATTLE.Template)
	if source and source:IsA("Model") then
		local ok, copy = pcall(function()
			return source:Clone()
		end)
		battleTemplate = if ok then copy else nil
	end
end

-- Armour pieces follow every combatant's Armor attribute (dummies may start
-- with one; the debug menu equips players and dummies through BladesArmor).
Armor.start()
-- the in-game menu's requests: weapon, armour and saved options
require(script.Parent:WaitForChild("BladesLoadout")).start()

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

local function act(dummy: Model, info: Info, input: string, t: number): Rules.Result
	local s = info.rules
	local seq = if input == "Feint" or Rules.classify(s, input, t, info.P) == "Morph" then s.seq else s.seq + 1
	local result = Rules.input(s, input, t, seq, info.P)
	publish(dummy, info)
	return result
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
		local kind = Rules.kindOf(os_.action, other.P)
		if not kind or kind == "Parry" or os_.stopped then
			continue
		end
		local key = `{os_.seq}:{os_.action}:{os_.start}`
		if info.judged[model] == key then
			continue
		end
		local phase = Rules.phaseOf(os_, t, other.P)
		local oRoot = model:FindFirstChild("HumanoidRootPart")
		if phase ~= "Windup" or not oRoot or not oRoot:IsA("BasePart") then
			continue
		end
		local offset = root.Position - oRoot.Position
		if offset.Magnitude > other.geom.reach + 1.5 then
			continue
		end
		info.judged[model] = key
		local cfg = other.P.Actions[os_.action :: string]
		local releaseAt = os_.start + cfg.windup
		local roll = rng:NextNumber()
		local jitter = (rng:NextNumber() * 2 - 1) * D.ReactJitter
		if roll < D.ParryChance then
			-- centred on the expected hit: the block window is short
			local hitAt = BotBrain.hitEta(os_.action :: string, releaseAt, other.P)
			local guard = BotBrain.chooseGuard(os_.action :: string, rng :: any, info.P)
			table.insert(info.plans, { at = hitAt - BotBrain.parryLead(info.P) + jitter, input = guard })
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
		if foe and dummy:GetAttribute("FaceTarget") and ((foeRoot :: BasePart).Position - root.Position).Magnitude > info.geom.reach + 4 then
			return -- nobody close enough to swing at
		end
		local action = DebugBus.dummyAction(dummy) or randomAttack()
		act(dummy, info, action, t)
		if s.action ~= action then
			return
		end
		local cfg = info.P.Actions[action]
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
		params.FilterDescendantsInstances = { dummy, Dismember.folder() } -- severed limbs never stop a blade
		info.sweep = Sweep.new(params, info.geom.base, info.geom.tip, Config.BladeSamples, info.geom.edge, info.geom.span, info.geom.tipSpan)
	end
	local el = t - s.start
	local key = `{s.seq}:{action}:{s.start}`
	if key ~= info.sweepKey then
		info.sweepKey = key
		info.sweep:reset()
		info.lastT = el
		-- a battle bot's blade passes through its teammates (they do not stop it short of a foe)
		local team = dummy:GetAttribute("BattleTeam")
		if team ~= nil then
			local skip: { Instance } = { dummy, Dismember.folder() }
			for _, other in CollectionService:GetTagged("Combatant") do
				if other ~= dummy and other:GetAttribute("BattleTeam") == team then
					table.insert(skip, other)
				end
			end
			info.sweep.params.FilterDescendantsInstances = skip
		end
	end
	local cfg = info.P.Actions[action]
	local r0, r1 = cfg.windup, cfg.windup + cfg.release
	local results = {}
	if cfg.kind ~= "Parry" and not s.stopped and el > r0 and info.lastT < r1 then
		-- a bot looks level unless it is turning a swing (LookPitch, as players')
		local pitch = dummy:GetAttribute("LookPitch")
		local eye = SwingMath.eyeFromRoot(root.CFrame, if typeof(pitch) == "number" then pitch else 0)
		local t0, t1 = math.max(info.lastT, r0), math.min(el, r1 - 1e-6)
		local steps = math.clamp(math.ceil((t1 - t0) * Config.SubstepHz), 1, Config.MaxSubsteps)
		for i = (info.lastT < r0 and 0 or 1), steps do
			local pose = SwingMath.poseAt(action, t0 + (t1 - t0) * (i / steps), info.weapon)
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

-- Bot duels ------------------------------------------------------------------------
-- Two dummies whose BotOpponent attributes name each other fight with the full
-- rule set: BotBrain decides, the inputs go through CombatRules exactly as a
-- player's do, sweepDummy finds the hits and applyHit settles them. While
-- duelling, a bot ignores players and its AutoAttack / AutoDefend / FaceTarget
-- attributes; players can still hit it and be hit by it.
-- Contract (the debug menu builds on it):
--   dummy attribute BotOpponent       the other dummy's Name; "" or nil = none
--   TrainingGround attr BotDuelScore  "Dummy2 3 : 1 Dummy3", reset on start
--   ServerScriptService.BladesBotControl (BindableFunction):
--     Invoke("Start", nameA, nameB) / Invoke("Stop") / Invoke("Status"), each
--     returning the status { running, a, b, score } (+ scoreA, scoreB,
--     rounds, elapsed, stats while running; error when a command failed)
--   dummy attribute MoveVelocity      Vector3 studs/s, world space, Y = 0: the
--     horizontal motion the bot code actually applied (after the separation /
--     arena clamps and refused steps). Written when it changes by more than
--     BotBrain.SendSpeed or SendAngle, at most every SendInterval; an exact
--     zero is written at once on stopping, on a teleport and when the duel
--     ends. nil on a dummy that never duelled (treat as zero).
--   dummy attribute MoveTeleport      server time (GetServerTimeNow) of the
--     last teleport (round reset, duel start / end); MoveVelocity is zero then
-- Movement is kinematic: roots stay anchored and are slid along the terrain
-- every Heartbeat (their velocity reads zero, hence MoveVelocity). The walk
-- velocity eases toward the steer (BotBrain.accelerate) and a Heartbeat hitch
-- moves and turns a bot at most BotBrain.MaxStepDt.
-- Only one duel runs at a time; a new pair replaces the old one.
-- A bot can also duel a player: Invoke("Challenge", dummyName, player). Then
-- only side a is a bot (b is the player's character, followed across
-- respawns); the player is never moved or driven. The arena is centred on
-- the player, a round ends when either dies (the player really dies and
-- respawns; the bot waits), the bot starts each round StartGap in front of
-- the player, and the player is healed for it. BotOpponent is not used.

type Duel = {
	a: Model,
	b: Model,
	scoreA: number,
	scoreB: number,
	phase: string, -- "Fight" or "Pause" (after a kill)
	resumeAt: number,
	roundStart: number,
	startedAt: number,
	center: Vector3,
	rounds: { number }, -- length of each finished round, seconds
	player: Player?, -- set when side b is a player (b is then their character)
	level: string?, -- Config.Dummy.Levels entry side a fights at (nil: its plain personality)
	levelB: string?, -- the same for side b, when it is a bot
}

-- Config.Ragdoll.DuelPause: seconds from a kill to the next round (the loser
-- lies down for it); read where it is used, as the debug tuner may change it
local duel: Duel? = nil
-- the team battle (see "Team battle" below)
local battle: Battle? = nil
local stopBattle: () -> ()

local groundParams = RaycastParams.new()
groundParams.FilterType = Enum.RaycastFilterType.Include
groundParams.FilterDescendantsInstances = { workspace.Terrain }

-- Terrain height under (x, z), searched from a little above `near`.
local function groundY(x: number, z: number, near: number): number?
	local hit = workspace:Raycast(Vector3.new(x, near + 6, z), Vector3.new(0, -16, 0), groundParams)
	return hit and hit.Position.Y or nil
end

local function setScore(text: string)
	local ground = workspace:FindFirstChild("TrainingGround")
	if ground then
		ground:SetAttribute("BotDuelScore", text)
	end
end

local function newStats(): { [string]: number }
	return {
		attacks = 0,
		hits = 0,
		kills = 0,
		parries = 0,
		chambers = 0,
		punishes = 0,
		dodges = 0,
		evades = 0, -- stepped out of a swing to make it miss...
		evadeFails = 0, -- ...and had to guard after all (they chased)
		whiffed = 0, -- swings of theirs that passed short of it
		feints = 0,
		morphs = 0,
		combos = 0,
		ripostes = 0,
		parryTries = 0,
		chamberTries = 0,
		flinched = 0,
		disarmed = 0,
		staminaLows = 0,
		baited = 0,
		bites = 0,
		accels = 0,
		drags = 0,
		dragged = 0,
		rushed = 0,
		minStamina = Config.Stamina.Max,
	}
end

-- The opponent's attack as the bot can see it: a key per swing (a morph or a
-- combo is a new key), nil when nothing is coming.
local function attackKey(s: Rules.State, t: number, P: any): string?
	local kind = Rules.kindOf(s.action, P)
	if not kind or kind == "Parry" or s.stopped then
		return nil
	end
	local phase = Rules.phaseOf(s, t, P)
	if phase ~= "Windup" and phase ~= "Release" then
		return nil
	end
	return `{s.seq}:{s.action}:{s.start}`
end

local function placeRoot(model: Model, root: BasePart, cf: CFrame)
	model:PivotTo(cf * root.CFrame:ToObjectSpace(model:GetPivot()))
end

-- The opponent cannot defend for a moment: a key for that opening (nil when
-- there is none). A guard that has caught nothing holds its fighter to the
-- end of its recovery; a swing that missed cannot be followed by a parry
-- until its recovery ends (unless it chains); a disarmed fighter has nothing.
local function openingKey(s: Rules.State, t: number, P: any): string?
	if t < s.disarmedUntil then
		return `D{s.disarmedUntil}`
	end
	local kind = Rules.kindOf(s.action, P)
	if not kind then
		return nil
	end
	if kind == "Parry" then
		return if s.parrySuccessAt < s.began then `P{s.seq}:{s.began}` else nil
	end
	if Rules.phaseOf(s, t, P) == "Recovery" and not s.stopped and not s.hitAny and not s.combo then
		return `M{s.seq}`
	end
	return nil
end

-- A teleport: no velocity, and a timestamp so clients do not smooth across it.
local function markTeleport(model: Model, t: number)
	model:SetAttribute("MoveVelocity", Vector3.zero)
	model:SetAttribute("MoveTeleport", t)
end

-- MoveVelocity for the motion just applied, when worth an update.
local function sendMove(model: Model, bot: Bot, v: Vector3, t: number)
	if BotBrain.shouldSend(bot.sentVel, v, t - bot.sentAt) then
		bot.sentVel, bot.sentAt = v, t
		model:SetAttribute("MoveVelocity", v)
	end
end

local function heal(model: Model)
	local hum = model:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.Health = hum.MaxHealth
	end
end

-- Fresh combat state (full stamina, idle) and no pending plans.
local function clearCombat(model: Model, info: Info, t: number)
	info.rules = Rules.new(t, info.P)
	info.plans = {}
	info.judged = {}
	info.hit = {}
	info.sweepKey = ""
	heal(model)
	publish(model, info)
end

-- Back to the round's start spot with full health and stamina.
local function resetBot(model: Model, info: Info, t: number)
	local bot = info.bot :: Bot
	Ragdoll.up(model) -- a round's loser stands up whole here, then is placed
	local root = model:FindFirstChild("HumanoidRootPart") :: BasePart?
	if root then
		placeRoot(model, root, bot.spot)
	end
	markTeleport(model, t)
	bot.vel, bot.sentVel, bot.sentAt = Vector3.zero, Vector3.zero, t
	bot.oppSeen, bot.oppLast = Vector3.zero, nil
	clearCombat(model, info, t)
	bot.traits = BotBrain.vary(bot.base, bot.rng :: any, 0.2)
	bot.plans = {}
	bot.watchKey, bot.judgedKey, bot.threat = nil, nil, nil
	bot.nextAttack = t + 0.5 + bot.rng:NextNumber() * 0.8
	bot.idleFrom = t
	bot.regen = false
	bot.parryAt = info.rules.parrySuccessAt
	bot.stoppedSeq = -1
	bot.chainSeq = -1
	bot.openKey = nil
	bot.pressUntil = 0
	bot.event, bot.feintAt, bot.forced, bot.guard = nil, nil, nil, nil
	bot.mind.script = {}
	bot.mind.until_ = t -- choose afresh
	bot.rangeNow, bot.circleNow = bot.traits.range, 0
	bot.manip, bot.pitch, bot.sentPitch = nil, 0, 0
	model:SetAttribute("LookPitch", 0)
	bot.backoffUntil = 0
	bot.dodgeUntil = 0
	bot.evadeUntil = 0
	bot.fw, bot.oppYaw, bot.oppTurn = nil, nil, 0
	bot.walkSmooth = 1
end

local function findDummy(name: any): Model?
	if typeof(name) ~= "string" or name == "" then
		return nil
	end
	for _, model in CollectionService:GetTagged("Combatant") do
		if model:IsA("Model") and model.Name == name and model:GetAttribute("IsDummy") then
			return model
		end
	end
	return nil
end

local function opponentOf(model: Model): Model?
	local other = findDummy(model:GetAttribute("BotOpponent"))
	return if other ~= model then other else nil
end

-- Where a bot starts a round against a player: StartGap from them, on the
-- side it already stands if that is near, else straight ahead of them.
local function spotByPlayer(playerRoot: BasePart, from: Vector3): CFrame
	local p = playerRoot.Position
	local dir = (from - p) * Vector3.new(1, 0, 1)
	if dir.Magnitude < 0.5 or dir.Magnitude > 30 then
		dir = playerRoot.CFrame.LookVector * Vector3.new(1, 0, 1)
	end
	dir = if dir.Magnitude > 1e-3 then dir.Unit else Vector3.new(0, 0, -1)
	local q = p + dir * BotBrain.StartGap
	local y = groundY(q.X, q.Z, p.Y) or (p.Y - BotBrain.RootHeight)
	return CFrame.new(q.X, y + BotBrain.RootHeight, q.Z) * CFrame.Angles(0, BotBrain.yawToward(q, p), 0)
end

-- A bot's mind and body state, fighting `opp` from `spot`, at a
-- Config.Dummy.Levels difficulty (nil: its plain personality).
local function newBot(model: Model, info: Info, opp: Model, spot: CFrame, level: string?, t: number): Bot
	local traits = BotBrain.skilled(BotBrain.personality(BotBrain.seedOf(model.Name)), level and D.Levels and D.Levels[level])
	-- fight at the weapon's own measure: a longer weapon stands further off
	traits = table.clone(traits)
	traits.range += BotBrain.extraMeasure(info.geom) -- personalities' ranges were set for a 2.94-stud blade
	local rng = Random.new()
	return {
		base = traits,
		traits = traits,
		rng = rng,
		opp = opp,
		original = model:GetPivot(),
		spot = spot,
		plans = {},
		watchKey = nil,
		watchAt = 0,
		watchReact = traits.reaction,
		judgedKey = nil,
		threat = nil,
		nextAttack = 0,
		idleFrom = nil,
		regen = false,
		parryAt = 0,
		stoppedSeq = -1,
		chainSeq = -1,
		memory = {},
		openKey = nil,
		pressUntil = 0,
		mind = BotBrain.newMind(traits.mind or D.Mind, t, traits.parryHabit),
		guardUntil = 0,
		manip = nil,
		manipSeq = -1,
		manipAction = nil,
		manipState = ManipControl.new(),
		pitch = 0,
		sentPitch = 0,
		event = nil,
		feintAt = nil,
		forced = nil,
		guard = nil,
		baitAt = -1,
		rangeNow = traits.range,
		circleNow = 0,
		backoffUntil = 0,
		dodgeUntil = 0,
		evadeUntil = 0,
		evadeRange = 0,
		whiffSeq = -1,
		-- a quick circler leans to cutting in at an angle, a slow one to the long entry
		footwork = Footwork.new(math.clamp((1.5 - traits.circleSpeed) / 0.7, -1, 1)),
		fw = nil,
		oppYaw = nil,
		oppTurn = 0,
		aimPhase = rng:NextNumber() * 2 * math.pi,
		circleSign = traits.circleDir,
		circleFlipAt = t + 2 + rng:NextNumber() * 3,
		walkSmooth = 1,
		vel = Vector3.zero,
		oppSeen = Vector3.zero,
		oppLast = nil,
		sentVel = Vector3.zero,
		sentAt = t,
		stats = newStats(),
	}
end

-- level / levelB: the Config.Dummy.Levels difficulty of side a / side b
-- (nil: the plain personality). levelB means nothing against a player.
local function beginDuel(a: Model, b: Model, player: Player?, level: string?, levelB: string?)
	local ra = a:FindFirstChild("HumanoidRootPart") :: BasePart?
	local rb = b:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not ra or not rb then
		return
	end
	local t = now()
	local center, spotA, spotB = BotBrain.startSpots(ra.Position, rb.Position, BotBrain.StartGap)
	local function spot(p: Vector3, facing: Vector3, near: number): CFrame
		local y = groundY(p.X, p.Z, near) or (near - BotBrain.RootHeight)
		return CFrame.new(p.X, y + BotBrain.RootHeight, p.Z) * CFrame.Angles(0, BotBrain.yawToward(p, facing), 0)
	end
	if player then
		center = rb.Position
	end
	duel = {
		a = a,
		b = b,
		scoreA = 0,
		scoreB = 0,
		phase = "Fight",
		resumeAt = 0,
		roundStart = t,
		startedAt = t,
		center = center,
		rounds = {},
		player = player,
		level = if level and D.Levels and D.Levels[level] then level else nil,
		levelB = if not player and levelB and D.Levels and D.Levels[levelB] then levelB else nil,
	}
	local sides = { { a, b, spotA, spotB, ra, level } }
	if not player then
		table.insert(sides, { b, a, spotB, spotA, rb, levelB })
	end
	for _, side in sides do
		local model, opp, mine, theirs, root, own = side[1], side[2], side[3], side[4], side[5], side[6]
		local info = infoOf(model)
		info.bot = newBot(model, info, opp, if player then spotByPlayer(rb, ra.Position) else spot(mine, theirs, root.Position.Y), own, t)
		resetBot(model, info, t)
	end
	setScore(BotBrain.scoreText(a.Name, 0, 0, b.Name))
end

-- Ends the duel: both go back to where they stood before it, with their own
-- attribute-driven behaviour, and stop pointing at each other.
local function endDuel()
	local d = duel
	if not d then
		return
	end
	duel = nil
	local t = now()
	for _, model in { d.a, d.b } do
		local info = infos[model]
		local bot = info and info.bot
		if info and bot then
			info.bot = nil
			if model.Parent then
				Ragdoll.up(model)
				model:PivotTo(bot.original)
				markTeleport(model, t)
				clearCombat(model, info, t)
			end
		end
	end
	for _, pair in { { d.a, d.b }, { d.b, d.a } } do
		if pair[1].Parent and pair[1]:GetAttribute("BotOpponent") == pair[2].Name then
			pair[1]:SetAttribute("BotOpponent", nil)
		end
	end
end

-- Starts, keeps or ends the duel to match the BotOpponent attributes.
local function reconcile()
	local d = duel
	if d and d.player then
		-- against a player: runs until stopped, the bot goes, or they leave
		if not (d.a.Parent and d.player.Parent and alive(d.a)) then
			endDuel()
			d = nil
		end
	elseif d and not (d.a.Parent and d.b.Parent and opponentOf(d.a) == d.b and opponentOf(d.b) == d.a) then
		endDuel()
		d = nil
	end
	for _, model in CollectionService:GetTagged("Combatant") do
		if model:IsA("Model") and model:GetAttribute("IsDummy") then
			local other = opponentOf(model)
			if other and opponentOf(other) == model and alive(model) and alive(other) then
				if d and (d.a == model or d.b == model) then
					continue -- the running pair
				end
				endDuel()
				beginDuel(model, other)
				return
			end
		end
	end
end

local reconcileQueued = false
local function queueReconcile()
	if not reconcileQueued then
		reconcileQueued = true
		task.defer(function()
			reconcileQueued = false
			reconcile()
		end)
	end
end

local watched: { [Instance]: boolean } = {}
local function watchCombatant(model: Instance)
	if watched[model] or not model:IsA("Model") then
		return
	end
	watched[model] = true
	model:GetAttributeChangedSignal("BotOpponent"):Connect(queueReconcile)
	model.Destroying:Connect(function()
		watched[model] = nil
		queueReconcile()
	end)
end
for _, model in CollectionService:GetTagged("Combatant") do
	watchCombatant(model)
end
CollectionService:GetInstanceAddedSignal("Combatant"):Connect(watchCombatant)
queueReconcile()

-- What a settled hit teaches the bots at either end of it (ab: the
-- attacker's, tb: the target's; either may be nil).
local function botLearn(ainfo: Info?, tinfo: Info?, ab: Bot?, tb: Bot?, kind: string, flag: boolean)
	if kind == "Parried" or kind == "Chambered" then
		if ab then
			ab.event = "stuffed"
			local stuffed = (ainfo :: Info).rules.action
			if stuffed then
				BotBrain.noteStuffed(ab.mind, stuffed) -- stop throwing what they keep stopping
			end
		end
		if tb then
			tb.event = "blocked"
			BotBrain.noteParried(tb.mind)
			tb.stats[if kind == "Parried" then "parries" else "chambers"] += 1
			if flag then
				tb.stats.disarmed += 1
			end
		end
		return
	end
	if ab then
		ab.stats.hits += 1
		local landed = (ainfo :: Info).rules.action
		if landed then
			BotBrain.remember(ab.memory, landed, true) -- learn what gets through
			BotBrain.noteLanded(ab.mind, landed)
		end
		ab.event = "landed"
	end
	if tb then
		tb.event = "hurt"
		-- how the blow got past its guard: after the guard had closed (a drag,
		-- or just a slow swing) or before it was up (an accel, or a late read)
		local since = now() - tb.guardUntil
		if since > 0 and since < 0.35 then
			BotBrain.noteDragged(tb.mind)
			tb.stats.dragged += 1
		elseif not tb.guard then
			for _, plan in tb.plans do
				if plan.kind == "Parry" then
					BotBrain.noteRushed(tb.mind)
					tb.stats.rushed += 1
					break
				end
			end
		end
	end
	if flag and tb then
		tb.stats.flinched += 1
	end
end

duelNote = function(attacker: Model, target: Model, kind: string, flag: boolean)
	local d = duel
	local ainfo, tinfo = infos[attacker], infos[target]
	local ab, tb = ainfo and ainfo.bot, tinfo and tinfo.bot
	-- only the duel pair counts: hits from or on anyone else do not. Against a
	-- player only one side is a bot, so only that side keeps stats.
	local pair = d ~= nil and ((attacker == d.a and target == d.b) or (attacker == d.b and target == d.a))
	if not d or not pair or not (ab or tb) or (not d.player and not (ab and tb)) then
		return
	end
	botLearn(ainfo, tinfo, ab, tb, kind, flag)
	if kind == "Kill" then
		Ragdoll.hold(target) -- the loser stays down until the round resets it (resetBot)
	end
	if kind == "Kill" and d.phase == "Fight" then
		local t = now()
		if ab then
			ab.stats.kills += 1
		end
		if attacker == d.a then
			d.scoreA += 1
		else
			d.scoreB += 1
		end
		setScore(BotBrain.scoreText(d.a.Name, d.scoreA, d.scoreB, d.b.Name))
		table.insert(d.rounds, t - d.roundStart)
		d.phase = "Pause"
		d.resumeAt = t + Config.Ragdoll.DuelPause
		if ab then
			ab.plans = {}
		end
		if tb then
			tb.plans = {}
		end
	end
end

local function hasDefence(bot: Bot): boolean
	for _, plan in bot.plans do
		if plan.kind == "Parry" or plan.kind == "Chamber" then
			return true
		end
	end
	return false
end

-- Their turn off facing this bot (degrees, +left, as ManipControl takes a
-- turn) and their look pitch, and how fast each is going (eased over
-- ReadRateTime): read every frame of their swing.
local ReadRateTime = 0.06
local function trackTurn(threat: Threat, oinfo: Info, opp: Model, oRoot: BasePart, root: BasePart, dt: number)
	local bearing = BotBrain.yawToward(oRoot.Position, root.Position)
	local yaw = math.deg((yawOf(oRoot.CFrame) - bearing + math.pi) % (2 * math.pi) - math.pi)
	local look = if oinfo.bot then oinfo.bot.sentPitch else opp:GetAttribute("LookPitch")
	local pitch = math.deg(if typeof(look) == "number" then look else 0)
	local was, wasPitch = threat.yaw, threat.pitch
	if was and wasPitch and dt > 0 then
		local k = 1 - math.exp(-dt / ReadRateTime)
		threat.yawRate += (((yaw - was + 180) % 360 - 180) / dt - threat.yawRate) * k
		threat.pitchRate += ((pitch - wasPitch) / dt - threat.pitchRate) * k
	end
	threat.yaw, threat.pitch = yaw, pitch
end

-- When their swing would first meet this bot (a time), played forward
-- (ManipControl.landsAt) against the bot's own parts as they stand now (an
-- arm out or a blade raised is met sooner than a body at rest), moved in by
-- what the two will close before the blow (BotBrain.contactDistance): a bot
-- that reads turns plays it on turning as they are turning and, should that
-- pass it by, coming back to face it at once (the soonest a drag can come
-- back); one that does not plays a plain swing. nil: it passes short.
local function readSwing(threat: Threat, os_: Rules.State, OP: any, oinfo: Info, t: number, dist: number, closing: number, lunge: number, rise: number, target: { ManipControl.Box }, partsAt: number): number?
	local action = os_.action :: string
	local cfg = OP.Actions[action]
	local releaseAt = os_.start + cfg.windup
	local cap = Rules.turnCap(os_, t, OP)
	local rate = { Yaw = if cap then cap.X else 360, Pitch = if cap then cap.Y else 360 }
	local q: ManipControl.Query = {
		kind = "Accel",
		action = action,
		weapon = oinfo.weapon,
		cfg = cfg,
		el = t - os_.start,
		yaw = 0,
		pitch = 0,
		distance = BotBrain.contactDistance(dist, closing, BotBrain.hitEta(action, releaseAt, OP) - t, lunge),
		rise = rise,
		turn = { Yaw = BotBrain.ReadTurnMax, Pitch = BotBrain.ReadTurnMax },
		rate = rate,
	}
	if #target > 0 then
		q.target = target
		q.margin = q.distance - partsAt -- (its parts, partsAt off now, where they will be met)
	end
	local home = { 0, 0 }
	local first, after = home, home
	if threat.read and threat.yaw and threat.pitch then
		q.yaw, q.pitch = threat.yaw, threat.pitch
		local left = releaseAt + cfg.release * 0.5 - t
		first = {
			BotBrain.readGoal(q.yaw, math.clamp(threat.yawRate, -rate.Yaw, rate.Yaw), left),
			BotBrain.readGoal(q.pitch, math.clamp(threat.pitchRate, -rate.Pitch, rate.Pitch), left),
		}
		after = first
	end
	-- played ContactSlack nearer, then (a heavy head passes over a body that
	-- close: a battleaxe Left from 3.6 studs) where it will really stand
	local function lands(): number?
		local a = ManipControl.landsAt(q, first, after)
		if not a and first ~= home then
			a = ManipControl.landsAt(q, home, home)
		end
		return a
	end
	local at = lands()
	if not at then
		q.distance = math.max(BotBrain.MinSeparation, q.distance + BotBrain.ContactSlack)
		if q.target then
			q.margin = q.distance - partsAt
		end
		at = lands()
	end
	return if at then releaseAt + at else nil
end

-- Studs from pos along dir (flat, unit) to the arena's edge, less the band
-- where steer already pushes in from it.
local function roomAlong(pos: Vector3, dir: Vector3, center: Vector3, radius: number): number
	local rel = (pos - center) * Vector3.new(1, 0, 1)
	local b = dir:Dot(rel)
	local c = rel:Dot(rel) - radius * radius
	local disc = b * b - c
	if disc < 0 then
		return 0
	end
	return math.max(0, -b + math.sqrt(disc) - 2.5)
end

-- hands a manipulated swing's plan to the debug log (a no-op in play), once
local function flushManipLog(model: Model, bot: Bot)
	local log = bot.manipLog
	if log then
		bot.manipLog = nil
		DebugBus.botManip(model, log)
	end
end

-- One Heartbeat of a bot fighting bot.opp: see, decide, act, turn and move,
-- keeping within `radius` of `center` (the duel's arena, or the battlefield).
-- tac: its team's orders in a battle (BattleTactics): where to walk while the
-- line comes up, how far off to stand, where round its foe, how bold to be.
local function fightStep(model: Model, info: Info, root: BasePart, t: number, dt: number, center: Vector3, radius: number, tac: BattleTactics.Tac?)
	local bot = info.bot :: Bot
	local opp = bot.opp
	local oinfo = infos[opp]
	local oRoot = opp:FindFirstChild("HumanoidRootPart")
	if not oinfo or not oRoot or not oRoot:IsA("BasePart") then
		bot.vel = Vector3.zero
		sendMove(model, bot, Vector3.zero, t)
		return
	end
	local s, os_ = info.rules, oinfo.rules
	local P, OP = info.P, oinfo.P -- own and the opponent's weapon parameters
	local traits, rng = bot.traits, bot.rng
	local stamina = Rules.staminaAt(s, t, P)
	local dist = ((oRoot.Position - root.Position) * Vector3.new(1, 0, 1)).Magnitude

	-- the mind: what it means to do for the next moment (BotBrain "Mind").
	-- Something happening to it makes it think again at once.
	local mind = bot.mind
	if bot.event or t >= mind.until_ then
		local situation = { stamina = stamina, oppStamina = Rules.staminaAt(os_, t, OP), event = bot.event }
		bot.event = nil
		if BotBrain.nextIntent(mind, situation, traits, rng :: any, t) == "Press" then
			bot.nextAttack = math.min(bot.nextAttack, t + 0.15 + rng:NextNumber() * 0.25) -- pressing starts now
		end
	end
	local stepRange, circleScale, speedScale = BotBrain.footwork(mind, t)
	local mayAttack, gapScale = BotBrain.attackWindow(mind, dist, traits.range)
	if tac then
		-- still walking up in line, or waiting as a reserve: no attacks of its own
		mayAttack = mayAttack and not tac.hold
		gapScale *= tac.gapScale
	end

	local wasRegen = bot.regen
	bot.regen = BotBrain.regenMode(bot.regen, stamina, traits)
	if bot.regen and not wasRegen then
		bot.stats.staminaLows += 1
	end
	bot.stats.minStamina = math.min(bot.stats.minStamina, stamina)
	-- own swing parried or chambered: sometimes step out of the riposte
	if s.action and s.stopped and s.seq ~= bot.stoppedSeq then
		bot.stoppedSeq = s.seq
		if rng:NextNumber() < 0.5 then
			bot.backoffUntil = t + 0.5 + rng:NextNumber() * 0.6
		end
	end

	-- own swing missed: step back out of their answer while its recovery
	-- runs, as often as it would step out of a swing
	if s.action and not s.stopped and not s.hitAny and not s.combo and s.seq ~= bot.whiffSeq and Rules.phaseOf(s, t, P) == "Recovery" then
		bot.whiffSeq = s.seq
		local cfg = P.Actions[s.action]
		if cfg and cfg.kind ~= "Parry" and rng:NextNumber() < BotBrain.evadeChance(traits, P) then
			bot.backoffUntil = math.max(bot.backoffUntil, s.start + cfg.windup + cfg.release + cfg.recovery + 0.2)
		end
	end

	-- see the opponent's attack, after this bot's reaction time, and read it
	-- until its blade has passed (BotBrain "Reading a swing on its way"): a
	-- swing thrown from out of reach is answered once it would really land
	local key = attackKey(os_, t, OP)
	if key ~= bot.watchKey then
		local was = bot.threat
		if was and was.mode == "Evade" and not os_.hitAny then
			bot.stats.whiffed += 1
		end
		bot.watchKey, bot.watchAt = key, t
		bot.watchReact = traits.reaction + (rng:NextNumber() * 2 - 1) * traits.reactionJitter
		bot.threat = nil
		if key then
			local cfg = OP.Actions[os_.action :: string]
			bot.threat = {
				key = key,
				read = BotBrain.readsTurn(traits, rng :: any, P),
				roll = rng:NextNumber(),
				mode = nil,
				yaw = nil,
				pitch = nil,
				yawRate = 0,
				pitchRate = 0,
				reads = {},
				ends = os_.start + cfg.windup + cfg.release,
			}
		end
	end
	local threat = bot.threat
	if threat then
		trackTurn(threat, oinfo, opp, oRoot, root, dt)
	end
	local seenSwing = threat ~= nil and key ~= nil and t - bot.watchAt >= bot.watchReact
	if threat and key and seenSwing then
		local action = os_.action :: string
		local cfg = OP.Actions[action]
		local flat = (root.Position - oRoot.Position) * Vector3.new(1, 0, 1)
		local away = if flat.Magnitude > 1e-3 then flat.Unit else root.CFrame.LookVector * -1
		local theirs = bot.oppSeen:Dot(away) -- their step toward it
		local mine = bot.vel:Dot(away) -- its own step away
		local lungeEnds = os_.start + cfg.windup + (if OP.Movement then OP.Movement.Lunge.Time else 0)
		local lunge = if t < lungeEnds then BotBrain.lungeReach(OP, theirs) else 0
		-- a player sees it ViewLag late: as far as its own step has not yet shown
		local lag = if oinfo.bot then 0 else BotBrain.ViewLag
		local seenAt = dist - mine * lag
		local near = seenAt <= oinfo.geom.reach + BotBrain.ReadAhead + math.max(0, theirs) * math.max(0, threat.ends - t)
		local read = nil
		if near then
			local own = bot.ownParts
			if not own or t - own.at > 0.5 then
				local list = {}
				for _, d in model:GetDescendants() do
					if d:IsA("BasePart") and d.CanQuery then
						table.insert(list, d)
					end
				end
				own = { at = t, list = list }
				bot.ownParts = own
			end
			local facing = CFrame.new(oRoot.Position) * CFrame.Angles(0, BotBrain.yawToward(oRoot.Position, root.Position), 0)
			local target = ManipControl.targetFrom(facing, (own :: any).list)
			read = readSwing(threat, os_, OP, oinfo, t, seenAt, theirs - mine, lunge, root.Position.Y - oRoot.Position.Y, target, dist)
		end
		table.insert(threat.reads, { at = t, hit = read })
		local seen = BotBrain.laggedRead(threat.reads, t, traits.reaction * BotBrain.ReadLag)
		local hit = seen and seen.hit
		if hit and hit > t and threat.mode ~= "Guard" then
			-- it would land: step out if that makes it pass short, else guard
			local walk = if P.Movement then P.Movement.WalkSpeed else Config.Movement.WalkSpeed
			local backScale = Rules.moveScale(s, t, P, -1, model:GetAttribute("Armor"))
			local ev: BotBrain.EvadeContext = {
				dist = seenAt,
				closing = math.max(0, theirs),
				back = walk * traits.moveScale * backScale,
				left = threat.ends - t,
				lunge = lunge,
				reach = oinfo.geom.reach,
				room = roomAlong(root.Position, away, center, radius),
				lag = lag,
			}
			local own = s.action and P.Actions[s.action]
			local footFree = (own == nil or Rules.phaseOf(s, t, P) == "Recovery") and not (tac and tac.hold)
			-- a step out that is not clear by the time a guard must go up guards as well
			local lead = if threat.read then BotBrain.parryLead(P) else BotBrain.habitLead(mind, P)
			local stillTime = t < hit - lead - BotBrain.GuardMargin
			if
				footFree
				and stillTime
				and BotBrain.canEvade(ev)
				and (threat.mode == "Evade" or threat.roll < BotBrain.evadeChance(traits, P))
			then
				if threat.mode ~= "Evade" then
					bot.stats.evades += 1
				end
				threat.mode = "Evade"
				bot.evadeUntil = threat.ends + 0.05
				bot.evadeRange = BotBrain.evadeRange(ev)
			else
				if threat.mode == "Evade" then
					bot.stats.evadeFails += 1 -- not clear in time (they chased): it guards, still backing off
				end
				threat.mode = "Guard"
				bot.judgedKey = key
				local plan = BotBrain.defend({
					t = t,
					action = action,
					hitAt = hit,
					free = s.action == nil and t >= s.lockUntil,
					lead = lead,
					stamina = stamina,
				}, traits, rng :: any, P)
				if plan then
					-- a bot that feints have drawn raises its guard later
					local late = if plan.kind == "Parry" then BotBrain.parryDelay(mind) else 0
					table.insert(bot.plans, { at = plan.at + late, input = plan.input, kind = plan.kind, key = key, hit = hit })
				end
				-- footwork: also step out of reach until the blade has passed
				if traits.dodge and rng:NextNumber() < traits.dodge then
					bot.dodgeUntil = math.max(bot.dodgeUntil, hit + 0.05)
					bot.stats.dodges += 1
				end
			end
		elseif hit and threat.mode == "Guard" then
			-- a guard not yet raised follows the blow as it is read now
			for _, plan in bot.plans do
				if plan.key == key and plan.hit and plan.at > t and (plan.kind == "Parry" or plan.kind == "Chamber") then
					local shift = hit - plan.hit
					if math.abs(shift) > BotBrain.Retime then
						plan.at = math.max(t, plan.at + shift)
						plan.hit = hit
					end
				end
			end
		end
	end

	-- a successful parry: riposte (maybe)
	if s.parrySuccessAt > bot.parryAt then
		bot.parryAt = s.parrySuccessAt
		if rng:NextNumber() < traits.riposte then
			table.insert(bot.plans, { at = t + 0.05 + rng:NextNumber() * 0.2, input = "", kind = "Riposte" })
		end
	end

	-- an opening: the opponent cannot defend for a moment. Judged once each:
	-- go in at once (after a beat to see it), closing the distance
	local open = openingKey(os_, t, OP)
	if open ~= bot.openKey then
		bot.openKey = open
		if open and string.sub(open, 1, 1) == "P" and bot.feintAt and t - bot.feintAt < 0.6 then
			BotBrain.noteFeint(mind, true) -- they raised a guard at the feint: they bite
			bot.feintAt = nil
			bot.stats.bites += 1
		end
		if open and traits.punish and rng:NextNumber() < traits.punish and not bot.regen then
			local seeIn = bot.watchReact * 0.6
			table.insert(bot.plans, { at = t + seeIn, input = "", kind = "Punish", until_ = t + seeIn + 0.45 })
			bot.pressUntil = t + 1.1
		end
	end

	-- its last guard, once its window has closed: if it caught nothing and the
	-- attack it answered is no longer coming, a feint drew it
	local guard = bot.guard
	if guard and t >= guard.checkAt then
		bot.guard = nil
		if s.parrySuccessAt < guard.began and key ~= guard.key then
			BotBrain.noteBaited(mind)
			bot.stats.baited += 1
		end
	end

	-- carry out plans that are due (oldest first)
	table.sort(bot.plans, function(x, y)
		return x.at < y.at
	end)
	while bot.plans[1] and bot.plans[1].at <= t do
		local plan = table.remove(bot.plans, 1) :: DuelPlan
		if t - plan.at > 0.25 then
			continue
		end
		if plan.kind == "Parry" or plan.kind == "Chamber" then
			if BotBrain.keepPlan(plan.key, key, bot.watchAt, bot.watchReact, t) then
				local r = act(model, info, plan.input, t)
				if r.kind ~= "Ignored" then
					local stat = if plan.kind == "Parry" then "parryTries" else "chamberTries"
					bot.stats[stat] += 1
					if plan.kind == "Parry" then
						local parry = P.Actions.Parry
						bot.guard = { key = plan.key, began = t, checkAt = t + parry.windup + parry.release + P.Parry.LateTolerance }
						bot.guardUntil = (bot.guard :: any).checkAt
					end
				end
			end
		elseif plan.kind == "Punish" then
			-- the quickest thing that lands: mostly a thrust, else what has been working
			if not s.action and t >= s.lockUntil and dist <= traits.range + 2 and stamina > 15 then
				local action = if rng:NextNumber() < 0.6
					then "Stab"
					else BotBrain.pickDirection(mind, traits, rng :: any, bot.memory)
				local r = act(model, info, action, t)
				if r.kind == "Start" then
					bot.stats.attacks += 1
					bot.stats.punishes += 1
					BotBrain.remember(bot.memory, action, false)
					BotBrain.noteAttack(mind, action)
				end
			elseif plan.until_ and t < plan.until_ then
				-- not free or not close enough yet: look again next frame
				table.insert(bot.plans, { at = t + 0.05, input = "", kind = "Punish", until_ = plan.until_ })
			end
		elseif plan.kind == "Riposte" then
			if dist <= traits.range + 1.5 then
				local action = BotBrain.pickDirection(mind, traits, rng :: any, bot.memory)
				local r = act(model, info, action, t)
				if r.kind == "Start" then
					bot.stats.attacks += 1
					BotBrain.remember(bot.memory, action, false)
					BotBrain.noteAttack(mind, action)
					if s.riposte then
						bot.stats.ripostes += 1
					end
				end
			end
		elseif s.action and s.seq == plan.seq and not s.stopped then
			local r = act(model, info, plan.input, t)
			if r.kind == "Feint" then
				bot.stats.feints += 1
				bot.idleFrom = t
				bot.nextAttack = t + P.Feint.Lockout + 0.02 + rng:NextNumber() * 0.25
				BotBrain.noteFeint(mind, false)
				bot.feintAt = t
				if bot.openKey and string.sub(bot.openKey, 1, 1) == "P" then
					BotBrain.noteFeint(mind, true) -- their guard was already up for it
					bot.feintAt = nil
					bot.stats.bites += 1
				end
				if plan.then_ then
					-- the fake was the point: the real attack follows at once
					bot.forced = plan.then_
					bot.nextAttack = t + P.Feint.Lockout + 0.03
				end
			elseif r.kind == "Morph" then
				bot.stats.morphs += 1
				BotBrain.remember(bot.memory, plan.input, false)
			elseif r.kind == "Combo" then
				bot.stats.combos += 1
			end
		end
	end

	-- in a chain: carry on toward a named combo when one fits (once per swing)
	if s.action and s.chain >= 1 and not s.stopped and s.seq ~= bot.chainSeq and Rules.phaseOf(s, t, P) == "Release" then
		bot.chainSeq = s.seq
		local nextAttack = BotBrain.comboNext(s.history, rng :: any, P)
		if nextAttack and not s.queued and not s.combo and stamina > 25 and rng:NextNumber() < D.ComboFollow then
			if act(model, info, nextAttack, t).kind == "Combo" then
				bot.stats.combos += 1
			end
		end
	end

	-- attack when idle, rested, in range and not about to defend
	if s.action then
		bot.idleFrom = nil
	elseif not bot.idleFrom then
		bot.idleFrom = t
		bot.nextAttack = math.max(bot.nextAttack, t + BotBrain.attackGap(traits, rng :: any) * math.min(gapScale, 1.6))
	end

	-- a bait: step in, show an attack and pull it, to draw a swing or a guard
	if
		mind.intent == "Bait"
		and bot.baitAt ~= mind.since
		and not s.action
		and t >= s.lockUntil
		and not bot.regen
		and stamina > 40
		and dist <= traits.range + 1.2
		and not (tac and tac.hold)
		and not hasDefence(bot)
	then
		bot.baitAt = mind.since
		local action = BotBrain.pickDirection(mind, traits, rng :: any, bot.memory)
		if act(model, info, action, t).kind == "Start" then
			bot.stats.attacks += 1
			local at = s.start + P.Actions[action].windup * (0.45 + rng:NextNumber() * 0.2)
			table.insert(bot.plans, { at = at, input = "Feint", kind = "Follow", seq = s.seq })
		end
	end
	-- its footwork's say, from last frame (Footwork): a Long entry may start
	-- from further out than its intent's distance (not from a Bait or a
	-- Reset), an Angle cut holds the attack until it is round
	local fw = bot.fw
	local longFrom = fw ~= nil
		and fw.startFrom ~= nil
		and BotBrain.Intents[mind.intent].reach > -50
		and dist <= fw.startFrom
		and not (tac and tac.hold)
	-- a winded opponent gets no rest from a bot that punishes
	local pressing = (traits.punish or 0) >= 0.5
		and Rules.staminaAt(os_, t, OP) < OP.Stamina.Max * 0.25
		and bot.idleFrom ~= nil
		and t >= bot.idleFrom + 0.2
	if
		not s.action
		and (t >= bot.nextAttack or pressing)
		and t >= s.lockUntil
		and not bot.regen
		and (mayAttack or longFrom or (bot.forced ~= nil and dist <= traits.range + 1.6))
		and not (fw and fw.hold and bot.forced == nil) -- (a feint's real attack does not wait)
		and not hasDefence(bot)
	then
		-- the attack a feint was setting up, or the mind's next choice
		local action, follow = bot.forced, nil :: BotBrain.Follow?
		bot.forced = nil
		if not action then
			action, follow = BotBrain.planAttack(mind, traits, rng :: any, false, stamina, P, bot.memory)
		end
		local r = act(model, info, action :: string, t)
		if r.kind == "Start" then
			bot.stats.attacks += 1
			BotBrain.remember(bot.memory, action :: string, false)
			BotBrain.noteAttack(mind, action :: string)
			if follow then
				if follow.combo and rng:NextNumber() < D.ComboFollow then
					-- open a named combo rather than any second attack
					follow.input = BotBrain.comboNext({ action }, rng :: any, P) or follow.input
				end
				local cfg = P.Actions[action]
				local at = if follow.combo
					then s.start + cfg.windup + cfg.release * 0.5
					else s.start + cfg.windup * (follow.frac or 0.5)
				table.insert(bot.plans, { at = at, input = follow.input, kind = "Follow", seq = s.seq, then_ = follow.then_ })
			end
		else
			bot.nextAttack = t + 0.2
		end
	end

	-- a Heartbeat hitch moves and turns the bot at most MaxStepDt (no jump)
	local stepDt = BotBrain.stepDt(dt)

	-- its feet as a skill (Footwork): how it closes for its next attack and
	-- where it goes round them while blades are out. Their turning, read
	-- every frame. A duel's only: in a battle its team's orders place it
	local oppYaw = yawOf(oRoot.CFrame)
	if bot.oppYaw and dt > 0 then
		local turned = math.deg((oppYaw - bot.oppYaw + math.pi) % (2 * math.pi) - math.pi)
		bot.oppTurn += (turned / dt - bot.oppTurn) * (1 - math.exp(-dt / ReadRateTime))
	end
	bot.oppYaw = oppYaw
	if tac then
		bot.fw = nil
	else
		local ownCap = Rules.turnCap(s, t, P)
		local theirCap = Rules.turnCap(os_, t, OP)
		bot.fw = Footwork.step(bot.footwork, {
			t = t,
			pos = root.Position,
			opp = oRoot.Position,
			oppLook = oRoot.CFrame.LookVector * Vector3.new(1, 0, 1),
			oppTurn = bot.oppTurn,
			dist = dist,
			range = bot.rangeNow,
			window = traits.range + BotBrain.Intents[mind.intent].reach,
			extra = BotBrain.extraMeasure(info.geom),
			walk = (if P.Movement then P.Movement.WalkSpeed else Config.Movement.WalkSpeed) * traits.moveScale,
			turnRate = traits.turnRate,
			P = P,
			seq = s.seq,
			action = s.action,
			phase = if s.action then Rules.phaseOf(s, t, P) else nil,
			stopped = s.stopped,
			cap = if ownCap then ownCap.X else nil,
			manip = bot.manip ~= nil and s.seq == bot.manipSeq and s.action == bot.manipAction,
			due = bot.nextAttack - t,
			oppAction = os_.action,
			oppPhase = if os_.action then Rules.phaseOf(os_, t, OP) else nil,
			oppSeq = os_.seq,
			oppCap = if theirCap then theirCap.X else nil,
			center = center,
			radius = radius,
			skill = math.clamp((traits.footwork or D.Footwork or 0) * (traits.agility or 1), 0, 1),
		}, rng :: any)
	end

	-- face the opponent (with a wobble), no faster than an attack allows
	local rate = BotBrain.turnRate(traits.turnRate, Rules.turnCap(s, t, P))
	local want = BotBrain.yawToward(root.Position, oRoot.Position)
		+ math.rad(traits.aimError) * math.sin(t * 1.3 + bot.aimPhase)
	-- swing manipulation: turned into its swing (accel) or away from it (drag).
	-- Rolled once for each new attack, wherever it came from: its own opening,
	-- a riposte, a punish or the next swing of a chain; not one it means to feint.
	-- A Morph keeps the seq but not the attack (a Left morphed into a stab has
	-- no turn to carry over): rolled again for the attack it became
	if s.action and (s.seq ~= bot.manipSeq or s.action ~= bot.manipAction) and not s.stopped then
		flushManipLog(model, bot)
		bot.manip, bot.manipSeq, bot.manipAction, bot.manipState = nil, s.seq, s.action, ManipControl.new()
		local feinting = false
		for _, plan in bot.plans do
			if plan.seq == s.seq and plan.input == "Feint" then
				feinting = true
				break
			end
		end
		-- (nor one its footwork rules out: a Long swing walks in at full pace)
		if not feinting and not (bot.fw and not bot.fw.manip) then
			bot.manip = BotBrain.chooseManip(mind, traits, rng :: any, s.action :: string, P)
			if bot.manip then
				bot.stats[if bot.manip == "Accel" then "accels" else "drags"] += 1
				local turn = traits.manipTurn or D.ManipTurn
				bot.manipLog = { kind = bot.manip, action = s.action, turnYaw = turn.Yaw, turnPitch = turn.Pitch, peak = 0 }
			end
		end
	end
	local turnYaw, turnPitch = 0, 0
	if bot.manip and s.action and s.seq == bot.manipSeq and s.action == bot.manipAction and not s.stopped then
		-- as far as still lands from where it stands, played forward each frame
		-- (ManipControl), up to the level's own turn
		local turn = traits.manipTurn or D.ManipTurn
		local caps = P.TurnCap[P.Actions[s.action].kind]
		local swingCap = caps and caps.Release
		local bearing = BotBrain.yawToward(root.Position, oRoot.Position)
		local off = (yawOf(root.CFrame) - bearing + math.pi) % (2 * math.pi) - math.pi
		-- what its blade can hit: the opponent's own parts as they stand now
		-- (an arm out or a blade raised is in the way sooner than a body at rest)
		local known = bot.oppParts
		if not known or known.model ~= opp or t - known.at > 0.5 then
			local list = {}
			for _, d in opp:GetDescendants() do
				if d:IsA("BasePart") and d.CanQuery then
					table.insert(list, d)
				end
			end
			known = { model = opp, at = t, list = list }
			bot.oppParts = known
		end
		local facing = CFrame.new(root.Position) * CFrame.Angles(0, bearing, 0)
		local cfg = P.Actions[s.action]
		turnYaw, turnPitch = ManipControl.step(bot.manipState, {
			kind = bot.manip,
			action = s.action :: string,
			weapon = info.weapon,
			cfg = cfg,
			el = t - s.start,
			yaw = math.deg(off),
			pitch = math.deg(bot.sentPitch), -- as the server's hit check sees it (LookPitch)
			distance = dist,
			rise = oRoot.Position.Y - root.Position.Y,
			turn = turn,
			rate = {
				Yaw = BotBrain.turnRate(traits.turnRate, swingCap),
				Pitch = if swingCap then swingCap.Y else 240,
			},
			margin = D.ManipMargin,
			target = ManipControl.targetFrom(facing, (known :: any).list),
			earliest = D.ManipEarliest,
		})
		-- the plan, for the debug log: how far it turned off the target along
		-- the blade's travel, when a drag swept back, where it expected to land
		local log = bot.manipLog
		if log then
			local el = t - s.start
			local travel = ManipControl.TRAVEL[s.action :: string] or { 0, 0 }
			local along = travel[1] * math.deg(off) + travel[2] * math.deg(bot.pitch)
			if math.abs(along) > math.abs(log.peak) then
				log.peak = along
			end
			local share = (el - cfg.windup) / cfg.release
			local base = dist - BotBrain.extraMeasure(info.geom)
			if share >= 0 and log.atRelease == nil then
				log.atRelease, log.distStart = along, base
			end
			if bot.manipState.back and log.backAt == nil then
				log.backAt = share
			end
			log.expected = if bot.manipState.expected then bot.manipState.expected / cfg.release else nil
			local goal = bot.manipState.goal
			if goal then
				log.goalYaw, log.goalPitch = goal[1], goal[2]
			end
			log.distEnd = base
			if share >= 1 then
				flushManipLog(model, bot)
			end
		end
	else
		bot.manip = nil
		flushManipLog(model, bot)
	end
	want += math.rad(turnYaw)
	local yaw = BotBrain.turnStep(yawOf(root.CFrame), want, rate, stepDt)
	-- its look pitch follows at the turn cap's pace and is published as a player's is
	local cap = Rules.turnCap(s, t, P)
	local pitchStep = math.rad(if cap then cap.Y else 240) * stepDt
	bot.pitch += math.clamp(math.rad(turnPitch) - bot.pitch, -pitchStep, pitchStep)
	if math.abs(bot.pitch - bot.sentPitch) > 0.02 or (bot.pitch == 0 and bot.sentPitch ~= 0) then
		bot.sentPitch = bot.pitch
		model:SetAttribute("LookPitch", bot.pitch)
	end

	-- hold range, drift sideways, keep off the arena edge and other fighters
	if t >= bot.circleFlipAt then
		bot.circleSign = -bot.circleSign
		bot.circleFlipAt = t + 2 + rng:NextNumber() * 4
	end
	-- the intent's distance and circling, eased so the bot shifts its weight
	-- rather than snapping between them
	local ease = 1 - math.exp(-stepDt / 0.22)
	local measure = BotBrain.measure(traits.range, if oinfo.bot then oinfo.bot.traits.range else nil)
	bot.rangeNow += (measure + stepRange - bot.rangeNow) * ease
	bot.circleNow += (traits.circleSpeed * circleScale - bot.circleNow) * ease
	local circle = if bot.regen then traits.circleSpeed * bot.circleSign else bot.circleNow
	if tac and tac.circle and not bot.regen then
		circle = tac.circle -- round to its slot beside a teammate on the same foe
	elseif bot.fw and bot.fw.circle and not bot.regen then
		circle = bot.fw.circle -- round them, as its footwork asks (already the full speed)
	end
	-- walk speed follows a player's movement rules where CombatRules has them
	-- (moveStep: attack phases, parried / hit slows, backpedal, lunge);
	-- otherwise steer slows the bot down by its own phase
	local moveStep = (Rules :: any).moveStep
	-- their footwork, read a moment late: it steps with them instead of after them
	bot.oppSeen = BotBrain.trackVelocity(bot.oppSeen, bot.oppLast, oRoot.Position, dt, BotBrain.OppVelTime)
	bot.oppLast = oRoot.Position
	local walk = if P.Movement then P.Movement.WalkSpeed else Config.Movement.WalkSpeed
	-- its own strike or stab on its way: hold in so it lands, whatever the
	-- intent's distance (a Stalk or a riposte would otherwise step back from it)
	local own = s.action and P.Actions[s.action]
	local ownPhase = if own then Rules.phaseOf(s, t, P) else nil
	local swinging = own ~= nil
		and (own.kind == "Strike" or own.kind == "Stab")
		and not s.stopped
		and (ownPhase == "Windup" or ownPhase == "Release")
	-- theirs on its way: it stands to guard rather than give ground
	local their = os_.action and OP.Actions[os_.action]
	local theirPhase = if their then Rules.phaseOf(os_, t, OP) else nil
	local theySwing = their ~= nil
		and (their.kind == "Strike" or their.kind == "Stab")
		and not os_.stopped
		and (theirPhase == "Windup" or theirPhase == "Release")
	-- a reserve or an outnumbered bot stands further off (not while its own blow is on its way)
	local extra = if tac and not swinging then tac.rangeAdd else 0
	-- (an accel or a drag steps in further, to where the arc gives its turn the most time)
	local range = extra + if swinging
		then BotBrain.manipRange(
			if s.seq == bot.manipSeq and s.action == bot.manipAction then bot.manip else nil,
			math.min(bot.rangeNow, traits.range - 0.3),
			BotBrain.extraMeasure(info.geom)
		)
		elseif bot.regen
		then math.max(BotBrain.SafeRange, oinfo.geom.reach + 2) -- out of their reach, whatever they carry
		-- stepping out so their swing passes short (never in from where it stands)
		elseif t < bot.evadeUntil then math.max(bot.evadeRange, dist)
		elseif t < bot.pressUntil then measure - 0.5
		elseif t < bot.backoffUntil then measure + 2.4
		-- a dodge: just out of reach, never in from where its intent holds it
		elseif t < bot.dodgeUntil then math.max(bot.rangeNow, measure + 1.2)
		else bot.rangeNow
	-- its footwork's range (a Long entry standing off, or walking its swing
	-- in), unless it is tired, stepping out, closing on an opening or backing
	-- off (those win)
	local fwPace = nil
	local fwRange = bot.fw and bot.fw.range
	if fwRange then
		local busy = bot.regen or t < bot.evadeUntil or t < bot.pressUntil or t < bot.backoffUntil or t < bot.dodgeUntil
		if swinging or not busy then
			range = extra + fwRange
			fwPace = bot.fw and bot.fw.pace
		end
	end
	-- a swing of theirs it has seen coming: it does not walk into it (it
	-- stands to guard, or lets it pass short), unless its own blow is on its
	-- way or it is closing in on an opening
	if seenSwing and not swinging and t >= bot.pressUntil then
		range = math.max(range, dist)
	end
	local evading = t < bot.evadeUntil and not swinging and not bot.regen
	local vel = BotBrain.steer({
		pos = root.Position,
		opp = oRoot.Position,
		center = center,
		radius = radius,
		range = range,
		speed = walk * traits.moveScale,
		-- a step out goes at once and all the way: matching their step in too
		pace = if evading then BotBrain.EvadePace else fwPace or speedScale,
		circle = if evading then 0 else circle,
		oppVel = bot.oppSeen,
		follow = if oinfo.bot then BotBrain.FollowBot else nil,
		followIn = if evading then 1 elseif theySwing then BotBrain.FollowInSwing else nil,
		phase = if moveStep then nil else (Rules.phaseOf(s, t, P)),
	})
	if tac then
		if tac.goal then
			vel = BotBrain.seek(root.Position, tac.goal, walk * traits.moveScale) -- its place in the line
		end
		vel += tac.push -- teammates' room, enemies at its flank, falling back
		vel = BattleTactics.keepRoom(vel, root.Position, tac.mates) -- never into a teammate beside it
	end
	local lunge = 1
	if moveStep then
		local look = root.CFrame.LookVector * Vector3.new(1, 0, 1)
		local forward = if vel.Magnitude > 0.1 and look.Magnitude > 1e-3 then look.Unit:Dot(vel.Unit) else nil
		local mult, eased = moveStep(bot.walkSmooth, s, t, stepDt, P, forward, model:GetAttribute("Armor"))
		bot.walkSmooth = eased
		-- the rules cap its walk, as they cap a player's WalkSpeed: backing off
		-- as fast as it wants still tops out at the backpedal speed, but a
		-- slow step is not slowed further
		local cap = walk * traits.moveScale * eased
		if vel.Magnitude > cap then
			vel = if cap > 1e-6 then vel.Unit * cap else Vector3.zero
		end
		lunge = if eased > 1e-6 then mult / eased else 1
	end
	-- speed ramps toward the steer instead of stepping; the short lunge pulse
	-- rides on top so the easing does not flatten it
	bot.vel = BotBrain.accelerate(bot.vel, vel, stepDt, BotBrain.MoveAccelTime)
	local obstacles = {}
	for _, other in CollectionService:GetTagged("Combatant") do
		-- (a body on the ground is stepped over)
		local r = if other ~= model and not Ragdoll.isDown(other) then other:FindFirstChild("HumanoidRootPart") else nil
		if r and r:IsA("BasePart") and (r.Position - root.Position).Magnitude < 10 then
			table.insert(obstacles, r.Position)
		end
	end
	local from = root.Position
	local p = BotBrain.stepPosition(from, bot.vel * lunge, stepDt, center, radius, obstacles, BotBrain.MinSeparation)
	local y = groundY(p.X, p.Z, from.Y)
	if not y or math.abs(y + BotBrain.RootHeight - from.Y) > 2 then
		-- no ground there, or a step too steep: stay put
		p = from
		y = groundY(p.X, p.Z, from.Y)
	end
	local height = if y then y + BotBrain.RootHeight else from.Y
	placeRoot(model, root, CFrame.new(p.X, height, p.Z) * CFrame.Angles(0, yaw, 0))
	-- tell clients the motion actually made; a refused step (no move at all)
	-- starts again from rest. Not a merely slow one: easing up from rest, a
	-- small correction is under StopSpeed for its first frames, and zeroing
	-- it each frame left the bot stuck a little off its range
	local moved = BotBrain.flatVelocity(from, p, stepDt)
	if p == from then
		bot.vel = Vector3.zero
	end
	sendMove(model, bot, moved, t)
end

-- One Heartbeat of a duelling bot: the round's pauses, then the fight.
local function duelThink(model: Model, info: Info, root: BasePart, t: number, dt: number)
	local d = duel
	local bot = info.bot
	if not d or not bot then
		return
	end
	local human = d.player
	if human and not human.Parent then
		endDuel() -- they left
		return
	end
	if human then
		-- follow the player across respawns; a death from anything pauses the round
		local char = human.Character
		if char and char ~= d.b and alive(char) then
			d.b, bot.opp = char, char
		end
		if d.phase == "Fight" and not alive(d.b) then
			d.phase = "Pause"
			d.resumeAt = t + Config.Ragdoll.DuelPause
			bot.plans = {}
		end
	end
	if d.phase == "Pause" then
		local pRoot = if human then d.b:FindFirstChild("HumanoidRootPart") else nil
		if human and not (alive(d.b) and pRoot and pRoot:IsA("BasePart")) then
			-- wait for the player to be back on their feet
			bot.vel = Vector3.zero
			sendMove(model, bot, Vector3.zero, t)
			return
		end
		if t >= d.resumeAt then
			if human and pRoot and pRoot:IsA("BasePart") then
				bot.spot = spotByPlayer(pRoot, root.Position)
				d.center = pRoot.Position
				heal(d.b)
			end
			d.phase = "Fight"
			d.roundStart = t
			for _, m in { d.a, d.b } do
				local i = infos[m]
				if i and i.bot then
					resetBot(m, i, t)
				end
			end
		else
			bot.vel = Vector3.zero
			sendMove(model, bot, Vector3.zero, t)
		end
		return
	end
	if human then
		local pRoot = d.b:FindFirstChild("HumanoidRootPart")
		if pRoot and pRoot:IsA("BasePart") then
			d.center = pRoot.Position -- the arena goes where the player goes
		end
	end
	fightStep(model, info, root, t, dt, d.center, BotBrain.ArenaRadius)
end

-- Team battle ------------------------------------------------------------------------
-- Config.Battle (its contract is there). Two teams of bots, cloned from a
-- training dummy, start in two lines facing each other and fight with the duel
-- bots' mind (fightStep), each against the enemy that suits it best
-- (BotBrain.pickTarget: near, not already crowded by its teammates, or the one
-- swinging at it). A killed bot lies down for RespawnDelay and comes back at
-- its team's line. A player who joins a side takes one of its bots' places;
-- their kills and deaths count like a bot's. Teammates' blades pass through
-- each other (applyHit). One battle at a time, and never with a duel: starting
-- either ends the other.

type BattleBot = { team: string, slot: number, downAt: number?, mode: string } -- mode: "Advance" (in line) / "Engage"
type BattlePlayer = { team: string, slot: number }
type Battle = {
	center: Vector3,
	facing: Vector3, -- flat unit vector from the first team's line toward the second's
	size: number, -- places per team
	folder: Folder,
	bots: { [Model]: BattleBot },
	players: { [Player]: BattlePlayer },
	scores: { [string]: number },
	retargetAt: { [Model]: number },
	serial: number, -- numbers the bots' names (a name seeds a bot's personality)
	startedAt: number,
	lines: { [string]: BattleTactics.Line }, -- each team's start line
	fronts: { [string]: number }, -- how far each line has come
	tacs: { [Model]: BattleTactics.Tac }, -- this frame's orders (BattleTactics.plan)
}
local TACTICS = BATTLE.Tactics
local BATTLE_RETARGET = 0.25 -- seconds between a battle bot's looks round for a better target

local function publishBattle()
	local ground = workspace:FindFirstChild("TrainingGround")
	if not ground then
		return
	end
	local b = battle
	ground:SetAttribute("BattleRunning", b ~= nil)
	ground:SetAttribute("BattleSize", if b then b.size else nil)
	for _, team in BATTLE.Teams do
		ground:SetAttribute("BattleScore" .. team, if b then b.scores[team] else nil)
	end
end

local function notice(player: Player?, text: string)
	if player and player.Parent then
		BattleRemote:FireClient(player, "Notice", text)
	end
end

-- Terrain height under (x, z), searched well above and below `near` (a
-- start line may lie on a slope some way from where the battle was called).
local function groundAt(x: number, z: number, near: number): number
	local hit = workspace:Raycast(Vector3.new(x, near + 40, z), Vector3.new(0, -120, 0), groundParams)
	return if hit then hit.Position.Y else near - BotBrain.RootHeight
end

-- The root CFrame of place `slot` in `team`'s line, facing the other line.
local function slotSpot(b: Battle, team: string, slot: number): CFrame
	local sign = if team == BATTLE.Teams[1] then -1 else 1
	local lineCenter = b.center + b.facing * (sign * BATTLE.Gap / 2)
	local facing = b.facing * -sign
	local spots = BotBrain.lineSpots(lineCenter, facing, b.size, BATTLE.Spacing)
	local p = spots[math.clamp(slot, 1, math.max(#spots, 1))] or lineCenter
	local pos = Vector3.new(p.X, groundAt(p.X, p.Z, b.center.Y) + BotBrain.RootHeight, p.Z)
	return CFrame.new(pos) * CFrame.Angles(0, BotBrain.yawToward(pos, pos + facing), 0)
end

-- In the fight and worth swinging at: alive, standing, on a side.
local function fightable(model: Model?): boolean
	if not model or not alive(model) or Ragdoll.isDown(model) or model:GetAttribute("BattleTeam") == nil then
		return false
	end
	local root = model:FindFirstChild("HumanoidRootPart")
	return root ~= nil and root:IsA("BasePart")
end

local function spawnBattleBot(b: Battle, team: string, slot: number, t: number): Model?
	local template = battleTemplate
	if not template then
		return nil
	end
	b.serial += 1
	local model = template:Clone()
	model.Name = `{team} {b.serial}`
	for name in model:GetAttributes() do
		model:SetAttribute(name, nil) -- none of the training dummy's roles or loadout
	end
	model:SetAttribute("IsDummy", true)
	model:SetAttribute("BattleTeam", team)
	model:SetAttribute(Weapons.Attribute, Weapons.resolve(BATTLE.Weapons[rng:NextInteger(1, #BATTLE.Weapons)]))
	local armor = BATTLE.Armor and BATTLE.Armor[team]
	if armor and Config.Armor[armor] then
		model:SetAttribute("Armor", armor)
	end
	local hum = model:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		hum.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
		hum.Health = hum.MaxHealth
	end
	local root = model:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		model:Destroy()
		return nil
	end
	CollectionService:AddTag(model, "Combatant")
	local spot = slotSpot(b, team, slot)
	placeRoot(model, root, spot)
	model.Parent = b.folder
	local info = infoOf(model)
	info.bot = newBot(model, info, model, spot, BATTLE.Level, t) -- no foe yet: it looks round on its first step
	resetBot(model, info, t)
	-- at the start it walks up with its line; one that comes later joins the fight
	b.bots[model] = { team = team, slot = slot, mode = if t - b.startedAt < 1 then "Advance" else "Engage" }
	b.retargetAt[model] = 0
	return model
end

local function removeBattleBot(b: Battle, model: Model)
	b.bots[model] = nil
	b.retargetAt[model] = nil
	if Ragdoll.isDown(model) then
		Ragdoll.up(model) -- takes its dropped weapon and severed limbs with it
	end
	infos[model] = nil
	model:Destroy()
end

-- Each team keeps `size` places: its players' and, in the rest, bots. A bot
-- standing in a player's place gives it up first; one lying down before one
-- on its feet.
local function balanceBattle(b: Battle, t: number)
	for _, team in BATTLE.Teams do
		local taken: { [number]: boolean } = {}
		local nPlayers = 0
		for _, p in b.players do
			if p.team == team then
				taken[p.slot] = true
				nPlayers += 1
			end
		end
		local bots = {}
		for model, entry in b.bots do
			if entry.team == team then
				table.insert(bots, model)
			end
		end
		local function giveUp(model: Model): number
			local e = b.bots[model]
			return (if taken[e.slot] then 2 else 0) + (if e.downAt or Ragdoll.isDown(model) then 1 else 0)
		end
		table.sort(bots, function(x, y)
			local gx, gy = giveUp(x), giveUp(y)
			if gx ~= gy then
				return gx > gy
			end
			return b.bots[x].slot > b.bots[y].slot
		end)
		local wanted = math.max(0, b.size - nPlayers)
		local i = 1
		while #bots - (i - 1) > wanted do
			removeBattleBot(b, bots[i])
			i += 1
		end
		local have = #bots - (i - 1)
		if have < wanted then
			for j = i, #bots do
				taken[b.bots[bots[j]].slot] = true
			end
			local slot = 1
			while have < wanted do
				while taken[slot] do
					slot += 1
				end
				taken[slot] = true
				if spawnBattleBot(b, team, slot, t) then
					have += 1
				else
					break
				end
			end
		end
	end
end

local function placeInBattle(b: Battle, player: Player, character: Model)
	local entry = b.players[player]
	if not entry then
		return
	end
	character:SetAttribute("BattleTeam", entry.team)
	local root = character:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		placeRoot(character, root, slotSpot(b, entry.team, entry.slot))
	end
	heal(character)
end

local function leaveBattle(player: Player, quiet: boolean?)
	local b = battle
	player:SetAttribute("BattleTeam", nil)
	local char = player.Character
	if char then
		char:SetAttribute("BattleTeam", nil)
	end
	if b and b.players[player] then
		b.players[player] = nil
		balanceBattle(b, now()) -- a bot takes the place back
		if not quiet then
			notice(player, "You left the battle")
		end
	end
end

local function joinBattle(player: Player, team: any)
	local b = battle
	if not b then
		return notice(player, "No battle is running: start one first")
	end
	if typeof(team) ~= "string" or not table.find(BATTLE.Teams, team) then
		return
	end
	local current = b.players[player]
	if current and current.team == team then
		return notice(player, `You are already on {team}`)
	end
	if current then
		b.players[player] = nil -- switching sides: give the old place back first
	end
	local used: { [number]: boolean } = {}
	for _, p in b.players do
		if p.team == team then
			used[p.slot] = true
		end
	end
	local slot = 1
	while used[slot] do
		slot += 1
	end
	b.players[player] = { team = team, slot = slot }
	player:SetAttribute("BattleTeam", team)
	balanceBattle(b, now())
	local char = player.Character
	if char and alive(char) then
		placeInBattle(b, player, char)
	end
	notice(player, `You joined {team}`)
end

stopBattle = function()
	local b = battle
	if not b then
		return
	end
	battle = nil
	for player in b.players do
		player:SetAttribute("BattleTeam", nil)
		local char = player.Character
		if char then
			char:SetAttribute("BattleTeam", nil)
		end
	end
	for model in b.bots do
		removeBattleBot(b, model)
	end
	b.folder:Destroy()
	publishBattle()
end

-- A battle `size` a side, its field `Ahead` in front of `by` (the player who
-- asked), the lines left and right of their view so they watch the clash.
local function startBattle(size: number, by: Player?)
	local root = by and by.Character and by.Character:FindFirstChild("HumanoidRootPart")
	local origin, look
	if root and root:IsA("BasePart") then
		origin, look = root.Position, root.CFrame.LookVector
	else
		local spawn = workspace:FindFirstChildWhichIsA("SpawnLocation", true)
		origin, look = if spawn then spawn.Position else Vector3.zero, Vector3.new(0, 0, -1)
	end
	look *= Vector3.new(1, 0, 1)
	look = if look.Magnitude > 1e-3 then look.Unit else Vector3.new(0, 0, -1)
	-- duels and the old battle make way
	endDuel()
	for _, model in CollectionService:GetTagged("Combatant") do
		if model:GetAttribute("BotOpponent") ~= nil then
			model:SetAttribute("BotOpponent", nil)
		end
	end
	local keep: { [Player]: BattlePlayer } = if battle then (battle :: Battle).players else {}
	stopBattle()
	local c = origin + look * BATTLE.Ahead
	local folder = Instance.new("Folder")
	folder.Name = "Battle"
	folder.Archivable = false
	folder.Parent = workspace
	local b: Battle = {
		center = Vector3.new(c.X, groundAt(c.X, c.Z, origin.Y), c.Z),
		facing = Vector3.new(-look.Z, 0, look.X), -- to the right of the view
		size = size,
		folder = folder,
		bots = {},
		players = {},
		scores = {},
		retargetAt = {},
		serial = 0,
		startedAt = now(),
		lines = {},
		fronts = {},
		tacs = {},
	}
	for i, team in BATTLE.Teams do
		b.scores[team] = 0
		local sign = if i == 1 then -1 else 1
		b.lines[team] = { start = b.center + b.facing * (sign * BATTLE.Gap / 2), facing = b.facing * -sign, size = size }
		b.fronts[team] = 0
	end
	battle = b
	-- a restart keeps everyone on the side they were on
	for player, entry in keep do
		if player.Parent then
			b.players[player] = { team = entry.team, slot = math.min(entry.slot, size) }
			player:SetAttribute("BattleTeam", entry.team)
		end
	end
	balanceBattle(b, now())
	for player in b.players do
		local char = player.Character
		if char and alive(char) then
			placeInBattle(b, player, char)
		end
	end
	publishBattle()
end

-- Settles what a hit means for the battle; true when either side of it is
-- in the battle (then the duel has nothing to do with it).
local function battleNote(attacker: Model, target: Model, kind: string, flag: boolean): boolean
	local b = battle
	if not b then
		return false
	end
	local ta, tt = attacker:GetAttribute("BattleTeam"), target:GetAttribute("BattleTeam")
	if ta == nil and tt == nil then
		return false
	end
	local ainfo, tinfo = infos[attacker], infos[target]
	local ab = if b.bots[attacker] and ainfo then ainfo.bot else nil
	local tb = if b.bots[target] and tinfo then tinfo.bot else nil
	botLearn(ainfo, tinfo, ab, tb, kind, flag)
	if kind == "Kill" then
		local entry = b.bots[target]
		if entry then
			Ragdoll.hold(target) -- lies there until its respawn (battleStep)
			entry.downAt = now()
			if tb then
				tb.plans = {}
			end
		end
		if ab then
			ab.stats.kills += 1
		end
		if typeof(ta) == "string" and b.scores[ta] and tt ~= nil and tt ~= ta then
			b.scores[ta] += 1
			publishBattle()
		end
	end
	return true
end
do
	local duelOnly = duelNote
	duelNote = function(attacker: Model, target: Model, kind: string, flag: boolean)
		if not battleNote(attacker, target, kind, flag) then
			duelOnly(attacker, target, kind, flag)
		end
	end
end

-- The enemy a battle bot should fight now (nil: none in sight).
local function chooseTarget(b: Battle, model: Model, team: string, root: BasePart, current: Model?, t: number): Model?
	local candidates = {}
	for _, other in CollectionService:GetTagged("Combatant") do
		local theirs = other:GetAttribute("BattleTeam")
		if other == model or theirs == nil or theirs == team or not other:IsA("Model") or not fightable(other) then
			continue
		end
		local r = other:FindFirstChild("HumanoidRootPart") :: BasePart
		local attackers = 0
		for m, e in b.bots do
			if m ~= model and e.team == team then
				local i = infos[m]
				if i and i.bot and i.bot.opp == other then
					attackers += 1
				end
			end
		end
		if attackers >= TACTICS.MaxPerTarget then
			attackers += TACTICS.ReservePenalty -- full: better find another, unless nobody else is near
		end
		-- swinging at this bot, and close enough to land it
		local threat = false
		local oi = infos[other]
		if oi and attackKey(oi.rules, t, oi.P) then
			local off = (root.Position - r.Position) * Vector3.new(1, 0, 1)
			if off.Magnitude <= oi.geom.reach + 2 then
				if b.bots[other] and oi.bot then
					threat = oi.bot.opp == model
				else
					local look = r.CFrame.LookVector * Vector3.new(1, 0, 1)
					threat = off.Magnitude < 1e-3 or (look.Magnitude > 1e-3 and look.Unit:Dot(off.Unit) > 0.7)
				end
			end
		end
		table.insert(candidates, { key = other, pos = r.Position, attackers = attackers, threat = threat })
	end
	return BotBrain.pickTarget(root.Position, current, candidates)
end

-- A new foe: what it was watching of the old one no longer applies (its own
-- attack's follow-ups still do).
local function switchTarget(bot: Bot, target: Model)
	bot.opp = target
	local keep = {}
	for _, plan in bot.plans do
		if plan.kind == "Follow" then
			table.insert(keep, plan)
		end
	end
	bot.plans = keep
	bot.watchKey, bot.judgedKey, bot.openKey, bot.threat = nil, nil, nil, nil
	bot.guard = nil
	bot.oppSeen, bot.oppLast = Vector3.zero, nil
	bot.pressUntil, bot.dodgeUntil, bot.evadeUntil = 0, 0, 0
end

-- One Heartbeat of a battle bot: look round for the best foe now and then
-- (at once when its foe falls), then fight it.
local function battleThink(model: Model, info: Info, root: BasePart, t: number, dt: number)
	local b = battle
	local bot = info.bot
	local entry = b and b.bots[model]
	if not b or not bot or not entry then
		return
	end
	local current = if bot.opp ~= model and fightable(bot.opp) then bot.opp else nil
	if not current or t >= (b.retargetAt[model] or 0) then
		b.retargetAt[model] = t + BATTLE_RETARGET * (0.8 + 0.4 * bot.rng:NextNumber())
		local target = chooseTarget(b, model, entry.team, root, current, t)
		if target and target ~= bot.opp then
			switchTarget(bot, target)
		elseif not target and bot.opp ~= model then
			switchTarget(bot, model) -- nobody to fight: stand
		end
	end
	if bot.opp == model then
		bot.vel = Vector3.zero
		sendMove(model, bot, Vector3.zero, t)
		return
	end
	fightStep(model, info, root, t, dt, b.center, BATTLE.Radius, b.tacs[model])
end

-- Everyone standing in the battle, as BattleTactics sees the field.
local function battleSnapshot(b: Battle): BattleTactics.Snapshot
	local fighters: { BattleTactics.Fighter } = {}
	for _, model in CollectionService:GetTagged("Combatant") do
		local team = model:GetAttribute("BattleTeam")
		if typeof(team) ~= "string" or not b.lines[team] or not model:IsA("Model") or not fightable(model) then
			continue
		end
		local root = model:FindFirstChild("HumanoidRootPart") :: BasePart
		local entry = b.bots[model]
		local info = infos[model]
		local bot = if entry and info then info.bot else nil
		table.insert(fighters, {
			key = model,
			team = team,
			pos = root.Position,
			bot = bot ~= nil,
			target = if bot and bot.opp ~= model then bot.opp else nil,
			mode = if entry then entry.mode else nil,
			slot = if entry then entry.slot else nil,
		})
	end
	return { fighters = fighters, lines = b.lines, fronts = b.fronts, walk = Config.Movement.WalkSpeed }
end

-- Once a Heartbeat: fallen bots come back at their line, anyone gone leaves
-- the battle, and the teams' orders for this frame are drawn up.
local function battleStep(t: number, dt: number)
	local b = battle
	if not b then
		return
	end
	for model, entry in b.bots do
		if not model.Parent then
			b.bots[model] = nil
			b.retargetAt[model] = nil
			infos[model] = nil
			continue
		end
		if not entry.downAt and Ragdoll.isDown(model) then
			Ragdoll.hold(model) -- downed some other way: it still waits for its respawn
			entry.downAt = t
		end
		if entry.downAt and t >= entry.downAt + BATTLE.RespawnDelay then
			entry.downAt = nil
			local info = infos[model]
			if info and info.bot then
				info.bot.spot = slotSpot(b, entry.team, entry.slot)
				resetBot(model, info, t) -- stands it up whole, there, at full health
				switchTarget(info.bot, model)
				b.retargetAt[model] = 0
				entry.mode = "Engage" -- back into the fight, not into a line
			end
		end
	end
	for player in b.players do
		if not player.Parent then
			b.players[player] = nil
			balanceBattle(b, t)
		end
	end
	-- the lines come on; a bot breaks out of its line when the enemy is close
	local snap = battleSnapshot(b)
	BattleTactics.advance(snap, BotBrain.stepDt(dt), TACTICS)
	for _, f in snap.fighters do
		local entry = b.bots[f.key]
		if entry and entry.mode == "Advance" and BattleTactics.engages(f, snap, TACTICS) then
			entry.mode = "Engage"
			f.mode = "Engage"
		end
	end
	b.tacs = BattleTactics.plan(snap, TACTICS, BATTLE.Spacing)
end

local battleAsked: { [Player]: number } = {}
BattleRemote.OnServerEvent:Connect(function(player, kind, value)
	local t = os.clock()
	if t - (battleAsked[player] or -math.huge) < BATTLE.Cooldown then
		return notice(player, "Too quick: try again in a moment")
	end
	battleAsked[player] = t
	if kind == "Start" then
		local size = if typeof(value) == "number" and value == value then math.floor(value) else BATTLE.TeamSize
		size = math.clamp(size, BATTLE.MinTeamSize, BATTLE.MaxTeamSize)
		if not battleTemplate then
			return notice(player, `No battle: the training dummy {BATTLE.Template} is missing`)
		end
		startBattle(size, player)
		notice(player, `Battle started: {size} a side`)
	elseif kind == "Stop" then
		if battle then
			stopBattle()
			notice(player, "Battle stopped")
		end
	elseif kind == "Join" then
		joinBattle(player, value)
	elseif kind == "Leave" then
		leaveBattle(player)
	end
end)

-- a joined player comes back on their side's line after every respawn
local function onBattlePlayer(player: Player)
	player.CharacterAdded:Connect(function(character)
		task.defer(function()
			local b = battle
			if b and b.players[player] and character.Parent then
				character:WaitForChild("HumanoidRootPart", 5)
				if battle == b and player.Character == character then
					placeInBattle(b, player, character)
				end
			end
		end)
	end)
end
Players.PlayerAdded:Connect(onBattlePlayer)
for _, player in Players:GetPlayers() do
	onBattlePlayer(player)
end
Players.PlayerRemoving:Connect(function(player)
	battleAsked[player] = nil
	leaveBattle(player, true)
end)
publishBattle()

local function duelStatus(): { [string]: any }
	local d = duel
	local ground = workspace:FindFirstChild("TrainingGround")
	local score = ground and ground:GetAttribute("BotDuelScore")
	local out: { [string]: any } = {
		running = d ~= nil,
		a = if d then d.a.Name else nil,
		b = if d then d.b.Name else nil,
		score = if typeof(score) == "string" then score else "",
	}
	if d then
		out.scoreA, out.scoreB = d.scoreA, d.scoreB
		out.level, out.levelB = d.level, d.levelB
		out.rounds = table.clone(d.rounds)
		out.elapsed = now() - d.startedAt
		local stats = {}
		for _, model in { d.a, d.b } do
			local info = infos[model]
			if info and info.bot then
				stats[model.Name] = table.clone(info.bot.stats)
			end
		end
		out.stats = stats
	end
	return out
end

local function controlFunction(): BindableFunction
	local existing = ServerScriptService:FindFirstChild("BladesBotControl")
	if existing and existing:IsA("BindableFunction") then
		return existing
	end
	local f = Instance.new("BindableFunction")
	f.Name = "BladesBotControl"
	f.Parent = ServerScriptService
	return f
end
controlFunction().OnInvoke = function(command: any, nameA: any, nameB: any, extra: any)
	if command == "Start" then
		local a, b = findDummy(nameA), findDummy(nameB)
		if not a or not b or a == b then
			local out = duelStatus()
			out.error = "Start needs the names of two different dummies"
			return out
		end
		stopBattle()
		endDuel()
		a:SetAttribute("BotOpponent", b.Name)
		b:SetAttribute("BotOpponent", a.Name)
		-- extra = { a = level, b = level }: each bot's difficulty (optional)
		local levels = if type(extra) == "table" then extra else {}
		local function levelOf(v: any): string?
			return if typeof(v) == "string" and D.Levels and D.Levels[v] then v else nil
		end
		beginDuel(a, b, nil, levelOf(levels.a), levelOf(levels.b)) -- the queued reconcile then finds this pair running
		return duelStatus()
	elseif command == "Challenge" then
		-- (dummyName, player, level?): that dummy duels the player at a
		-- Config.Dummy.Levels difficulty (Dummy.ChallengeLevel by default)
		local level = if typeof(extra) == "string" and D.Levels and D.Levels[extra] then extra else D.ChallengeLevel
		local a = findDummy(nameA)
		local player = if typeof(nameB) == "Instance" and nameB:IsA("Player") then nameB else nil
		local char = player and player.Character
		if not a or not player or not char or not alive(char) or not char:FindFirstChild("HumanoidRootPart") then
			local out = duelStatus()
			out.error = "Challenge needs a dummy's name and a living player"
			return out
		end
		stopBattle()
		endDuel()
		for _, model in CollectionService:GetTagged("Combatant") do
			if model:GetAttribute("BotOpponent") ~= nil then
				model:SetAttribute("BotOpponent", nil)
			end
		end
		beginDuel(a, char, player, level)
		return duelStatus()
	elseif command == "Stop" then
		endDuel()
		for _, model in CollectionService:GetTagged("Combatant") do
			if model:GetAttribute("BotOpponent") ~= nil then
				model:SetAttribute("BotOpponent", nil)
			end
		end
		return duelStatus()
	elseif command == "Status" then
		return duelStatus()
	end
	local out = duelStatus()
	out.error = `unknown command {tostring(command)}`
	return out
end

RunService.Heartbeat:Connect(function(dt)
	local t = now()
	battleStep(t, dt)
	for _, model in CollectionService:GetTagged("Combatant") do
		if not model:IsA("Model") or not alive(model) then
			continue
		end
		if Ragdoll.isDown(model) then
			-- on the ground, out of the fight; a duel bot still runs the round
			-- pause (duelThink's "Pause" phase), whose reset stands it up
			local i, d, r = infos[model], duel, model:FindFirstChild("HumanoidRootPart")
			if i and i.bot and d and d.phase == "Pause" and r and r:IsA("BasePart") then
				duelThink(model, i, r, t, dt)
			end
			continue
		end
		local info = infoOf(model)
		local s = info.rules
		Rules.tick(s, t, info.P)
		DebugBus.fighterTick(model, s, t, info.P) -- debug menu cheats and forced states; a no-op in play
		local root = model:FindFirstChild("HumanoidRootPart") :: BasePart?
		if model:GetAttribute("IsDummy") then
			if root then
				if battle and battle.bots[model] then
					battleThink(model, info, root, t, dt)
				elseif info.bot then
					duelThink(model, info, root, t, dt)
				else
					think(model, info, root, t, dt)
				end
				sweepDummy(model, info, root, t)
			end
		elseif root then
			-- yaw travelled since the current attack began, for the turn check
			local kind = Rules.kindOf(s.action, info.P)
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
			stepWalk(model, info, root, t, dt)
		end
		publish(model, info)
	end
end)
