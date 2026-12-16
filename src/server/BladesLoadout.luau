--!strict
-- What players ask for from the in-game menu (BladesMenu): a weapon or an
-- armour set for themselves or, where Config.Loadout allows, for a training
-- dummy; and their options, which are kept between visits.
--
-- Remotes (ReplicatedStorage.Blades.Remotes), client -> server:
--   Loadout  ("Weapon", target, weaponName) / ("Armor", target, setName)
--            target = a character Model, or nil for the sender's own;
--            setName "" = no armour. Nothing is sent back: the result is the
--            replicated Weapon / Armor attribute on the target.
--   Settings ("Save", { DirectionSensitivity = n, FieldOfView = n })
-- A player's own weapon and armour are also kept as Player attributes
-- (Weapon / Armor) and put back on every respawn; their options are Player
-- attributes DirectionSensitivity / FieldOfView, loaded from a data store
-- keyed by user id shortly after they join and saved when they change.

local CollectionService = game:GetService("CollectionService")
local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Blades = ReplicatedStorage:WaitForChild("Blades")
local Config = require(Blades:WaitForChild("Config")) :: any
local Weapons = require(Blades:WaitForChild("Weapons"))
local Armor = require(script.Parent:WaitForChild("BladesArmor"))

local Loadout = {}

Loadout.Options = { "DirectionSensitivity", "FieldOfView" }
local STORE = "BladesSettings1"
local SAVE_EVERY = 30 -- seconds between writes of a player's changed options, at most

-- The options in `given` that are known numbers, clamped to their Config
-- range (Config.Options); anything else is left out.
function Loadout.clampSettings(given: any, P: any): { [string]: number }
	local out = {}
	if type(given) ~= "table" or type(P.Options) ~= "table" then
		return out
	end
	for _, name in Loadout.Options do
		local range, value = P.Options[name], given[name]
		if type(range) == "table" and type(value) == "number" and value == value then
			out[name] = math.clamp(value, range.Min, range.Max)
		end
	end
	return out
end

-- The model a request may change: the actor's own character (also for nil),
-- or a living training dummy when Config.Loadout.Dummies is on. nil: refused.
function Loadout.target(own: Model?, asked: any, P: any): Model?
	if asked == nil or asked == own then
		return own
	end
	if typeof(asked) ~= "Instance" or not asked:IsA("Model") then
		return nil
	end
	local dummies = type(P.Loadout) == "table" and P.Loadout.Dummies == true
	if dummies and asked:GetAttribute("IsDummy") == true and CollectionService:HasTag(asked, "Combatant") then
		return asked
	end
	return nil
end

-- Carries out one request. own = the actor's character; keep = where the
-- actor's own choices are remembered (their Player), if anywhere. Returns
-- whether anything was applied.
function Loadout.apply(own: Model?, keep: Instance?, what: any, asked: any, value: any, P: any): boolean
	local model = Loadout.target(own, asked, P)
	if not model or not model.Parent then
		return false
	end
	local mine = model == own
	if what == "Weapon" then
		if type(value) ~= "string" or not P.Weapons[value] then
			return false
		end
		model:SetAttribute(Weapons.Attribute, value)
		if mine and keep then
			keep:SetAttribute(Weapons.Attribute, value)
		end
		return true
	elseif what == "Armor" then
		local none = value == "" or value == nil
		if not none and (type(value) ~= "string" or type(P.Armor) ~= "table" or not P.Armor[value]) then
			return false
		end
		-- in a team battle one's own character wears the team's armour: the
		-- choice is only remembered, for when the battle is over
		local teamSet = if mine and keep then Loadout.teamArmor(keep:GetAttribute("BattleTeam"), P) else nil
		if not teamSet then
			if none then
				Armor.unequip(model)
			else
				Armor.equip(model, value)
			end
		end
		if mine and keep then
			keep:SetAttribute("Armor", if none then "" else value)
		end
		return true
	end
	return false
end

-- The armour set a team fights in (Config.Battle.Armor), or nil when `team`
-- is no team or its set is unknown.
function Loadout.teamArmor(team: any, P: any): string?
	local sets = type(P.Battle) == "table" and P.Battle.Armor
	local set = if typeof(team) == "string" and type(sets) == "table" then sets[team] else nil
	if type(set) == "string" and type(P.Armor) == "table" and P.Armor[set] then
		return set
	end
	return nil
end

-- The armour a player's character should wear: their team's while they fight
-- in a battle, else their own choice. nil: none.
function Loadout.wornArmor(chosen: any, team: any, P: any): string?
	local set = Loadout.teamArmor(team, P) or chosen
	if type(set) ~= "string" or set == "" or type(P.Armor) ~= "table" or not P.Armor[set] then
		return nil
	end
	return set
end

-- Running -------------------------------------------------------------------------

local function remote(name: string): RemoteEvent
	local remotes = Blades:WaitForChild("Remotes")
	local r = remotes:FindFirstChild(name)
	if not r then
		r = Instance.new("RemoteEvent")
		r.Name = name
		r.Parent = remotes
	end
	return r :: RemoteEvent
end

local lastAsk: { [Player]: number } = {}
local dirty: { [Player]: boolean } = {}
local savedAt: { [Player]: number } = {}
local store: DataStore? = nil
local storeTried = false

local function dataStore(): DataStore?
	if not storeTried then
		storeTried = true
		local ok, result = pcall(function()
			return DataStoreService:GetDataStore(STORE)
		end)
		if ok then
			store = result
		else
			warn("[Blades] options are not kept between visits here: " .. tostring(result))
		end
	end
	return store
end

local function key(player: Player): string
	return "user_" .. player.UserId
end

local function setOptions(player: Player, values: { [string]: number })
	for name, value in values do
		player:SetAttribute(name, value)
	end
end

local function load(player: Player)
	local ds = dataStore()
	if not ds then
		return
	end
	local ok, saved = pcall(function()
		return ds:GetAsync(key(player))
	end)
	if not ok then
		warn("[Blades] could not load options: " .. tostring(saved))
		return
	end
	-- what the player changed while this was loading wins
	if player.Parent and not dirty[player] then
		setOptions(player, Loadout.clampSettings(saved, Config))
	end
end

local function save(player: Player)
	local ds = dataStore()
	if not ds or not dirty[player] then
		return
	end
	local values = {}
	for _, name in Loadout.Options do
		values[name] = player:GetAttribute(name)
	end
	dirty[player] = nil
	savedAt[player] = os.clock()
	local ok, err = pcall(function()
		ds:SetAsync(key(player), Loadout.clampSettings(values, Config), { player.UserId })
	end)
	if not ok then
		dirty[player] = true
		warn("[Blades] could not save options: " .. tostring(err))
	end
end

-- The armour a player chose (or their team's, in a battle) goes back on with
-- every new character (their weapon is put back by BladesServer).
local function dress(player: Player, character: Model)
	local set = Loadout.wornArmor(player:GetAttribute("Armor"), player:GetAttribute("BattleTeam"), Config)
	if not set then
		return
	end
	character:WaitForChild("HumanoidRootPart", 10)
	task.wait() -- let the rest of the rig arrive
	if character.Parent and player.Character == character then
		Armor.equip(character, set)
	end
end

local started = false
function Loadout.start()
	if started then
		return
	end
	started = true
	local cooldown = (Config.Loadout and Config.Loadout.Cooldown) or 0.2

	remote("Loadout").OnServerEvent:Connect(function(player, what, asked, value)
		local now = os.clock()
		if now - (lastAsk[player] or 0) < cooldown then
			return
		end
		lastAsk[player] = now
		local own = player.Character
		local hum = own and own:FindFirstChildOfClass("Humanoid")
		if not own or not hum or hum.Health <= 0 then
			return -- the dead choose nothing
		end
		Loadout.apply(own, player, what, asked, value, Config)
	end)

	remote("Settings").OnServerEvent:Connect(function(player, what, values)
		if what ~= "Save" then
			return
		end
		local clean = Loadout.clampSettings(values, Config)
		if next(clean) == nil then
			return
		end
		setOptions(player, clean)
		dirty[player] = true
		if os.clock() - (savedAt[player] or 0) >= SAVE_EVERY then
			task.spawn(save, player)
		end
	end)

	local function onPlayer(player: Player)
		task.spawn(load, player)
		player.CharacterAdded:Connect(function(character)
			dress(player, character)
		end)
		-- joining a battle puts on the team's armour; leaving it, one's own again
		player:GetAttributeChangedSignal("BattleTeam"):Connect(function()
			local character = player.Character
			if not character or not character.Parent then
				return
			end
			local set = Loadout.wornArmor(player:GetAttribute("Armor"), player:GetAttribute("BattleTeam"), Config)
			if set then
				Armor.equip(character, set)
			else
				Armor.unequip(character)
			end
		end)
		if player.Character then
			task.spawn(dress, player, player.Character)
		end
	end
	Players.PlayerAdded:Connect(onPlayer)
	for _, player in Players:GetPlayers() do
		onPlayer(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		save(player)
		lastAsk[player], dirty[player], savedAt[player] = nil, nil, nil
	end)
	game:BindToClose(function()
		for _, player in Players:GetPlayers() do
			save(player)
		end
	end)
	-- options changed and not yet written: write them now and then
	task.spawn(function()
		while true do
			task.wait(SAVE_EVERY)
			for _, player in Players:GetPlayers() do
				if dirty[player] then
					save(player)
				end
			end
		end
	end)
end

return Loadout
