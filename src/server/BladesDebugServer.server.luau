--!strict
-- Debug menu, server half. Only Studio sessions and the place's creator (the
-- owner, for a group game) may use it, and every command checks its
-- arguments. Creates ReplicatedStorage.Blades.DebugRemotes:
--   Subscribe  RemoteEvent     client -> server (on: boolean): receive hit
--              validation reports
--   Report     RemoteEvent     server -> client: one table per hit claim the
--              server validated
--   Plans      RemoteEvent     client -> server (on: boolean): receive bot
--              plans (the combat log records); server -> client (model,
--              record): one per swing a bot dragged or accelerated, the
--              DebugBus.botManip record as BladesServer made it
--   Dummy      RemoteEvent     client -> server (command, model?, value?), the
--              Fighters tab: ("AutoAttack", dummy, on) / ("Repeat", dummy,
--              action or "") / ("Heal", dummy) / ("HealAll") /
--              ("Armor", model, set; "" = none; BladesArmor) /
--              ("Weapon", model, name); model = a dummy or the sender's own
--              character (a player keeps the weapon across respawns)
--   Bots       RemoteFunction  (command, nameA?, nameB?, levelA?, levelB?) ->
--              { ok, error?, status? }: Start / Challenge / Stop / Status of a
--              bot duel, relayed to the bot AI's ServerScriptService.BladesBotControl
--   Tool       RemoteFunction  (command, target?, value?) -> { ok, error?,
--              note? } (note: what was only partly done), the Tools tab. A
--              fighter is the sender's own character or a dummy; argument
--              checks and the maths are in BladesDebugTools.
--     God (fighter, on)         blows deal no damage (hit, flinch and the
--                               feedback as normal); attribute DebugGod
--     InfStamina (fighter, on)  stamina topped up every Heartbeat (no disarm
--                               from parrying); attribute DebugInfStamina
--     Heal (fighter)            full health; a dummy also stands up
--     Kill (fighter, limb?)     a player dies (ragdoll, respawn); a dummy
--                               drops for Config.Ragdoll.DownTime. limb: a
--                               BladesDebugTools.CUTS name severed first
--     Drain (fighter)           stamina to 0 (and InfStamina off)
--     Force (fighter, kind)     "Stun" (parried) / "Flinch" wait for the next
--                               attack's release / windup, at most
--                               BladesDebugTools.ARM_TIME s (attribute
--                               DebugArmed, e.g. "Flinch,Stun"); "Disarm"
--                               happens at once. Each is made with
--                               CombatRules' own function and sent as the
--                               Feedback the real event sends.
--     Respawn ()                the sender's character respawns
--     Defend (dummy, on)        attribute AutoDefend
--     Face (dummy, on)          attribute FaceTarget
--     Bring (dummy, studs)      2..30 studs in front of the sender, facing them
--     Reset (dummy)             stands up, full health, fresh combat state,
--                               back where it stood before its first Bring;
--                               AutoAttack / AutoDefend / FaceTarget off,
--                               DebugRepeat, god, infinite stamina and
--                               forced states cleared
--     ResetAll ()               every dummy Reset, the sender's own cheats off
--     Kill and Bring refuse a dummy that a duel or a battle drives; Reset of
--     one clears its attributes and cheats only.
--   Tune       made by ReplicatedStorage.Blades.Tuning.serve (the live Config
--              tuner), when that module exists
-- A player's god mode and infinite stamina belong to the player: they are put
-- back on every new character and dropped when the player leaves.
-- The server-side DebugBus hooks are filled only while needed: serverHit /
-- serverReject while someone is subscribed to reports, botManip while someone
-- is subscribed to bot plans, dummyAction once a dummy has had a forced
-- attack, hitDamage while a fighter has god mode, and fighterTick while a
-- fighter has infinite stamina or a forced state waiting.

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Blades = ReplicatedStorage:WaitForChild("Blades")
local Config = require(Blades:WaitForChild("Config")) :: any
local SwingMath = require(Blades:WaitForChild("SwingMath")) :: any
local Weapons = require(Blades:WaitForChild("Weapons")) :: any
local Rules = require(Blades:WaitForChild("CombatRules")) :: any
local BotBrain = require(Blades:WaitForChild("BotBrain")) :: any
local DebugBus = require(Blades:WaitForChild("DebugBus"))
local Armor = require(ServerScriptService:WaitForChild("BladesArmor"))
local Ragdoll = require(ServerScriptService:WaitForChild("BladesRagdoll"))
local Dismember = require(ServerScriptService:WaitForChild("BladesDismember")) :: any
local Tools = require(ServerScriptService:WaitForChild("BladesDebugTools")) :: any
local FeedbackRemote = Blades:WaitForChild("Remotes"):WaitForChild("Feedback") :: RemoteEvent

local function ensureFolder(): Instance
	local f = Blades:FindFirstChild("DebugRemotes")
	if not f then
		f = Instance.new("Folder")
		f.Name = "DebugRemotes"
		f.Parent = Blades
	end
	return f :: Instance
end
local folder = ensureFolder()

local function remote(name: string): RemoteEvent
	local r = folder:FindFirstChild(name)
	if not r then
		r = Instance.new("RemoteEvent")
		r.Name = name
		r.Parent = folder
	end
	return r :: RemoteEvent
end
local SubscribeRemote = remote("Subscribe")
local ReportRemote = remote("Report")
local DummyRemote = remote("Dummy")
local PlansRemote = remote("Plans")

local function remoteFunction(name: string): RemoteFunction
	local r = folder:FindFirstChild(name)
	if r and not r:IsA("RemoteFunction") then
		r:Destroy()
		r = nil
	end
	if not r then
		r = Instance.new("RemoteFunction")
		r.Name = name
		r.Parent = folder
	end
	return r :: RemoteFunction
end
local BotsRemote = remoteFunction("Bots")
local ToolRemote = remoteFunction("Tool")

local allowed: { [Player]: boolean } = {}
local function isAllowed(player: Player): boolean
	local known = allowed[player]
	if known ~= nil then
		return known
	end
	local ok = false
	if RunService:IsStudio() then
		ok = true
	elseif game.CreatorType == Enum.CreatorType.User then
		ok = player.UserId == game.CreatorId
	else
		local success, rank = pcall(player.GetRankInGroup, player, game.CreatorId)
		ok = success and rank >= 255
	end
	allowed[player] = ok
	return ok
end

-- Hit reports -------------------------------------------------------------------
local subscribers: { [Player]: boolean } = {}
local pending: { [Player]: { { [string]: any } } } = {}

local function send(record: { [string]: any })
	for player in subscribers do
		ReportRemote:FireClient(player, record)
	end
end

-- Snapshot of what the server sees as the claim arrives. The combat script's
-- own checks run straight after, in the same resumption; a rejection marks
-- the record through serverReject, and the record is sent once they finish.
-- The blade is the attacker's own weapon: its hitting line (Weapons.geometry)
-- on that weapon's timing of the action.
local function onServerHit(player: Player, seq: any, target: any, partName: any)
	local now = workspace:GetServerTimeNow()
	local character = player.Character
	local record: { [string]: any } = {
		seq = seq,
		attacker = character,
		target = target,
		partName = partName,
		serverTime = now,
		result = "Passed",
	}
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if character and root and root:IsA("BasePart") then
		record.attackerRoot = root.CFrame
		local action = character:GetAttribute("BladeAction")
		local start = character:GetAttribute("BladeStart")
		if typeof(action) == "string" and typeof(start) == "number" then
			local elapsed = now - start
			local pitch = character:GetAttribute("LookPitch")
			local eye = SwingMath.eyeFromRoot(root.CFrame, if typeof(pitch) == "number" then pitch else 0)
			local weapon = Weapons.of(character)
			local g = Weapons.geometry(weapon)
			local pose, phase, progress = SwingMath.poseAt(action, elapsed, weapon)
			local sword = eye * pose
			record.action = action
			record.weapon = weapon
			record.elapsed = elapsed
			record.phase = phase
			record.progress = progress
			record.bladeBase = sword * Vector3.new(0, g.edge, -g.base)
			record.bladeTip = sword * Vector3.new(0, g.edge, -g.tip)
		end
	end
	if typeof(target) == "Instance" and target:IsA("Model") then
		local part = typeof(partName) == "string" and target:FindFirstChild(partName)
		if part and part:IsA("BasePart") then
			record.partPosition = part.Position
		end
		local tRoot = target:FindFirstChild("HumanoidRootPart")
		if tRoot and tRoot:IsA("BasePart") then
			record.targetRoot = tRoot.CFrame
		end
	end
	local list = pending[player]
	if not list then
		list = {}
		pending[player] = list
	end
	table.insert(list, record)
	task.defer(function()
		local i = table.find(list, record)
		if i then
			table.remove(list, i)
		end
		if #list == 0 and pending[player] == list then
			pending[player] = nil
		end
		send(record)
	end)
end

local function onServerReject(player: Player?, reason: any)
	local list = player and pending[player]
	local record = list and list[#list]
	if record and record.result ~= "Rejected" then
		record.result = "Rejected"
		record.reason = tostring(reason)
	end
end

local function refreshReportHooks()
	if next(subscribers) then
		DebugBus.serverHit = onServerHit
		DebugBus.serverReject = onServerReject
	else
		DebugBus.serverHit = DebugBus.noop
		DebugBus.serverReject = DebugBus.noop
		table.clear(pending)
	end
end

SubscribeRemote.OnServerEvent:Connect(function(player, on)
	if not isAllowed(player) then
		return
	end
	subscribers[player] = if on == true then true else nil
	refreshReportHooks()
end)

-- Bot plans ---------------------------------------------------------------------
-- What a bot planned for each swing it dragged or accelerated, for the combat
-- log's BOTPLAN line (DebugManip.planText): BladesServer hands the record to
-- DebugBus.botManip, hooked only while someone's log records.
local planSubscribers: { [Player]: boolean } = {}

local function onBotManip(model: any, record: any)
	if typeof(model) ~= "Instance" or type(record) ~= "table" then
		return
	end
	for player in planSubscribers do
		PlansRemote:FireClient(player, model, record)
	end
end

local function refreshPlanHook()
	DebugBus.botManip = if next(planSubscribers) then onBotManip else DebugBus.noop
end

PlansRemote.OnServerEvent:Connect(function(player, on)
	if not isAllowed(player) then
		return
	end
	planSubscribers[player] = if on == true then true else nil
	refreshPlanHook()
end)

Players.PlayerRemoving:Connect(function(player)
	subscribers[player] = nil
	planSubscribers[player] = nil
	allowed[player] = nil
	pending[player] = nil
	refreshReportHooks()
	refreshPlanHook()
end)

-- Dummy controls ------------------------------------------------------------------
-- A dummy with the DebugRepeat attribute (an action name) attacks with that
-- action every time it attacks; setting it also switches AutoAttack on.
local function forcedAction(dummy: Model): string?
	local action = dummy:GetAttribute("DebugRepeat")
	if typeof(action) == "string" and Config.Actions[action] then
		return action
	end
	return nil
end

local function isDummy(model: any): boolean
	return typeof(model) == "Instance"
		and model:IsA("Model")
		and CollectionService:HasTag(model, "Combatant")
		and model:GetAttribute("IsDummy") == true
end

local function heal(dummy: Model)
	Ragdoll.up(dummy) -- a dummy lying down stands up whole
	local hum = dummy:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.Health = hum.MaxHealth
	end
end

DummyRemote.OnServerEvent:Connect(function(player, command, dummy, value)
	if not isAllowed(player) or typeof(command) ~= "string" then
		return
	end
	if command == "Weapon" then
		-- ("Weapon", model, name): a dummy or the sender's own character takes
		-- up a Config.Weapons weapon; a player keeps it across respawns
		if not (isDummy(dummy) or (dummy ~= nil and dummy == player.Character)) then
			return
		end
		if typeof(value) == "string" and Config.Weapons and Config.Weapons[value] then
			dummy:SetAttribute("Weapon", value)
			if dummy == player.Character then
				player:SetAttribute("Weapon", value)
			end
		end
		return
	end
	if command == "Armor" then
		-- a dummy, or the sender's own character; nothing else
		if not (isDummy(dummy) or (dummy ~= nil and dummy == player.Character)) then
			return
		end
		if value == "" or value == nil then
			Armor.unequip(dummy)
		elseif typeof(value) == "string" and Config.Armor and Config.Armor[value] then
			Armor.equip(dummy, value)
		end
		return
	end
	if command == "HealAll" then
		for _, model in CollectionService:GetTagged("Combatant") do
			if isDummy(model) then
				heal(model)
			end
		end
		return
	end
	if not isDummy(dummy) then
		return
	end
	if command == "AutoAttack" then
		dummy:SetAttribute("AutoAttack", value == true)
	elseif command == "Repeat" then
		if typeof(value) == "string" and Config.Actions[value] then
			dummy:SetAttribute("DebugRepeat", value)
			dummy:SetAttribute("AutoAttack", true)
			DebugBus.dummyAction = forcedAction
		else
			dummy:SetAttribute("DebugRepeat", nil)
		end
	elseif command == "Heal" then
		heal(dummy)
	end
end)

-- Bot duels -----------------------------------------------------------------------
-- The bot AI creates ServerScriptService.BladesBotControl, a BindableFunction:
-- Invoke("Start", nameA, nameB) / Invoke("Stop") / Invoke("Status") ->
-- { running, a, b, score }. This only relays to it, never waits on it for
-- long, and copes with it not being there (yet).
local BOT_CONTROL = "BladesBotControl"
local CONTROL_WAIT = 2 -- seconds to wait for the bot AI to create it
local INVOKE_TIMEOUT = 5 -- seconds to wait for it to answer

local function botControl(): BindableFunction?
	local c = ServerScriptService:FindFirstChild(BOT_CONTROL) or ServerScriptService:WaitForChild(BOT_CONTROL, CONTROL_WAIT)
	if c and c:IsA("BindableFunction") then
		return c
	end
	return nil
end

-- (true, results...) or (false, error text)
local function callControl(...: any): (boolean, any, any)
	local control = botControl()
	if not control then
		return false, "bot AI not loaded (no ServerScriptService." .. BOT_CONTROL .. ")"
	end
	local args = table.pack(...)
	local reply: any = nil
	task.spawn(function()
		reply = table.pack(pcall(control.Invoke, control, table.unpack(args, 1, args.n)))
	end)
	local deadline = os.clock() + INVOKE_TIMEOUT
	while not reply and os.clock() < deadline do
		task.wait()
	end
	if not reply then
		return false, string.format("bot AI did not answer %s within %d s", tostring(args[1]), INVOKE_TIMEOUT)
	end
	if not reply[1] then
		return false, "bot AI error: " .. tostring(reply[2])
	end
	return true, reply[2], reply[3]
end

-- only plain values cross the remote: instances become their names
local function plain(v: any, depth: number): any
	local t = typeof(v)
	if t == "string" or t == "number" or t == "boolean" then
		return v
	elseif t == "Instance" then
		return v.Name
	elseif t == "table" and depth > 0 then
		local out = {}
		for k, x in v do
			if type(k) == "string" or type(k) == "number" then
				out[k] = plain(x, depth - 1)
			end
		end
		return out
	end
	return nil
end

local function statusOf(raw: any): { [string]: any }
	if type(raw) ~= "table" then
		return { running = false }
	end
	return { running = raw.running == true, a = plain(raw.a, 0), b = plain(raw.b, 0), score = plain(raw.score, 2) }
end

local function dummyNamed(name: any): Model?
	if typeof(name) ~= "string" then
		return nil
	end
	for _, model in CollectionService:GetTagged("Combatant") do
		if model.Name == name and isDummy(model) then
			return model
		end
	end
	return nil
end

-- a refusal from the bot AI: Start returning false (plus a reason) or { ok = false, ... }
local function refusal(result: any, detail: any): string?
	if result == false then
		return "bot AI refused: " .. tostring(detail or "no reason given")
	end
	if type(result) == "table" and result.ok == false then
		return "bot AI refused: " .. tostring(result.error or result.reason or detail or "no reason given")
	end
	return nil
end

local function withStatus(): { [string]: any }
	local ok, raw = callControl("Status")
	if not ok then
		return { ok = false, error = raw }
	end
	return { ok = true, status = statusOf(raw) }
end

BotsRemote.OnServerInvoke = function(player: Player, command: any, nameA: any, nameB: any, levelA: any, levelB: any): { [string]: any }
	if not isAllowed(player) then
		return { ok = false, error = "not allowed" }
	end
	if command == "Status" then
		return withStatus()
	elseif command == "Start" then
		if not dummyNamed(nameA) or not dummyNamed(nameB) then
			return { ok = false, error = string.format("no such dummies: %s, %s", tostring(nameA), tostring(nameB)) }
		end
		if nameA == nameB then
			return { ok = false, error = "pick two different dummies" }
		end
		-- each bot's difficulty level name, if the panel sent one (the bot AI checks them)
		local levels = { a = if typeof(levelA) == "string" then levelA else nil, b = if typeof(levelB) == "string" then levelB else nil }
		local ok, result, detail = callControl("Start", nameA, nameB, levels)
		if not ok then
			return { ok = false, error = result }
		end
		local refused = refusal(result, detail)
		if refused then
			return { ok = false, error = refused }
		end
		local now = withStatus()
		return { ok = true, status = now.status }
	elseif command == "Challenge" then
		-- the named dummy duels the player who asked
		if not dummyNamed(nameA) then
			return { ok = false, error = string.format("no such dummy: %s", tostring(nameA)) }
		end
		-- nameB carries the difficulty level's name here (the bot AI checks it)
		local ok, result, detail = callControl("Challenge", nameA, player, if typeof(nameB) == "string" then nameB else nil)
		if not ok then
			return { ok = false, error = result }
		end
		local refused = refusal(result, detail)
		if refused then
			return { ok = false, error = refused }
		end
		local now = withStatus()
		return { ok = true, status = now.status }
	elseif command == "Stop" then
		local ok, result, detail = callControl("Stop")
		if not ok then
			return { ok = false, error = result }
		end
		local refused = refusal(result, detail)
		if refused then
			return { ok = false, error = refused }
		end
		local now = withStatus()
		return { ok = true, status = now.status }
	end
	return { ok = false, error = "unknown command " .. tostring(command) }
end

-- Tools ---------------------------------------------------------------------------
-- Cheats and forced states live in these tables, keyed by the fighter's
-- model; the attributes only show them. A model leaves every table when it is
-- destroyed or (a player's character) removed.
local god: { [Model]: boolean } = {}
local infinite: { [Model]: boolean } = {}
local forcedOps: { [Model]: { [string]: number } } = {} -- kind -> when it stops waiting
local homes: { [Model]: CFrame } = {} -- a dummy's root before its first Bring
local cheats: { [Player]: { [string]: boolean } } = {} -- a player's own God / InfStamina
local watching: { [Model]: RBXScriptConnection } = {}
local broken: { [string]: boolean } = {} -- hooks switched off after an error
local ROOT_HEIGHT = BotBrain.RootHeight or 3

local function rootOf(model: Instance?): BasePart?
	local root = model and model:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root else nil
end

local function humanoidOf(model: Instance?): Humanoid?
	return if model then model:FindFirstChildOfClass("Humanoid") else nil
end

-- Hooks ------------------------------------------------------------------------------
local refreshToolHooks: () -> ()

local function hookFailed(name: string, err: any)
	if not broken[name] then
		broken[name] = true
		warn(`[BladesDebug] the {name} hook failed and stays off until the server restarts: {err}`)
	end
	DebugBus[name] = DebugBus.noop
end

local function onHitDamage(_attacker: any, target: any, _damage: any): number?
	return if god[target] then 0 else nil
end

-- A forced state or stamina change that is due, made to the rules state
-- BladesServer publishes straight after this Heartbeat's hook.
local function applyOp(model: Model, kind: string, s: any, t: number, P: any)
	if kind == "Drain" then
		Tools.drain(s, t, P)
	elseif kind == "Fresh" then
		Tools.renew(s, t, P, Rules)
	elseif Tools.force(kind, s, t, P, Rules) then
		local root = rootOf(model)
		local at = if root then root.Position else model:GetPivot().Position
		FeedbackRemote:FireAllClients(Tools.FORCED[kind], model, model, 0, at)
	end
end

local function tickFighter(model: Model, s: any, t: number, P: any)
	local ops = forcedOps[model]
	if ops then
		local changed = false
		for kind, expires in ops do
			if t > expires then
				ops[kind] = nil
				changed = true
			elseif Tools.due(kind, s, t, P, Rules) then
				ops[kind] = nil
				changed = true
				applyOp(model, kind, s, t, P)
			end
		end
		if changed then
			if next(ops) == nil then
				forcedOps[model] = nil
			end
			model:SetAttribute(Tools.ARMED_ATTRIBUTE, Tools.armedText(forcedOps[model]))
			refreshToolHooks()
		end
	end
	if infinite[model] then
		Tools.refill(s, t, P, Rules)
	end
end

local function onFighterTick(model: any, s: any, t: any, P: any)
	local ok, err = pcall(tickFighter, model, s, t, P)
	if not ok then
		hookFailed("fighterTick", err)
	end
end

function refreshToolHooks()
	if next(god) ~= nil and not broken.hitDamage then
		DebugBus.hitDamage = onHitDamage
	else
		DebugBus.hitDamage = DebugBus.noop
	end
	if (next(infinite) ~= nil or next(forcedOps) ~= nil) and not broken.fighterTick then
		DebugBus.fighterTick = onFighterTick
	else
		DebugBus.fighterTick = DebugBus.noop
	end
end

-- State per fighter -------------------------------------------------------------------
local function forget(model: Model?)
	if not model then
		return
	end
	god[model], infinite[model], forcedOps[model], homes[model] = nil, nil, nil, nil
	local conn = watching[model]
	if conn then
		conn:Disconnect()
		watching[model] = nil
	end
	refreshToolHooks()
end

local function watch(model: Model)
	if not watching[model] then
		watching[model] = model.Destroying:Connect(function()
			forget(model)
		end)
	end
end

local function setFlag(model: Model, flag: string, on: boolean)
	local set = if flag == "God" then god else infinite
	set[model] = if on then true else nil
	model:SetAttribute(Tools.FLAGS[flag], if on then true else nil)
	if on then
		watch(model)
	end
	refreshToolHooks()
end

-- A forced state (or "Drain" / "Fresh") for the fighter's next Heartbeats.
local function arm(model: Model, kind: string)
	local ops = forcedOps[model]
	if not ops then
		ops = {}
		forcedOps[model] = ops
	end
	-- a fresh state waits out a dummy's time on the ground
	local life = if kind == "Fresh" then Config.Ragdoll.DownTime + Tools.ARM_TIME else Tools.ARM_TIME
	ops[kind] = workspace:GetServerTimeNow() + life
	model:SetAttribute(Tools.ARMED_ATTRIBUTE, Tools.armedText(ops))
	watch(model)
	refreshToolHooks()
end

local function disarmOps(model: Model)
	forcedOps[model] = nil
	model:SetAttribute(Tools.ARMED_ATTRIBUTE, nil)
	refreshToolHooks()
end

-- a player's own cheat: on the character now and on every one after it
local function setOwnFlag(player: Player, character: Model, flag: string, on: boolean)
	local c = cheats[player] or {}
	c[flag] = if on then true else nil
	cheats[player] = if next(c) ~= nil then c else nil
	setFlag(character, flag, on)
end

local function watchPlayer(player: Player)
	player.CharacterAdded:Connect(function(character)
		local c = cheats[player]
		if c then
			for flag in c do
				setFlag(character, flag, true)
			end
		end
	end)
	player.CharacterRemoving:Connect(forget)
end
Players.PlayerAdded:Connect(watchPlayer)
for _, player in Players:GetPlayers() do
	watchPlayer(player)
end
Players.PlayerRemoving:Connect(function(player)
	cheats[player] = nil
	forget(player.Character)
end)

-- Dummies -------------------------------------------------------------------------------
-- the bot AI's duel status (a dummy duelling a player has no BotOpponent)
local function duelNow(): any
	local ok, raw = callControl("Status")
	return if ok then raw else nil
end

local function busyReason(dummy: Model, duel: any): string?
	return Tools.busy(dummy.Name, {
		BattleTeam = dummy:GetAttribute("BattleTeam"),
		BotOpponent = dummy:GetAttribute("BotOpponent"),
	}, duel)
end

-- clients smooth a bot's motion; a jump in place must not be smoothed
local function markTeleport(model: Model)
	model:SetAttribute("MoveVelocity", Vector3.zero)
	model:SetAttribute("MoveTeleport", workspace:GetServerTimeNow())
end

-- the dummy's root to `cf`, standing it up first if it is down
local function placeDummy(dummy: Model, root: BasePart, cf: CFrame)
	if Ragdoll.isDown(dummy) then
		Ragdoll.up(dummy, cf)
	else
		dummy:PivotTo(cf * root.CFrame:ToObjectSpace(dummy:GetPivot()))
	end
	markTeleport(dummy)
end

local groundParams = RaycastParams.new()
groundParams.FilterType = Enum.RaycastFilterType.Exclude

-- the ground under (x, z), searched from a little above the player's root
local function groundUnder(x: number, z: number, near: number): number?
	local skip: { Instance } = { Dismember.folder() }
	for _, tag in { "Combatant", "SeveredLimb", "DroppedWeapon" } do
		for _, inst in CollectionService:GetTagged(tag) do
			table.insert(skip, inst)
		end
	end
	groundParams.FilterDescendantsInstances = skip
	local hit = workspace:Raycast(Vector3.new(x, near + 4, z), Vector3.new(0, -24, 0), groundParams)
	return if hit then hit.Position.Y else nil
end

local function bring(player: Player, dummy: Model, distance: number): string?
	local busy = busyReason(dummy, duelNow())
	if busy then
		return dummy.Name .. " is " .. busy
	end
	local mine, root = rootOf(player.Character), rootOf(dummy)
	if not mine or not root then
		return "no HumanoidRootPart"
	end
	local from = mine.CFrame
	local guess = Tools.bringSpot(from, distance, nil, ROOT_HEIGHT)
	local spot = Tools.bringSpot(from, distance, groundUnder(guess.X, guess.Z, from.Y), ROOT_HEIGHT)
	if not homes[dummy] then
		homes[dummy] = root.CFrame
		watch(dummy)
	end
	placeDummy(dummy, root, spot)
	return nil
end

-- duel: duelNow(), fetched once by the caller
local function resetDummy(dummy: Model, duel: any): string?
	setFlag(dummy, "God", false)
	setFlag(dummy, "InfStamina", false)
	disarmOps(dummy)
	for _, entry in Tools.RESET do
		dummy:SetAttribute(entry.name, entry.value)
	end
	local busy = busyReason(dummy, duel)
	if busy then
		return dummy.Name .. " is " .. busy .. ": only its attributes were reset"
	end
	local home = homes[dummy]
	homes[dummy] = nil
	local root = rootOf(dummy)
	if home and root then
		placeDummy(dummy, root, home)
	else
		Ragdoll.up(dummy)
	end
	local hum = humanoidOf(dummy)
	if hum then
		hum.Health = hum.MaxHealth
	end
	arm(dummy, "Fresh") -- idle, full stamina, not disarmed
	return nil
end

-- Commands ------------------------------------------------------------------------------
-- the fighter a command names: the sender's own character or a dummy
local function fighterOf(player: Player, target: any): (Model?, boolean)
	local character = player.Character
	if character and target == character then
		return character, true
	end
	if isDummy(target) then
		return target :: Model, false
	end
	return nil, false
end

local FIGHTER_COMMANDS: { [string]: boolean } = { God = true, InfStamina = true, Heal = true, Kill = true, Drain = true, Force = true }
local DUMMY_COMMANDS: { [string]: boolean } = { Defend = true, Face = true, Bring = true, Reset = true }
local DUMMY_SWITCHES: { [string]: string } = { Defend = "AutoDefend", Face = "FaceTarget" }

-- returns an error text (nil when it was done) and a note on what was done
local function runTool(player: Player, command: string, target: any, value: any): (string?, string?)
	if command == "Respawn" then
		player:LoadCharacter()
		return nil
	elseif command == "ResetAll" then
		local duel = duelNow()
		local notes = {}
		for _, model in CollectionService:GetTagged("Combatant") do
			if isDummy(model) then
				local note = resetDummy(model, duel)
				if note then
					table.insert(notes, note)
				end
			end
		end
		cheats[player] = nil
		local character = player.Character
		if character then
			setFlag(character, "God", false)
			setFlag(character, "InfStamina", false)
			disarmOps(character)
		end
		return nil, if #notes > 0 then table.concat(notes, "; ") else nil
	end

	if FIGHTER_COMMANDS[command] then
		local model, own = fighterOf(player, target)
		if not model then
			return "not your character or a dummy"
		end
		if command == "God" or command == "InfStamina" then
			local on = Tools.flag(value)
			if on == nil then
				return "expected true or false"
			end
			if own then
				setOwnFlag(player, model, command, on)
			else
				setFlag(model, command, on)
			end
			return nil
		elseif command == "Heal" then
			local hum = humanoidOf(model)
			if own then
				if not hum or hum.Health <= 0 then
					return "you are dead"
				end
			elseif not busyReason(model, duelNow()) then
				Ragdoll.up(model) -- stands up whole
			end
			if hum and (own or not Ragdoll.isDown(model)) then
				hum.Health = hum.MaxHealth
			end
			return nil
		elseif command == "Kill" then
			local hum = humanoidOf(model)
			if not hum or hum.Health <= 0 or Ragdoll.isDown(model) then
				return model.Name .. " is already down"
			end
			if not own then
				local busy = busyReason(model, duelNow())
				if busy then
					return model.Name .. " is " .. busy
				end
			end
			local root = rootOf(model)
			local mine = rootOf(player.Character)
			-- the blow comes from in front of a player, from the sender for a dummy
			local from = if own and root then root.Position + root.CFrame.LookVector * 3 elseif mine then mine.Position else nil
			local cut = Tools.cut(value)
			if cut then
				Dismember.sever(model, cut, "Strike", from, Config)
			end
			if own then
				hum.Health = 0 -- dies: the Died handler drops the body, the respawn follows
			else
				Ragdoll.down(model, from, Config, Config.Ragdoll.DownTime)
				arm(model, "Fresh") -- as a killing blow leaves it: idle once it stands
			end
			return nil
		elseif command == "Drain" then
			if own then
				setOwnFlag(player, model, "InfStamina", false)
			else
				setFlag(model, "InfStamina", false)
			end
			arm(model, "Drain")
			return nil
		elseif command == "Force" then
			local kind = Tools.forced(value)
			if not kind then
				return "expected Stun, Flinch or Disarm"
			end
			arm(model, kind)
			return nil
		end
	end

	if DUMMY_COMMANDS[command] then
		if not isDummy(target) then
			return "not a dummy"
		end
		local dummy = target :: Model
		if command == "Defend" or command == "Face" then
			local on = Tools.flag(value)
			if on == nil then
				return "expected true or false"
			end
			dummy:SetAttribute(DUMMY_SWITCHES[command], on)
			return nil
		elseif command == "Bring" then
			return bring(player, dummy, Tools.bringDistance(value))
		elseif command == "Reset" then
			return nil, resetDummy(dummy, duelNow())
		end
	end
	return "unknown command " .. command
end

ToolRemote.OnServerInvoke = function(player: Player, command: any, target: any, value: any): { [string]: any }
	if not isAllowed(player) then
		return { ok = false, error = "not allowed" }
	end
	if typeof(command) ~= "string" then
		return { ok = false, error = "no command" }
	end
	local ok, result, note = pcall(runTool, player, command, target, value)
	if not ok then
		warn(`[BladesDebug] Tool {command} failed: {result}`)
		return { ok = false, error = "server error: " .. tostring(result) }
	end
	if result then
		return { ok = false, error = result }
	end
	return { ok = true, note = note }
end

-- Config tuner ----------------------------------------------------------------------------
-- The server half of the live Config tuner lives with it in
-- ReplicatedStorage.Blades.Tuning (it makes DebugRemotes.Tune); a place
-- without that module simply has no tuner.
local tuningModule = Blades:WaitForChild("Tuning", 10)
if tuningModule and tuningModule:IsA("ModuleScript") then
	(require(tuningModule) :: any).serve(folder, isAllowed) -- DebugRemotes.Tune; see Tuning
end
