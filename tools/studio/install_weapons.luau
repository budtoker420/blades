-- Run in Edit mode after importing assets/weapons/greatsword/greatsword.glb,
-- assets/weapons/battleaxe/battleaxe.glb and assets/weapons/messer/messer.glb
-- (File > Import 3D, into Workspace, any position or scale). Builds
-- ReplicatedStorage.Assets.Greatsword, ReplicatedStorage.Assets.Battleaxe and
-- ReplicatedStorage.Assets.Messer from the imported MeshParts, shaped like
-- Assets.Longsword: a Model whose PrimaryPart (Grip / Haft) carries the pivot
-- at the grip centre, LookVector toward the tip / head, UpVector toward the
-- cutting edge; the other parts welded to it with WeldConstraints; every part
-- unanchored, Massless, no collision / touch / query; the BladeBase and
-- BladeTip attributes (studs from the pivot along LookVector), plus EdgeOffset
-- and EdgeLength on the axe. Safe to run again: a weapon is only replaced when
-- all its parts were found. The imported models in Workspace are left alone;
-- delete them once this reports success.
-- SCALE: every weapon is installed this much larger than life. An R6 avatar
-- is five studs tall with limbs a stud thick, and a weapon at true scale
-- reads as a toothpick in its hands. Assets.Longsword is brought to the same
-- SCALE (its attribute WeaponScale records what it is at); nothing else about
-- it is touched. Config.Weapons[...].Blade holds the same scaled numbers.
-- WEAPONS is generated from assets/weapons/*/manifest.json
-- (tools/blender/build_weapons.py): after a build, run
-- `python tools/blender/gen_install_weapons.py` from the repo root to rewrite
-- it, then re-import the .glb files and run this again.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ChangeHistoryService = game:GetService("ChangeHistoryService")

local SOURCE: Instance = workspace -- where the imports are searched for
local DESTINATION: Instance = ReplicatedStorage -- Assets folder lives here
local TOLERANCE = 0.05 -- studs: worst acceptable position / size mismatch
local SCALE = 1.25 -- installed size relative to the modelled (true) size

local WEAPONS = {
	{ name = "Greatsword", file = "greatsword", primary = "Grip", attributes = { BladeBase = 0.5685, BladeTip = 3.7287 }, parts = {
		{ name = "Blade", material = "Metal", color = {172, 175, 181}, offset = {0.0, 2.1486, 0.0}, size = {0.1552, 3.1602, 0.026} },
		{ name = "Guard", material = "Metal", color = {108, 110, 115}, offset = {0.0, 0.5731, 0.0}, size = {0.8754, 0.2151, 0.0904} },
		{ name = "Lugs", material = "Metal", color = {108, 110, 115}, offset = {0.0, 0.9156, 0.0}, size = {0.2906, 0.1072, 0.0237} },
		{ name = "Grip", material = "Leather", color = {28, 22, 20}, offset = {0.0, 0.0, 0.0}, size = {0.1065, 0.9452, 0.0937} },
		{ name = "Pommel", material = "Metal", color = {108, 110, 115}, offset = {0.0, -0.5707, 0.0}, size = {0.1384, 0.213, 0.1328} },
	} },
	{ name = "Battleaxe", file = "battleaxe", primary = "Haft", attributes = { BladeBase = 2.229, BladeTip = 2.9627, EdgeOffset = 0.4807, EdgeLength = 0.7336 }, parts = {
		{ name = "Head", material = "Metal", color = {150, 149, 143}, offset = {0.1498, 2.5959, 0.0}, size = {0.6635, 0.7336, 0.1133} },
		{ name = "Haft", material = "Wood", color = {64, 42, 28}, offset = {0.0, 1.1639, 0.0}, size = {0.1027, 3.3323, 0.0945} },
		{ name = "Langets", material = "Metal", color = {96, 98, 102}, offset = {0.0, 2.3617, 0.0}, size = {0.1149, 0.4232, 0.0378} },
		{ name = "ButtCap", material = "Metal", color = {96, 98, 102}, offset = {0.0, -0.5051, 0.0}, size = {0.1095, 0.1185, 0.1018} },
	} },
	{ name = "Messer", file = "messer", primary = "Grip", attributes = { BladeBase = 0.2159, BladeTip = 2.4167 }, parts = {
		{ name = "Blade", material = "Metal", color = {172, 175, 181}, offset = {0.013, 1.3163, 0.0}, size = {0.1445, 2.2008, 0.0169} },
		{ name = "Guard", material = "Metal", color = {108, 110, 115}, offset = {0.0, 0.2147, 0.0356}, size = {0.5816, 0.0627, 0.1433} },
		{ name = "Grip", material = "Wood", color = {64, 42, 28}, offset = {0.0037, -0.0028, 0.0}, size = {0.0914, 0.3866, 0.0672} },
		{ name = "Pommel", material = "Metal", color = {108, 110, 115}, offset = {0.034, -0.072, 0.0}, size = {0.156, 0.5248, 0.0734} },
	} },
}

-- the longsword's pivot, relative to its axis-aligned parts: LookVector +Y,
-- UpVector +X, RightVector -Z (Assets.Longsword.Grip.PivotOffset)
local PIVOT = CFrame.fromMatrix(Vector3.zero, Vector3.new(0, 0, -1), Vector3.new(1, 0, 0))
local TURN = CFrame.Angles(0, math.pi, 0)
local FLIP = Vector3.new(-1, 1, -1)

local function vec(t: { number }): Vector3
	return Vector3.new(t[1], t[2], t[3])
end

-- an imported MeshPart answers to its part name, maybe with a suffix (_mesh, .001)
local function matches(name: string, want: string): boolean
	if name == want then
		return true
	end
	local nextChar = string.sub(name, #want + 1, #want + 1)
	return string.sub(name, 1, #want) == want and (nextChar == "_" or nextChar == ".")
end

-- an installed weapon (it has BladeTip), e.g. a copy dragged into Workspace, is
-- never mistaken for an import
local function installed(inst: Instance): boolean
	local node: Instance? = inst
	while node and node ~= game do
		if node:GetAttribute("BladeTip") ~= nil then
			return true
		end
		node = node.Parent
	end
	return false
end

local function collect(root: Instance, weapon): ({ [string]: MeshPart }, number)
	local found, count = {}, 0
	for _, d in root:GetDescendants() do
		if d:IsA("MeshPart") and not installed(d) then
			for _, spec in weapon.parts do
				if not found[spec.name] and matches(d.Name, spec.name) then
					found[spec.name] = d
					count += 1
				end
			end
		end
	end
	return found, count
end

-- how badly a full set of found parts fits the weapon's shape, whatever its
-- scale: the worst size mismatch, studs (two swords both have a Blade, Guard,
-- Grip and Pommel; only their proportions tell them apart)
local function misfit(found: { [string]: MeshPart }, weapon): number
	local want, have = 0, 0
	for _, spec in weapon.parts do
		local part = found[spec.name]
		if not part then
			return math.huge
		end
		want += vec(spec.size).Magnitude
		have += part.Size.Magnitude
	end
	local worst = 0
	for _, spec in weapon.parts do
		worst = math.max(worst, (found[spec.name].Size * (want / have) - vec(spec.size)).Magnitude)
	end
	return worst
end

-- the import of <file>.glb: a Model or Folder that is named after the file
-- or holds every one of this weapon's parts (the importer calls its model
-- "Scene"), the fuller the better, and of equals the one shaped most like
-- the weapon; failing that, loose parts anywhere
local function findImport(weapon): ({ [string]: MeshPart }, string)
	local best, bestScore, bestName, bestFit = nil, 0, "", math.huge
	for _, d in SOURCE:GetDescendants() do
		if d:IsA("Model") or d:IsA("Folder") then
			local named = string.find(string.lower(d.Name), weapon.file, 1, true) ~= nil
			local found, count = collect(d, weapon)
			if count > 0 and (named or count == #weapon.parts) then
				local score = count * 2 + (if named then 1 else 0)
				local fit = misfit(found, weapon)
				if score > bestScore or (score == bestScore and fit < bestFit) then
					best, bestScore, bestName, bestFit = found, score, d:GetFullName(), fit
				end
			end
		end
	end
	if best then
		return best, bestName
	end
	local found = collect(SOURCE, weapon)
	return found, SOURCE:GetFullName() .. " (loose parts)"
end

-- Pass 1: find each import, its scale, and whether the importer baked a half
-- turn about the vertical axis into the meshes (seen with GLB: x and z
-- negated). A weapon whose parts all sit on its axis (the greatsword) cannot
-- tell; it takes the answer of one that can (the axe's head sits off-axis;
-- the messer's nagel and beaked pommel put its Guard and Pommel off-axis),
-- else the half turn seen with the armour import. A weapon that is symmetric
-- under the half turn looks the same either way.
local fits = {}
local decided: boolean? = nil
for _, weapon in WEAPONS do
	local found, from = findImport(weapon)
	local fit = { weapon = weapon, found = found, from = from, missing = {} }
	fits[weapon.name] = fit
	for _, spec in weapon.parts do
		if not found[spec.name] then
			table.insert(fit.missing, spec.name)
		end
	end
	local anchorSpec
	for _, spec in weapon.parts do
		if spec.name == weapon.primary then
			anchorSpec = spec
		end
	end
	local anchor = found[weapon.primary]
	if not anchor or #fit.missing > 0 then
		continue
	end
	local want, have = 0, 0
	for _, spec in weapon.parts do
		want += vec(spec.size).Magnitude
		have += found[spec.name].Size.Magnitude
	end
	local scale = want / have
	local function try(sign: Vector3)
		local frame = anchor.CFrame * CFrame.new(-vec(anchorSpec.offset) * sign / scale)
		local err = 0
		for _, spec in weapon.parts do
			local rel = frame:ToObjectSpace(found[spec.name].CFrame)
			err = math.max(err, (rel.Position * scale * sign - vec(spec.offset)).Magnitude)
		end
		return err, frame
	end
	local straight, frameStraight = try(Vector3.one)
	local turned, frameTurned = try(FLIP)
	fit.scale = scale
	fit.frames = { [false] = frameStraight, [true] = frameTurned }
	if math.abs(straight - turned) > TOLERANCE then
		fit.flip = turned < straight
		fit.how = "measured"
		if decided == nil then
			decided = fit.flip
		end
	end
end

-- Pass 2: build each weapon Model
local report = {}
local assets = DESTINATION:FindFirstChild("Assets")
if not assets then
	assets = Instance.new("Folder")
	assets.Name = "Assets"
	assets.Parent = DESTINATION
end
local recording = nil
pcall(function()
	recording = ChangeHistoryService:TryBeginRecording("Install weapons")
end)
for _, weapon in WEAPONS do
	local fit = fits[weapon.name]
	if not fit.scale then
		table.insert(
			report,
			string.format(
				"%s: NOT INSTALLED, missing %s (searched %s)",
				weapon.name,
				table.concat(fit.missing, ", "),
				fit.from
			)
		)
		continue
	end
	if fit.flip == nil then
		if decided ~= nil then
			fit.flip, fit.how = decided, "from the other import"
		else
			fit.flip, fit.how = true, "assumed, as the GLB importer did for the armour"
		end
	end
	local frame = fit.frames[fit.flip]
	local sign = if fit.flip then FLIP else Vector3.one
	local turn = if fit.flip then TURN else CFrame.identity

	local model = Instance.new("Model")
	model.Name = weapon.name
	local parts, worst = {}, 0
	for _, spec in weapon.parts do
		local src = fit.found[spec.name]
		local size, home = vec(spec.size), vec(spec.offset)
		local rel = frame:ToObjectSpace(src.CFrame)
		local _, angle = rel:ToAxisAngle()
		worst = math.max(
			worst,
			(rel.Position * fit.scale * sign - home).Magnitude,
			(src.Size * fit.scale - size).Magnitude,
			math.abs(angle)
		)
		local part = src:Clone()
		part:ClearAllChildren()
		for key in part:GetAttributes() do
			pcall(part.SetAttribute, part, key, nil) -- RBX_ attributes are the engine's
		end
		pcall(function()
			part.TextureID = ""
		end)
		part.Name = spec.name
		part.Size = size * SCALE
		part.CFrame = CFrame.new(home * SCALE) * turn
		part.Color = Color3.fromRGB(table.unpack(spec.color))
		part.Material = Enum.Material[spec.material]
		part.Anchored = false
		part.CanCollide = false
		part.CanTouch = false
		part.CanQuery = false
		part.Massless = true
		part.CastShadow = true
		part.Parent = model
		parts[spec.name] = part
	end
	local primary = parts[weapon.primary]
	primary.PivotOffset = primary.CFrame:ToObjectSpace(PIVOT)
	model.PrimaryPart = primary
	for _, spec in weapon.parts do
		if spec.name ~= weapon.primary then
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = primary
			weld.Part1 = parts[spec.name]
			weld.Parent = primary
		end
	end
	for key, value in weapon.attributes do
		model:SetAttribute(key, value * SCALE) -- all of them are lengths
	end
	model:SetAttribute("WeaponScale", SCALE)
	local pivotErr = (model:GetPivot().Position - PIVOT.Position).Magnitude
		+ (model:GetPivot().LookVector - Vector3.yAxis).Magnitude
		+ (model:GetPivot().UpVector - Vector3.xAxis).Magnitude
	worst = math.max(worst, pivotErr)

	local old = assets:FindFirstChild(weapon.name)
	if old then
		old:Destroy()
	end
	model.Parent = assets
	table.insert(
		report,
		string.format(
			"%s: %d parts from %s, import scale x%.4f, half turn %s (%s), worst mismatch %.4f (want < %.2f)%s",
			weapon.name,
			#weapon.parts,
			fit.from,
			fit.scale,
			tostring(fit.flip),
			fit.how,
			worst,
			TOLERANCE,
			if worst < TOLERANCE then "" else "  CHECK THE IMPORT"
		)
	)
end
-- the longsword, brought to the same scale as the others
local longsword = assets:FindFirstChild("Longsword")
if longsword and longsword:IsA("Model") then
	local at = longsword:GetAttribute("WeaponScale")
	local ratio = SCALE / (if typeof(at) == "number" and at > 0 then at else 1)
	if math.abs(ratio - 1) > 1e-6 then
		longsword:ScaleTo(longsword:GetScale() * ratio)
		for _, key in { "BladeBase", "BladeTip", "EdgeOffset", "EdgeLength" } do
			local value = longsword:GetAttribute(key)
			if typeof(value) == "number" then
				longsword:SetAttribute(key, value * ratio)
			end
		end
	end
	longsword:SetAttribute("WeaponScale", SCALE)
	table.insert(
		report,
		string.format(
			"Longsword: at scale x%.2f, BladeBase %.4f, BladeTip %.4f",
			SCALE,
			longsword:GetAttribute("BladeBase"),
			longsword:GetAttribute("BladeTip")
		)
	)
end
if recording then
	ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
else
	pcall(function()
		ChangeHistoryService:SetWaypoint("Install weapons")
	end)
end
return table.concat(report, "\n")
