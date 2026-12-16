--!strict
-- Debug menu, server half. Only Studio sessions and the place's creator (the
-- owner, for a group game) may use it. Creates ReplicatedStorage.Blades.
-- DebugRemotes:
--   Subscribe  client -> server  (on: boolean) receive hit validation reports
--   Report     server -> client  one table per hit claim the server validated
--   Dummy      client -> server  (command, dummy?, value?) dummy controls;
--              ("Armor", model, set) puts Config.Armor set `set` ("" = none)
--              on a dummy or on the sender's own character (BladesArmor)
--   Bots       RemoteFunction (command, nameA?, nameB?) -> { ok, error?, status? }
--              Start / Stop / Status of a bot duel, relayed to the bot AI's
--              ServerScriptService.BladesBotControl
-- The server-side DebugBus hooks are filled only while someone is subscribed
-- (reports) or a dummy has a forced attack (dummyAction).

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Blades = ReplicatedStorage:WaitForChild("Blades")
local Config = require(Blades:WaitForChild("Config")) :: any
local SwingMath = require(Blades:WaitForChild("SwingMath")) :: any
local DebugBus = require(Blades:WaitForChild("DebugBus"))
local Armor = require(ServerScriptService:WaitForChild("BladesArmor"))
local Ragdoll = require(ServerScriptService:WaitForChild("BladesRagdoll"))

local swordAsset = ReplicatedStorage:WaitForChild("Assets"):WaitForChild("Longsword")
local BLADE_BASE = swordAsset:GetAttribute("BladeBase") :: number
local BLADE_TIP = swordAsset:GetAttribute("BladeTip") :: number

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
			local pose, phase, progress = SwingMath.poseAt(action, elapsed)
			local sword = eye * pose
			record.action = action
			record.elapsed = elapsed
			record.phase = phase
			record.progress = progress
			record.bladeBase = sword * Vector3.new(0, 0, -BLADE_BASE)
			record.bladeTip = sword * Vector3.new(0, 0, -BLADE_TIP)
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

Players.PlayerRemoving:Connect(function(player)
	subscribers[player] = nil
	allowed[player] = nil
	pending[player] = nil
	refreshReportHooks()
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
