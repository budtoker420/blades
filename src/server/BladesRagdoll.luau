--!strict
-- Ragdoll: a killed fighter collapses as a physical body.
--
-- down() swaps every Motor6D of an R6 rig for a loose joint: the Neck,
-- shoulders and hips become BallSocketConstraints between attachments at the
-- joint (with cone and twist limits), the RootJoint becomes a rigid Weld (the
-- root part rides inside the torso, so anything that reads its position still
-- finds the body). The Motor6Ds are kept, only disabled, so up() is just
-- re-posing the parts along them and enabling them again.
--
-- Collision: the Humanoid keeps R6 arms and legs non-colliding, so each one
-- gets an invisible collider welded to it for the fall (Head and Torso collide
-- by themselves). NoCollisionConstraints stop the colliders fighting the torso
-- and each other where they meet at the joints. The root part stops colliding.
-- A severed limb (BladesDismember: hidden, attribute Severed) gets no collider
-- and does not collide, so the hidden part never props the body up.
--
-- Armour (BladesArmor) is welded to its limb with WeldConstraints and is
-- massless and non-colliding: it falls with its limb untouched and is in place
-- again when the limb is re-posed.
--
-- While down the model carries the replicated attribute Down = true. A
-- Humanoid still alive is kept alive (Health held at a sliver above zero,
-- RequiresNeck off, Physics state so it does not fight the fall); a dead one
-- (a player) is left dead. The server owns the physics of every body part.
--
-- up() stands the model back up in one step: whole (BladesDismember.restore),
-- at full health, at the spot it went down from (or a given CFrame), joints,
-- anchoring and collision exactly as before. Players are never stood up: the
-- respawn replaces the body.
--
-- The weapon leaves the hands (BladesWeaponDrop): down() drops a loose copy
-- from where it was held, with a little of the push; up() takes it away, so
-- the fighter stands up holding its weapon again with none left lying. A dead
-- fighter's (a player's) lies for Config.Ragdoll.WeaponLifetime at most and
-- goes with the body on the respawn.

local Dismember = require(script.Parent:WaitForChild("BladesDismember"))
local WeaponDrop = require(script.Parent:WaitForChild("BladesWeaponDrop"))

local Ragdoll = {}

Ragdoll.Attribute = "Down" -- on the model: true while it lies on the ground
Ragdoll.Prefix = "Ragdoll" -- every instance down() makes is named Ragdoll...

-- Health a living Humanoid is held at while down: reads as 0, stays alive.
local SLIVER = 0.01

local LIMBS = { "Left Arm", "Right Arm", "Left Leg", "Right Leg" }

-- Joint limits (degrees): cone around the rest direction, twist about it.
-- The axis is in the joint's Part0 (torso) space: down for limbs, up for the head.
type Limit = { axis: Vector3, cone: number, twist: number }
local LIMITS: { [string]: Limit } = {
	Neck = { axis = Vector3.new(0, 1, 0), cone = 40, twist = 60 },
	["Left Shoulder"] = { axis = Vector3.new(0, -1, 0), cone = 110, twist = 80 },
	["Right Shoulder"] = { axis = Vector3.new(0, -1, 0), cone = 110, twist = 80 },
	["Left Hip"] = { axis = Vector3.new(0, -1, 0), cone = 65, twist = 30 },
	["Right Hip"] = { axis = Vector3.new(0, -1, 0), cone = 65, twist = 30 },
}
local DEFAULT_LIMIT: Limit = { axis = Vector3.new(0, -1, 0), cone = 60, twist = 45 }

type State = {
	stand: CFrame, -- root CFrame when it went down
	motors: { { motor: Motor6D, enabled: boolean } },
	anchored: { [BasePart]: boolean },
	collide: { [BasePart]: boolean },
	made: { Instance },
	humanoid: Humanoid?,
	keptAlive: boolean, -- the Humanoid was alive and is held alive
	requiresNeck: boolean,
	humState: Enum.HumanoidStateType?,
	timer: number?, -- token of the pending automatic stand-up
}

local states: { [Model]: State } = setmetatable({}, { __mode = "k" }) :: any
local tokens = 0

-- The body parts: BaseParts that are direct children of the model.
local function bodyParts(model: Model): { BasePart }
	local list = {}
	for _, c in model:GetChildren() do
		if c:IsA("BasePart") then
			table.insert(list, c)
		end
	end
	return list
end

local function make(st: State, inst: Instance, name: string, parent: Instance): Instance
	inst.Name = Ragdoll.Prefix .. name
	inst.Parent = parent
	table.insert(st.made, inst)
	return inst
end

-- A ball socket at the motor's joint, limited around the rest pose.
local function socket(st: State, motor: Motor6D, p0: BasePart, p1: BasePart)
	local lim = LIMITS[motor.Name] or DEFAULT_LIMIT
	local axis = lim.axis
	local side = if math.abs(axis.Y) > 0.9 then Vector3.new(0, 0, -1) else Vector3.new(0, 1, 0)
	local cf0 = CFrame.fromMatrix(motor.C0.Position, axis, side)
	-- the same world frame as cf0 with the rig at rest (Part1 = Part0 * C0 * C1^-1)
	local cf1 = motor.C1 * motor.C0:Inverse() * cf0
	local a0 = Instance.new("Attachment")
	a0.CFrame = cf0
	make(st, a0, "Joint0", p0)
	local a1 = Instance.new("Attachment")
	a1.CFrame = cf1
	make(st, a1, "Joint1", p1)
	local ball = Instance.new("BallSocketConstraint")
	ball.Attachment0 = a0
	ball.Attachment1 = a1
	ball.LimitsEnabled = true
	ball.UpperAngle = lim.cone
	ball.TwistLimitsEnabled = true
	ball.TwistLowerAngle = -lim.twist
	ball.TwistUpperAngle = lim.twist
	ball.Restitution = 0
	make(st, ball, "Socket", p0)
end

local function noCollide(st: State, a: BasePart, b: BasePart)
	local c = Instance.new("NoCollisionConstraint")
	c.Part0 = a
	c.Part1 = b
	make(st, c, "NoCollide", a)
end

function Ragdoll.isDown(model: Instance?): boolean
	return model ~= nil and model:GetAttribute(Ragdoll.Attribute) == true
end

-- Knocks the model down. from = where the blow came from (the body is pushed
-- away from it; nil = it just collapses, tipping backwards). P = Config
-- (P.Ragdoll: Push, Lift, Topple). upAfter = seconds until it stands up by
-- itself (nil = it stays down until up() is called). Returns false when it
-- was already down or is not a rig.
function Ragdoll.down(model: Model, from: Vector3?, P: any, upAfter: number?): boolean
	if Ragdoll.isDown(model) or states[model] then
		return false
	end
	local torso = model:FindFirstChild("Torso")
	if not torso or not torso:IsA("BasePart") then
		return false
	end
	local root = model:FindFirstChild("HumanoidRootPart")
	local rootPart: BasePart? = if root and root:IsA("BasePart") then root else nil
	local hum = model:FindFirstChildOfClass("Humanoid")
	local st: State = {
		stand = if rootPart then rootPart.CFrame else model:GetPivot(),
		motors = {},
		anchored = {},
		collide = {},
		made = {},
		humanoid = hum,
		keptAlive = false,
		requiresNeck = true,
		humState = nil,
		timer = nil,
	}
	local parts = bodyParts(model)
	for _, p in parts do
		st.anchored[p] = p.Anchored
		st.collide[p] = p.CanCollide
	end

	-- the Humanoid first: no neck check, no state machine fighting the fall
	if hum and hum.Health > 0 then
		st.keptAlive = true
		st.requiresNeck = hum.RequiresNeck
		st.humState = hum:GetState()
		hum.RequiresNeck = false
		pcall(function()
			hum:ChangeState(Enum.HumanoidStateType.Physics)
		end)
		hum.Health = math.min(hum.Health, SLIVER)
	end
	if hum then
		local animator = hum:FindFirstChildOfClass("Animator")
		if animator then
			for _, track in animator:GetPlayingAnimationTracks() do
				track:Stop(0)
			end
		end
	end

	-- joints
	for _, d in model:GetDescendants() do
		if d:IsA("Motor6D") then
			local p0, p1 = d.Part0, d.Part1
			table.insert(st.motors, { motor = d, enabled = d.Enabled })
			if p0 and p1 and p0:IsDescendantOf(model) and p1:IsDescendantOf(model) then
				if p0 == rootPart or p1 == rootPart then
					local weld = Instance.new("Weld")
					weld.Part0 = p0
					weld.Part1 = p1
					weld.C0 = d.C0
					weld.C1 = d.C1
					make(st, weld, "RootWeld", p0)
				else
					socket(st, d, p0, p1)
				end
			end
			d.Enabled = false
		end
	end

	-- collision
	if rootPart then
		rootPart.CanCollide = false
	end
	local head = model:FindFirstChild("Head")
	if head and head:IsA("BasePart") then
		if head:GetAttribute("Severed") then
			head.CanCollide = false
		else
			noCollide(st, head, torso)
		end
	end
	local colliders: { [string]: BasePart } = {}
	for _, name in LIMBS do
		local limb = model:FindFirstChild(name)
		if limb and limb:IsA("BasePart") then
			limb.CanCollide = false
			if not limb:GetAttribute("Severed") then
				local c = Instance.new("Part")
				c.Size = limb.Size * Vector3.new(0.9, 0.95, 0.9)
				c.CFrame = limb.CFrame
				c.Transparency = 1
				c.CanCollide = true
				c.CanTouch = false
				c.Massless = true
				c.Anchored = false
				c.CastShadow = false
				local weld = Instance.new("WeldConstraint")
				weld.Part0 = limb
				weld.Part1 = c
				weld.Parent = c
				make(st, c, "Collider", limb)
				colliders[name] = c
				noCollide(st, c, torso)
			end
		end
	end
	if colliders["Left Leg"] and colliders["Right Leg"] then
		noCollide(st, colliders["Left Leg"], colliders["Right Leg"])
	end

	-- let it fall: unanchored, owned by the server
	for _, p in parts do
		p.Anchored = false
	end
	for _, p in parts do
		pcall(function()
			p:SetNetworkOwner(nil)
		end)
	end

	-- the weapon falls out of the hands, from where they held it (before the
	-- push below gives the root a velocity; a fault there never stops the fall)
	local R = (P and P.Ragdoll) or {}
	local dropped, err = pcall(WeaponDrop.drop, model, from, P, if st.keptAlive then nil else R.WeaponLifetime)
	if not dropped then
		warn("[Ragdoll] weapon drop failed: " .. tostring(err))
	end

	-- pushed away from the blow and tipped over that way
	local away = -torso.CFrame.LookVector * Vector3.new(1, 0, 1)
	local push = 0
	if from then
		local flat = (torso.Position - from) * Vector3.new(1, 0, 1)
		if flat.Magnitude > 0.01 then
			away = flat
			push = R.Push or 0
		end
	end
	away = if away.Magnitude > 1e-3 then away.Unit else Vector3.new(0, 0, 1)
	local linear = away * push + Vector3.new(0, R.Lift or 0, 0)
	for _, p in parts do
		p.AssemblyLinearVelocity = linear
	end
	torso.AssemblyAngularVelocity = Vector3.yAxis:Cross(away) * (R.Topple or 0)

	states[model] = st
	model:SetAttribute(Ragdoll.Attribute, true)
	if upAfter then
		tokens += 1
		local token = tokens
		st.timer = token
		task.delay(upAfter, function()
			if states[model] == st and st.timer == token and model.Parent then
				Ragdoll.up(model)
			end
		end)
	end
	return true
end

-- Cancels the automatic stand-up: the model stays down until up() (a duel
-- round reset does that).
function Ragdoll.hold(model: Model)
	local st = states[model]
	if st then
		st.timer = nil
	end
end

-- Stands a downed model up, whole, in one step: at `at` (a root CFrame), or
-- where it went down from. Returns false when it was not down.
function Ragdoll.up(model: Model, at: CFrame?): boolean
	local st = states[model]
	if not st then
		if not Ragdoll.isDown(model) then
			return false
		end
		-- down by an earlier copy of this module: undo what can be seen
		for _, d in model:GetDescendants() do
			if d.Name:sub(1, #Ragdoll.Prefix) == Ragdoll.Prefix then
				d:Destroy()
			elseif d:IsA("Motor6D") then
				d.Enabled = true
			end
		end
		Dismember.restore(model)
		WeaponDrop.clear(model)
		model:SetAttribute(Ragdoll.Attribute, nil)
		return true
	end
	states[model] = nil

	for _, inst in st.made do
		inst:Destroy()
	end
	local root = model:FindFirstChild("HumanoidRootPart")
	local rootPart: BasePart? = if root and root:IsA("BasePart") then root else nil
	local stand = at or st.stand

	-- re-pose along the motors, root first, each part placed from one already
	-- placed (a part moved by CFrame takes its welded armour with it)
	local placed: { [BasePart]: boolean } = {}
	if rootPart then
		rootPart.Anchored = true
		rootPart.CFrame = stand
		placed[rootPart] = true
	end
	local pending = table.clone(st.motors)
	local progress = true
	while progress and #pending > 0 do
		progress = false
		for i = #pending, 1, -1 do
			local m = pending[i].motor
			local p0, p1 = m.Part0, m.Part1
			if not p0 or not p1 or not m.Parent or not p1:IsDescendantOf(model) then
				table.remove(pending, i)
				progress = true
			elseif placed[p0] or (not rootPart and p0.Name == "Torso") then
				p1.CFrame = p0.CFrame * m.C0 * m.C1:Inverse()
				placed[p0], placed[p1] = true, true
				table.remove(pending, i)
				progress = true
			end
		end
	end
	if not rootPart then
		local torso = model:FindFirstChild("Torso")
		if torso and torso:IsA("BasePart") then
			model:PivotTo(stand * torso.CFrame:ToObjectSpace(model:GetPivot()))
		end
	end
	for _, entry in st.motors do
		if entry.motor.Parent then
			entry.motor.Enabled = entry.enabled
		end
	end
	for p, anchored in st.anchored do
		if p.Parent == model then
			p.Anchored = anchored
			p.CanCollide = st.collide[p]
			if not p.Anchored then
				p.AssemblyLinearVelocity = Vector3.zero
				p.AssemblyAngularVelocity = Vector3.zero
			end
		end
	end

	-- whole again
	Dismember.restore(model)
	local hum = st.humanoid
	if hum and hum.Parent == model and st.keptAlive then
		hum.RequiresNeck = st.requiresNeck
		hum.Health = hum.MaxHealth
		local back = st.humState
		if
			not back
			or back == Enum.HumanoidStateType.Dead
			or back == Enum.HumanoidStateType.Physics
			or back == Enum.HumanoidStateType.Ragdoll
			or back == Enum.HumanoidStateType.FallingDown
		then
			back = Enum.HumanoidStateType.Running
		end
		pcall(function()
			hum:ChangeState(back :: Enum.HumanoidStateType)
		end)
	end
	-- the weapon back in the hands: the dropped one goes in the same step
	-- the Down flag clears, so clients never draw both or neither
	WeaponDrop.clear(model)
	model:SetAttribute(Ragdoll.Attribute, nil)
	return true
end

return Ragdoll
