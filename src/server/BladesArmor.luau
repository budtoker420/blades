--!strict
-- Armour: the pieces a combatant wears for its Armor attribute (Config.Armor).
--
-- The attribute is the truth: CombatRules reads it for damage (server) and
-- movement (server, and the owning client: it replicates). Only the server
-- writes it, through equip / unequip here; start() keeps the pieces on every
-- combatant in step with it, so a dummy given the attribute in Studio wears
-- its set from the start.
--
-- Assets: ReplicatedStorage.Blades.Armor.<Set> (Folder or Model) holds one
-- child per R6 limb it covers, named exactly after the limb (Head, Torso,
-- Left Arm, Right Arm, Left Leg, Right Leg): a Model or a single BasePart
-- whose pivot is authored at the limb's CFrame (identity offset). A missing
-- set or piece only warns, once: the armour still protects and slows, it is
-- just not drawn.
--
-- In the character: a Folder "Armor" (attribute Set = the set it shows) with
-- a clone of each piece, keeping its limb's name. Every BasePart in it is
-- welded to its limb (a WeldConstraint parented to the part), carries
-- ArmorLimb = the limb's name, and is Massless with CanCollide, CanQuery and
-- CanTouch off: blade rays never see armour, so hits and zones still come
-- from the limbs. BladesDismember follows that weld and ArmorLimb to throw a
-- severed limb's armour with it and to hide and restore it with the limb.
-- The local player's own pieces are hidden in first person with the rest of
-- the character (BladesClient mirrors each limb's LocalTransparencyModifier).

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Blades = ReplicatedStorage:WaitForChild("Blades")
local Config = require(Blades:WaitForChild("Config")) :: any
local Dismember = require(script.Parent:WaitForChild("BladesDismember"))

local Armor = {}

Armor.Attribute = "Armor" -- on the character: the set's name; absent = none
Armor.FolderName = "Armor" -- the character's folder of worn pieces
Armor.Limbs = { "Head", "Torso", "Left Arm", "Right Arm", "Left Leg", "Right Leg" }
-- Where the sets are looked up; nil = ReplicatedStorage.Blades.Armor (tests
-- point it at placeholder sets).
Armor.Assets = nil :: Instance?

local LIMB_SET: { [string]: boolean } = {}
for _, name in Armor.Limbs do
	LIMB_SET[name] = true
end

local warned: { [string]: boolean } = {}
local function warnOnce(key: string, text: string)
	if not warned[key] then
		warned[key] = true
		warn("[BladesArmor] " .. text)
	end
end

-- The set's name if Config.Armor has it, else nil.
local function known(setName: any): string?
	if type(setName) == "string" and type(Config.Armor) == "table" and Config.Armor[setName] then
		return setName
	end
	return nil
end

local function removePieces(character: Model)
	for _, child in character:GetChildren() do
		if child.Name == Armor.FolderName and child:IsA("Folder") then
			child:Destroy()
		end
	end
end

-- Clones one asset piece onto its limb.
local function attach(source: Instance, limb: BasePart, folder: Folder, setName: string)
	if not (source:IsA("Model") or source:IsA("BasePart")) then
		warnOnce(`{setName}/{source.Name}/class`, `{setName} armour piece {source.Name} is a {source.ClassName}, not a Model or BasePart; skipped`)
		return
	end
	local piece = source:Clone() :: PVInstance
	local parts: { BasePart } = {}
	if piece:IsA("BasePart") then
		table.insert(parts, piece :: any)
	end
	for _, d in piece:GetDescendants() do
		if d:IsA("BasePart") then
			table.insert(parts, d)
		elseif d:IsA("JointInstance") or d:IsA("WeldConstraint") or d:IsA("BaseScript") then
			d:Destroy() -- every part is welded straight to the limb below
		end
	end
	if #parts == 0 then
		warnOnce(`{setName}/{source.Name}/empty`, `{setName} armour piece {source.Name} has no parts`)
		piece:Destroy()
		return
	end
	piece:PivotTo(limb.CFrame)
	for _, p in parts do
		p.Massless = true
		p.CanCollide = false
		p.CanQuery = false -- blade rays and hit zones only ever see the limb
		p.CanTouch = false
		p:SetAttribute("ArmorLimb", limb.Name)
	end
	piece.Parent = folder
	for _, p in parts do
		local weld = Instance.new("WeldConstraint")
		weld.Name = "ArmorWeld"
		weld.Part0 = limb
		weld.Part1 = p
		weld.Parent = p
		p.Anchored = false
	end
	if limb:GetAttribute("Severed") then
		for _, p in parts do
			Dismember.setHidden(p, true) -- the limb is gone (a dummy regrows it with this on)
		end
	end
end

local function build(character: Model, setName: string)
	removePieces(character)
	local folder = Instance.new("Folder")
	folder.Name = Armor.FolderName
	folder:SetAttribute("Set", setName)
	local root = Armor.Assets or Blades:FindFirstChild("Armor")
	local set = root and root:FindFirstChild(setName)
	if not set then
		warnOnce(setName, `no ReplicatedStorage.Blades.Armor.{setName}: {setName} armour protects and slows but is not drawn`)
		folder.Parent = character
		return
	end
	for _, source in set:GetChildren() do
		if not LIMB_SET[source.Name] then
			warnOnce(`{setName}/{source.Name}/name`, `{setName} armour piece {source.Name} is not named after an R6 limb; skipped`)
		end
	end
	folder.Parent = character
	for _, limbName in Armor.Limbs do
		local source = set:FindFirstChild(limbName)
		local limb = character:FindFirstChild(limbName)
		if not source then
			warnOnce(`{setName}/{limbName}/missing`, `{setName} armour has no {limbName} piece`)
		elseif limb and limb:IsA("BasePart") then
			attach(source, limb, folder, setName)
		end
	end
end

-- Makes the worn pieces match the Armor attribute (no work if they already do).
function Armor.sync(character: Model)
	local want = character:GetAttribute(Armor.Attribute)
	local setName = known(want)
	if want ~= nil and not setName then
		warnOnce(`attr/{tostring(want)}`, `unknown armour set {tostring(want)} on {character.Name}; treated as none`)
	end
	if not setName then
		removePieces(character)
		return
	end
	local folder = character:FindFirstChild(Armor.FolderName)
	if folder and folder:IsA("Folder") and folder:GetAttribute("Set") == setName then
		return
	end
	build(character, setName)
end

-- Puts set `setName` (a Config.Armor key) on the character. Returns false for
-- an unknown set, which changes nothing.
function Armor.equip(character: Model, setName: string): boolean
	if not known(setName) then
		warn(`[BladesArmor] unknown armour set {tostring(setName)}`)
		return false
	end
	character:SetAttribute(Armor.Attribute, setName)
	Armor.sync(character)
	return true
end

function Armor.unequip(character: Model)
	character:SetAttribute(Armor.Attribute, nil)
	Armor.sync(character)
end

-- The set a character wears, or nil.
function Armor.worn(character: Model): string?
	return known(character:GetAttribute(Armor.Attribute))
end

-- Keeps every combatant's pieces in step with its Armor attribute.
local started = false
function Armor.start()
	if started then
		return
	end
	started = true
	local watched: { [Instance]: boolean } = setmetatable({}, { __mode = "k" }) :: any
	local function watch(inst: Instance)
		if watched[inst] or not inst:IsA("Model") then
			return
		end
		watched[inst] = true
		local model = inst :: Model
		model:GetAttributeChangedSignal(Armor.Attribute):Connect(function()
			Armor.sync(model)
		end)
		Armor.sync(model)
	end
	CollectionService:GetInstanceAddedSignal("Combatant"):Connect(watch)
	for _, inst in CollectionService:GetTagged("Combatant") do
		task.spawn(watch, inst)
	end
end

return Armor
