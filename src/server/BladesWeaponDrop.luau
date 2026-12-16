--!strict
-- Dropped weapons: a fighter that goes down (BladesRagdoll.down) lets go of
-- its weapon, which falls as a loose physics copy of its model.
--
-- The held weapon is drawn only on clients, per fighter, by ThirdPerson from
-- the replicated BladeAction / BladeStart / LookPitch / Weapon attributes. The
-- drop is made here on the server, so every client sees the same fall and it
-- is cleaned up in one place. It starts where clients were drawing the held
-- weapon: the same ThirdPerson solve (the sweep's pose, eye * SwingMath pose,
-- slid to where both rigid arms can hold it) from the same attributes, run
-- statelessly at the server's root. What only a client knows is left out: the
-- jump blend after a pose change (0.18 s), the eased pitch, a walking dummy's
-- smoothed drawn root and gait. A blow that kills also changes those
-- attributes in the same server step (a flinch cancels the swing, a downed
-- dummy's swing is cleared) and clients never draw that, so the server notes
-- them first (note()) and the drop starts from the noted pose.
--
-- The copy (ReplicatedStorage.Assets, via Weapons.asset; the asset itself is
-- never changed) keeps its look and gets real mass: every visible part is
-- unanchored, not massless and non-colliding, and carries an invisible box
-- collider (DropCollider, at least MinThick thick so the thin meshes cannot
-- slip through the ground) with high friction and no bounce, so it lands and
-- settles. It collides with the world in the Default group, never with its
-- own fighter's body (NoCollisionConstraints), so it neither props up nor is
-- flung by the falling ragdoll. Standing fighters are barely touched: an R6
-- character's legs do not collide and its root rides two studs up, so walking
-- over a lying weapon is a small step at most, and a light weapon cannot
-- shove a character.
--
-- It lies in BladesDismember's gore folder (workspace.BladesGore), which every
-- blade sweep and ground ray already excludes, tagged DroppedWeapon, with an
-- ObjectValue Owner (the fighter), attributes DroppedWeapon (weapon name) and
-- DroppedAt (server time of the pose). It goes when its fighter stands up
-- (clear, from BladesRagdoll.up), when its fighter leaves the workspace (a
-- respawn, a player leaving), after `lifetime` seconds if given (a dead
-- player's), or when the same fighter drops again.
--
-- A killing cut that severed an arm (BladesDismember) leaves that arm's loose
-- copy where the arm was drawn gripping the weapon; when it is the right arm
-- (the upper hand) the weapon goes with it, thrown the same way.

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Blades = ReplicatedStorage:WaitForChild("Blades")
local Weapons = require(Blades:WaitForChild("Weapons")) :: any
local ThirdPerson = require(Blades:WaitForChild("ThirdPerson")) :: any
local Dismember = require(script.Parent:WaitForChild("BladesDismember"))

local WeaponDrop = {}

WeaponDrop.Tag = "DroppedWeapon"
WeaponDrop.MinThick = 0.15 -- studs: thinnest a collider is made
WeaponDrop.Friction = 0.9
WeaponDrop.Elasticity = 0.02

local FLAT = Vector3.new(1, 0, 1)
local ARMS = { "Right Arm", "Left Arm" } -- ThirdPerson's arm order
local SEVERED_RECENT = 1 -- seconds: a severed arm this fresh was cut by the same blow

local NOTE_FRESH = 0.1 -- seconds (os.clock) a note() stands for "this frame"

local function now(): number
	return workspace:GetServerTimeNow()
end

-- What clients draw the held weapon from, as noted before a blow changed it.
type Note = { action: any, start: any, pitch: any, clock: number }
local notes: { [Model]: Note } = setmetatable({}, { __mode = "k" }) :: any

-- Notes the attributes the fighter's held weapon is drawn from, before a blow
-- changes them in the same server step (a flinch cancels the swing, a downed
-- dummy's swing is cleared): clients get those changes together with Down and
-- never draw them, so a drop in this step starts from the noted pose.
function WeaponDrop.note(model: Model)
	notes[model] = {
		action = model:GetAttribute("BladeAction"),
		start = model:GetAttribute("BladeStart"),
		pitch = model:GetAttribute("LookPitch"),
		clock = os.clock(),
	}
end

-- Where the fighter holds its weapon at server time `at`, as clients draw
-- it: the weapon's pivot (grip) CFrame in world space, and the right and left
-- arm part CFrames gripping it. nil without a root part. A note() from this
-- step stands in for the attributes.
function WeaponDrop.heldPose(model: Model, at: number): (CFrame?, { CFrame }?)
	local root = model:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		return nil, nil
	end
	local weapon = Weapons.of(model)
	local action = model:GetAttribute("BladeAction")
	local start = model:GetAttribute("BladeStart")
	local look = model:GetAttribute("LookPitch")
	local noted = notes[model]
	if noted and os.clock() - noted.clock < NOTE_FRESH then
		action, start, look = noted.action, noted.start, noted.pitch
	end
	local t = 0
	if typeof(action) ~= "string" or typeof(start) ~= "number" then
		action = ""
	else
		t = at - start
	end
	local pitch = if typeof(look) == "number" then look else 0
	-- speed only sets how planted the stance is (it moves the torso, so the
	-- slide); a dummy's anchored root reads zero velocity: its MoveVelocity
	local speed = 0
	if model:GetAttribute("IsDummy") then
		local mv = model:GetAttribute("MoveVelocity")
		speed = if typeof(mv) == "Vector3" then (mv * FLAT).Magnitude else 0
	else
		speed = (root.AssemblyLinearVelocity * FLAT).Magnitude
	end
	local sol = ThirdPerson.solveAction(action, t, pitch, speed, nil, nil, nil, weapon)
	local cf = root.CFrame
	return cf * sol.sword, { cf * sol.arms[1], cf * sol.arms[2] }
end

-- Every dropped weapon lying for this fighter.
local function dropsOf(model: Model): { Model }
	local list = {}
	for _, d in CollectionService:GetTagged(WeaponDrop.Tag) do
		local owner = d:FindFirstChild("Owner")
		if d:IsA("Model") and owner and owner:IsA("ObjectValue") and owner.Value == model then
			table.insert(list, d)
		end
	end
	return list
end

-- The weapon lying for this fighter, if any.
function WeaponDrop.of(model: Model): Model?
	return dropsOf(model)[1]
end

-- Removes the fighter's dropped weapon(s). Returns how many went.
function WeaponDrop.clear(model: Model): number
	local list = dropsOf(model)
	for _, d in list do
		d:Destroy()
	end
	return #list
end

-- Every part of the fighter that collides (body, ragdoll colliders).
local function solidParts(model: Model): { BasePart }
	local list = {}
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") and d.CanCollide then
			table.insert(list, d)
		end
	end
	return list
end

-- The fighter lets go of its weapon. from = where the blow came from (nil:
-- it just falls); P = Config (P.Ragdoll.WeaponPush / WeaponLift /
-- WeaponSpin); lifetime = seconds until it is removed by itself (nil: only
-- clear() or the fighter leaving removes it). Call it with the body in its
-- standing pose (the ragdoll's colliders may already be there: the weapon
-- never collides with them). Returns the dropped model, or nil when there is
-- nothing to drop (no root, no weapon model).
function WeaponDrop.drop(model: Model, from: Vector3?, P: any, lifetime: number?): Model?
	WeaponDrop.clear(model) -- never two for one fighter
	local at = now()
	local pose, arms = WeaponDrop.heldPose(model, at)
	notes[model] = nil
	local weapon = Weapons.of(model)
	local asset = Weapons.asset(weapon)
	if not pose or not arms or not asset then
		return nil
	end

	local drop = asset:Clone()
	drop.Name = "Dropped" .. weapon
	local colliders: { BasePart } = {}
	for _, d in drop:GetDescendants() do
		if d:IsA("BaseScript") then
			d:Destroy()
		elseif d:IsA("BasePart") then
			d.Anchored = false
			d.Massless = false -- the copy weighs what its parts weigh
			d.CanCollide = false
			d.CanTouch = false
			d.CanQuery = false
			local min = WeaponDrop.MinThick
			local c = Instance.new("Part")
			c.Name = "DropCollider"
			c.Size = Vector3.new(math.max(d.Size.X, min), math.max(d.Size.Y, min), math.max(d.Size.Z, min))
			c.CFrame = d.CFrame
			c.Transparency = 1
			c.CastShadow = false
			c.Anchored = false
			c.Massless = true
			c.CanCollide = true
			c.CanQuery = true -- (cannot be off while colliding; the gore folder is excluded instead)
			c.CanTouch = false
			c.CustomPhysicalProperties =
				PhysicalProperties.new(PhysicalProperties.new(d.Material).Density, WeaponDrop.Friction, WeaponDrop.Elasticity, 1, 1)
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = d
			weld.Part1 = c
			weld.Parent = c
			c.Parent = d
			table.insert(colliders, c)
		end
	end
	drop:PivotTo(pose)

	-- never against its own fighter's body, nor a severed arm it comes away with
	local others = solidParts(model)
	local follow: BasePart? = nil
	for i, name in ARMS do
		local piece = Dismember.piece(model, name)
		local cut = piece and piece:GetAttribute("SeveredAt")
		if piece and typeof(cut) == "number" and at - cut < SEVERED_RECENT then
			-- the arm comes away from where it was drawn holding the weapon
			piece.CFrame = arms[i]
			table.insert(others, piece)
			if i == 1 then
				follow = piece
			end
		end
	end
	for _, c in colliders do
		for _, b in others do
			local nc = Instance.new("NoCollisionConstraint")
			nc.Name = "DropNoCollide"
			nc.Part0 = c
			nc.Part1 = b
			nc.Parent = c
		end
	end

	local owner = Instance.new("ObjectValue")
	owner.Name = "Owner"
	owner.Value = model
	owner.Parent = drop
	drop:SetAttribute("DroppedWeapon", weapon)
	drop:SetAttribute("DroppedAt", at)
	CollectionService:AddTag(drop, WeaponDrop.Tag)
	drop.Parent = Dismember.folder()

	-- a little of the blow's push and a tumble (or the severed arm's throw)
	local R = (P and P.Ragdoll) or {}
	local rng = Random.new()
	local away: Vector3? = nil
	if from then
		local flat = (pose.Position - from) * FLAT
		if flat.Magnitude > 0.01 then
			away = flat.Unit
		end
	end
	local linear = Vector3.zero
	if follow then
		linear = follow.AssemblyLinearVelocity
	elseif away then
		linear = away * (R.WeaponPush or 0) + Vector3.new(0, R.WeaponLift or 0, 0)
	end
	-- end over end, tipping away from the blow (any way without one)
	local axis = if away then Vector3.yAxis:Cross(away) else pose.RightVector
	axis += Vector3.new(rng:NextNumber(-0.5, 0.5), rng:NextNumber(-0.5, 0.5), rng:NextNumber(-0.5, 0.5))
	local spin = if axis.Magnitude > 1e-3 then axis.Unit * (R.WeaponSpin or 0) else Vector3.zero
	local main = drop.PrimaryPart or drop:FindFirstChildWhichIsA("BasePart", true)
	if main then
		main.AssemblyLinearVelocity = linear
		main.AssemblyAngularVelocity = spin
		pcall(function()
			main:SetNetworkOwner(nil) -- the server drops it; nobody's client owns it
		end)
	end

	-- gone with its fighter (a respawn, a player leaving) or after its lifetime
	local gone: RBXScriptConnection? = nil
	gone = model.AncestryChanged:Connect(function()
		if not model:IsDescendantOf(workspace) then
			if gone then
				gone:Disconnect()
			end
			if drop.Parent then
				drop:Destroy()
			end
		end
	end)
	drop.Destroying:Connect(function()
		if gone then
			gone:Disconnect()
		end
	end)
	if lifetime then
		task.delay(lifetime, function()
			if drop.Parent then
				drop:Destroy()
			end
		end)
	end
	return drop
end

return WeaponDrop
