--!strict
-- Dismemberment: a killing cut takes off the limb it landed on.
--
-- The limb itself stays on the rig (the rig keeps animating and, for a dummy,
-- is reused when it resets): it is hidden, and a loose physics copy is thrown
-- from where it was. Clients find the pieces by tag and dress them:
--   "SeveredLimb"  BasePart   the loose limb; attribute Zone = the limb's name
--   "BloodStump"   Attachment on the torso at the joint; its Axis points out
--                  of the wound. Both carry SeveredAt (server time).
-- Armour (BladesArmor) welded to a limb counts as part of it, like a hat:
-- it is thrown with the loose copy and hidden and restored with the limb.

local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")

local Dismember = {}

-- R6 limb -> the torso joint that holds it
local JOINTS: { [string]: string } = {
	Head = "Neck",
	["Right Arm"] = "Right Shoulder",
	["Left Arm"] = "Left Shoulder",
	["Right Leg"] = "Right Hip",
	["Left Leg"] = "Left Hip",
}

-- Loose limbs live here. They collide, so they would also stop a blade
-- sweep (CanQuery cannot be off while CanCollide is on): every sweep
-- excludes this folder instead.
-- There is only ever one: clients find it by name, and a second one (a copy
-- saved into the place from an Edit-mode run) would be the one they skip
-- while the limbs lie in the other. So an existing folder is taken over and
-- any more are removed, and it is never saved with the place.
local FOLDER_NAME = "BladesGore"
local goreFolder: Folder? = nil
local function folder(): Folder
	local f = goreFolder
	if not f or not f.Parent then
		f = nil
		for _, c in workspace:GetChildren() do
			if c.Name == FOLDER_NAME then
				if not f and c:IsA("Folder") then
					f = c
				else
					c:Destroy()
				end
			end
		end
		if not f then
			f = Instance.new("Folder")
			f.Name = FOLDER_NAME
			f.Parent = workspace
		end
		goreFolder = f
	end
	local g = f :: Folder
	g.Archivable = false
	return g
end

function Dismember.folder(): Folder
	return folder()
end
folder() -- exists from the start, so clients can exclude it

-- Everything drawn as part of the limb: the limb, and accessories and
-- armour pieces (attribute ArmorLimb, see BladesArmor) welded to it.
local function visuals(target: Model, limb: BasePart): { BasePart }
	local list = { limb }
	for _, d in target:GetDescendants() do
		if d:IsA("BasePart") and d ~= limb then
			for _, j in d:GetChildren() do
				if (j:IsA("Weld") or j:IsA("WeldConstraint") or j:IsA("Motor6D")) and (j.Part0 == limb or j.Part1 == limb) then
					if (d.Parent and d.Parent:IsA("Accessory")) or d:GetAttribute("ArmorLimb") ~= nil then
						table.insert(list, d)
					end
					break
				end
			end
		end
	end
	return list
end

local function setHidden(part: BasePart, hidden: boolean)
	if hidden then
		part:SetAttribute("ShownTransparency", part.Transparency)
		part:SetAttribute("ShownCanQuery", part.CanQuery)
		part.Transparency = 1
		part.CanQuery = false -- a missing limb cannot be hit
	else
		local t = part:GetAttribute("ShownTransparency")
		local q = part:GetAttribute("ShownCanQuery")
		part.Transparency = if typeof(t) == "number" then t else 0
		part.CanQuery = if typeof(q) == "boolean" then q else true
		part:SetAttribute("ShownTransparency", nil)
		part:SetAttribute("ShownCanQuery", nil)
	end
	for _, d in part:GetChildren() do
		if d:IsA("Decal") or d:IsA("Texture") then
			if hidden then
				d:SetAttribute("ShownTransparency", d.Transparency)
				d.Transparency = 1
			else
				local t = d:GetAttribute("ShownTransparency")
				d.Transparency = if typeof(t) == "number" then t else 0
				d:SetAttribute("ShownTransparency", nil)
			end
		end
	end
end

-- Hides (or shows again) one part the way a severed limb is hidden; BladesArmor
-- uses it for a piece put on a limb that is already gone.
function Dismember.setHidden(part: BasePart, hidden: boolean)
	setHidden(part, hidden)
end

-- The loose copy of each limb last severed from a model, until it is restored
-- (BladesWeaponDrop: a weapon comes away with the arm that held it).
local pieces: { [Model]: { [string]: BasePart } } = setmetatable({}, { __mode = "k" }) :: any

-- The loose copy of `partName` severed from `target`, while it is still out.
function Dismember.piece(target: Model, partName: string): BasePart?
	local list = pieces[target]
	local piece = list and list[partName]
	return if piece and piece.Parent then piece else nil
end

-- Puts back every limb `sever` took from this model (dummies, on reset).
function Dismember.restore(target: Model)
	pieces[target] = nil
	for _, d in target:GetDescendants() do
		if d:IsA("BasePart") and d:GetAttribute("Severed") then
			d:SetAttribute("Severed", nil)
			setHidden(d, false)
		elseif d:IsA("BasePart") and d:GetAttribute("ShownTransparency") ~= nil then
			setHidden(d, false)
		elseif d:IsA("Attachment") and d.Name == "BloodStump" then
			d:Destroy()
		end
	end
end

-- Takes off the limb a killing blow landed on. kind = the attack's kind
-- ("Strike" / "Stab"); from = where the blow came from. Returns the limb's
-- name if something was severed.
function Dismember.sever(target: Model, partName: string, kind: string, from: Vector3?, P: any): string?
	local D = P.Dismember
	if not D or not D.Enabled or (kind == "Stab" and not D.StabSevers) then
		return nil
	end
	local jointName = JOINTS[partName]
	local limb = target:FindFirstChild(partName)
	local torso = target:FindFirstChild("Torso")
	if not jointName or not limb or not limb:IsA("BasePart") or not torso or not torso:IsA("BasePart") then
		return nil
	end
	if limb:GetAttribute("Severed") then
		return nil
	end
	local now = workspace:GetServerTimeNow()

	-- the loose copy, thrown away from the blow
	local parts = visuals(target, limb)
	local piece = limb:Clone()
	for _, d in piece:GetDescendants() do
		if d:IsA("JointInstance") or d:IsA("WeldConstraint") or d:IsA("BaseScript") or d:IsA("Attachment") then
			d:Destroy()
		end
	end
	piece.Name = "Severed " .. partName
	piece.Anchored = false
	piece.CanCollide = true
	piece.CanTouch = false
	piece.Massless = false
	piece.CFrame = limb.CFrame
	for i = 2, #parts do -- hats and the like go with it
		local extra = parts[i]:Clone()
		for _, d in extra:GetDescendants() do
			if d:IsA("JointInstance") or d:IsA("WeldConstraint") or d:IsA("BaseScript") then
				d:Destroy()
			end
		end
		extra.Anchored = false
		extra.CanCollide = false
		extra.CanQuery = false
		extra.CanTouch = false
		extra.Massless = true
		extra.CFrame = parts[i].CFrame
		local weld = Instance.new("WeldConstraint")
		weld.Part0 = piece
		weld.Part1 = extra
		weld.Parent = extra
		extra.Parent = piece
	end
	piece:SetAttribute("Zone", partName)
	piece:SetAttribute("SeveredAt", now)
	piece.Parent = folder()
	local list = pieces[target] or {}
	pieces[target] = list
	list[partName] = piece
	local away = Vector3.zero
	if from then
		local flat = (limb.Position - from) * Vector3.new(1, 0, 1)
		if flat.Magnitude > 0.01 then
			away = flat.Unit
		end
	end
	local rng = Random.new()
	local side = Vector3.new(rng:NextNumber(-1, 1), 0, rng:NextNumber(-1, 1)) * D.Scatter
	piece.AssemblyLinearVelocity = away * D.Fling + side + Vector3.new(0, D.Lift, 0)
	piece.AssemblyAngularVelocity = Vector3.new(rng:NextNumber(-1, 1), rng:NextNumber(-1, 1), rng:NextNumber(-1, 1)) * D.Spin
	pcall(function()
		piece:SetNetworkOwner(nil) -- the server throws it; nobody's client owns it
	end)
	CollectionService:AddTag(piece, "SeveredLimb")
	Debris:AddItem(piece, D.Lifetime)

	-- the limb on the rig disappears
	limb:SetAttribute("Severed", true)
	for _, p in parts do
		setHidden(p, true)
	end

	-- the wound, for the blood
	local joint = torso:FindFirstChild(jointName)
	local at = if joint and joint:IsA("Motor6D") then joint.C0.Position else torso.CFrame:PointToObjectSpace(limb.Position)
	local stump = Instance.new("Attachment")
	stump.Name = "BloodStump"
	stump.Position = at
	local out = if at.Magnitude > 0.01 then at.Unit else Vector3.new(0, 1, 0)
	local up = if math.abs(out.Y) > 0.9 then Vector3.new(1, 0, 0) else Vector3.new(0, 1, 0)
	stump.CFrame = CFrame.fromMatrix(at, out, (up - out * up:Dot(out)).Unit)
	stump:SetAttribute("Zone", partName)
	stump:SetAttribute("SeveredAt", now)
	stump.Parent = torso
	CollectionService:AddTag(stump, "BloodStump")
	Debris:AddItem(stump, D.BleedTime)

	return partName
end

return Dismember
