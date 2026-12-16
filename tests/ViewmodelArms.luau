--!nonstrict
-- Tests for the look of the first-person arms: StarterPlayerScripts.ViewmodelArms
-- (the four arm pieces and the armour drawn over them). Runs in Edit mode on
-- a fresh clone of the module, with placeholder armour sets built here, plus
-- one test against the place's own sets if they are installed:
--   local T = require(game.ServerStorage.BladesTests.ViewmodelArms:Clone())
--   local res = T.run()   -- { passed, failed, report }
-- The contract: every armour part stays on its arm piece, whatever its CFrame
-- and length (it stretches along the arm only, its girth fixed); it takes the
-- set's own look; switching sets leaves nothing behind and no set gives bare
-- arms in the body colours; nothing drawn can be hit, touched or cast a
-- shadow, and all of it sits inside the viewmodel. How it looks needs a
-- playtest.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterPlayer = game:GetService("StarterPlayer")

local Tests = {}

local function load()
	local src = StarterPlayer.StarterPlayerScripts:FindFirstChild("ViewmodelArms")
	assert(src and src:IsA("ModuleScript"), "missing StarterPlayerScripts.ViewmodelArms")
	local holder = Instance.new("Folder")
	holder.Name = "_ViewmodelArmsTest"
	local m = src:Clone()
	m.Parent = holder
	local ok, mod = pcall(require, m)
	holder:Destroy()
	if not ok then
		error(mod, 0)
	end
	return mod
end

local function fmt(v)
	return typeof(v) == "string" and string.format("%q", v) or tostring(v)
end

local expect = {}
function expect.eq(a, b, what)
	if a ~= b then
		error(string.format("%sexpected %s, got %s", what and (what .. ": ") or "", fmt(b), fmt(a)), 2)
	end
end
function expect.near(a, b, what, tol)
	tol = tol or 1e-6
	if typeof(a) ~= "number" or math.abs(a - b) > tol then
		error(string.format("%sexpected %s (+-%g), got %s", what and (what .. ": ") or "", fmt(b), tol, fmt(a)), 2)
	end
end
function expect.truthy(v, what)
	if not v then
		error((what or "value") .. ": expected truthy, got " .. fmt(v), 2)
	end
end
function expect.vec(a, b, what, tol)
	tol = tol or 1e-4
	if typeof(a) ~= "Vector3" or (a - b).Magnitude > tol then
		error(string.format("%sexpected %s, got %s", what and (what .. ": ") or "", tostring(b), tostring(a)), 2)
	end
end

-- Placeholder sets: per arm one part per material, each in its own colour.
local KEYS = {
	Plate = { "Steel", "Etched", "Brass", "Mail" },
	Leather = { "Leather", "Red", "Strap", "Brass", "Steel", "Mail" },
	Hunter = { "Leather", "Steel" },
}
local function colourFor(set: string, side: string, key: string): Color3
	local h = (#set * 7 + #side * 3 + #key * 11 + string.byte(key, 1)) % 97 / 97
	return Color3.fromHSV(h, 0.6, 0.8)
end
local function placeholderSets(): Folder
	local root = Instance.new("Folder")
	root.Name = "Armor"
	for set, keys in KEYS do
		local folder = Instance.new("Folder")
		folder.Name = set
		for _, side in { "Right", "Left" } do
			local model = Instance.new("Model")
			model.Name = side .. " Arm"
			for _, key in keys do
				local p = Instance.new("Part")
				p.Name = `{set}_{side}Arm_{key}`
				p.Size = Vector3.new(1, 2, 1)
				p.Color = colourFor(set, side, key)
				p.Material = if key == "Red" then Enum.Material.Fabric elseif key == "Leather" or key == "Strap" then Enum.Material.Leather else Enum.Material.Metal
				p.Reflectance = 0.05
				p.Parent = model
			end
			model.Parent = folder
		end
		folder.Parent = root
	end
	return root
end

-- Signals are deferred: let the handlers run.
local function settle()
	task.wait()
end

local WIDTH = { Fore = 0.46, Upper = 0.5 }
local BASE = { Fore = 1.25 / ((1 + 1.26) / 2), Upper = 1.05 } -- SwingMath's piece lengths

local function rig(VA, assets)
	local vm = Instance.new("Model")
	vm.Name = "Viewmodel"
	local arms = VA.new(vm, assets)
	local pieces = {}
	for _, side in { "Right", "Left" } do
		for _, kind in { "Fore", "Upper" } do
			pieces[side .. kind] = arms:build(side, kind, WIDTH[kind])
		end
	end
	return vm, arms, pieces
end

local function randomCF(rng: Random): CFrame
	local axis = Vector3.new(rng:NextNumber(-1, 1), rng:NextNumber(-1, 1), rng:NextNumber(-1, 1))
	if axis.Magnitude < 1e-3 then
		axis = Vector3.xAxis
	end
	local pos = Vector3.new(rng:NextNumber(-600, 600), rng:NextNumber(-600, 600), rng:NextNumber(-600, 600))
	return CFrame.new(pos) * CFrame.fromAxisAngle(axis.Unit, rng:NextNumber(-math.pi, math.pi))
end

local function allSpecs(VA)
	local out = {}
	for set, recipes in VA.Recipes do
		for kind, recipe in recipes do
			for _, spec in recipe.parts do
				table.insert(out, { set = set, kind = kind, spec = spec })
			end
		end
	end
	return out
end

-- Where an item part sits along its piece (local Y of the piece, studs) and
-- how far from its axis; for a tube, its two ends.
local function measure(piece, item)
	local cf, len = piece.part.CFrame, piece.part.Size.Y
	local p = item.part
	if item.spec.studs then
		local rel = cf:PointToObjectSpace(p.Position)
		return { y = rel.Y, r = Vector2.new(rel.X, rel.Z).Magnitude, len = len }
	end
	local e0 = cf:PointToObjectSpace(p.Position - p.CFrame.RightVector * p.Size.X / 2)
	local e1 = cf:PointToObjectSpace(p.Position + p.CFrame.RightVector * p.Size.X / 2)
	return { e0 = e0, e1 = e1, len = len, girth = p.Size.Y, girth2 = p.Size.Z }
end

function Tests.run()
	local VA = load()
	local passed, failed, lines = 0, 0, {}
	local function test(name, fn)
		local ok, err = pcall(fn)
		if ok then
			passed += 1
			table.insert(lines, "[ ok ] " .. name)
		else
			failed += 1
			table.insert(lines, "[FAIL] " .. name .. " | " .. tostring(err))
		end
	end
	local M = VA.Mesh

	test("the recipes stay on the arm mesh: inside its length, round it, above the wrist only where meant", function()
		for _, e in allSpecs(VA) do
			local s = e.spec
			local what = `{e.set} {e.kind} {s.key}`
			expect.truthy(s.d > 2 * M.Girth, what .. ": wider than the arm")
			expect.truthy(s.d < 2.6 * M.Girth, what .. ": hugs the arm")
			if s.studs then
				expect.truthy(s.at >= M.Bottom and s.at <= M.Top, what .. ": stud ring on the arm")
			else
				expect.truthy(s.u0 < s.u1, what .. ": runs up the arm")
				expect.truthy(s.u0 >= M.Bottom - 1e-9 and s.u1 <= M.Top + 0.05, what .. ": within the mesh")
				if e.kind == "Upper" then
					expect.truthy(s.u0 >= -1 - 1e-9, what .. ": not over the hidden fist at the shoulder")
				end
			end
		end
	end)

	test("tube and stud maths: ends on the arm's own fractions, girth fixed, for 0.6x-1.6x and any CFrame", function()
		local rng = Random.new(7)
		for _, e in allSpecs(VA) do
			local s, w = e.spec, WIDTH[e.kind]
			local girth
			for k = 0, 10 do
				local len = BASE[e.kind] * (0.6 + k * 0.1)
				local h = len / 2
				local cf = randomCF(rng)
				if s.studs then
					for i = 1, s.studs do
						local at = VA.stud(cf, len, w, s.at, s.d, i, s.studs)
						local rel = cf:PointToObjectSpace(at.Position)
						expect.near(rel.Y, s.at * h, "stud along the arm", 1e-3)
						expect.near(Vector2.new(rel.X, rel.Z).Magnitude, s.d * w / 2, "stud round the arm", 1e-3)
					end
				else
					local at, size = VA.tube(cf, len, w, s.u0, s.u1, s.d)
					-- (float32 CFrames 600 studs out: a tenth of a millimetre is noise)
					expect.vec(cf:PointToObjectSpace(at.Position - at.RightVector * size.X / 2), Vector3.new(0, s.u0 * h, 0), "lower end", 1e-3)
					expect.vec(cf:PointToObjectSpace(at.Position + at.RightVector * size.X / 2), Vector3.new(0, s.u1 * h, 0), "upper end", 1e-3)
					expect.near(size.Y, s.d * w, "girth", 1e-6)
					expect.near(size.Z, s.d * w, "girth", 1e-6)
					girth = girth or size.Y
					expect.near(size.Y, girth, "girth unchanged by length", 1e-9)
				end
			end
		end
	end)

	for _, setName in { "Plate", "Leather", "Hunter" } do
		test(`{setName}: every part follows its piece through 0.6x-1.6x lengths and any CFrame`, function()
			local assets = placeholderSets()
			local vm, arms, pieces = rig(VA, assets)
			arms:setArmor(setName)
			local rng = Random.new(#setName)
			local count = 0
			local girths = {}
			for k = 0, 10 do
				for name, piece in pieces do
					local len = BASE[piece.kind] * (0.6 + k * 0.1)
					local cf = randomCF(rng)
					arms:place(piece, cf, len)
					if #VA.Recipes[setName][piece.kind].parts > 0 then
						expect.truthy(#piece.items > 0, name .. " wears something")
					end
					local h = len / 2
					for idx, item in piece.items do
						local s = item.spec
						local m = measure(piece, item)
						expect.near(m.len, len, "piece length", 1e-4)
						if s.studs then
							expect.near(m.y, s.at * h, name .. " stud along", 2e-3)
							expect.near(m.r, s.d * piece.width / 2, name .. " stud round", 2e-3)
						else
							-- ends on the arm's axis at their fractions of its length
							expect.vec(m.e0, Vector3.new(0, s.u0 * h, 0), name .. " " .. s.key .. " lower end", 2e-3)
							expect.vec(m.e1, Vector3.new(0, s.u1 * h, 0), name .. " " .. s.key .. " upper end", 2e-3)
							expect.truthy(m.e0.Y >= M.Bottom * h - 2e-3 and m.e1.Y <= M.Top * h + 0.05 * h + 2e-3, name .. " within the arm")
							local key = name .. idx
							girths[key] = girths[key] or m.girth
							expect.near(m.girth, girths[key], name .. " girth unchanged", 1e-4)
							expect.near(m.girth2, girths[key], name .. " round", 1e-4)
							expect.near(m.girth, s.d * piece.width, name .. " girth", 1e-4)
						end
						count += 1
					end
				end
			end
			expect.truthy(count > 100, "parts checked")
			vm:Destroy()
			assets:Destroy()
		end)
	end

	test("parts are dressed in the set's own look, read from the asset", function()
		local assets = placeholderSets()
		local vm, arms, pieces = rig(VA, assets)
		arms:setSkin("Right", Color3.fromRGB(200, 150, 120))
		arms:setSkin("Left", Color3.fromRGB(190, 140, 110))
		for _, setName in { "Plate", "Leather", "Hunter" } do
			arms:setArmor(setName)
			for name, piece in pieces do
				local recipe = VA.Recipes[setName][piece.kind]
				if recipe.tint then
					local tint = assets[setName][piece.side .. " Arm"][`{setName}_{piece.side}Arm_{recipe.tint}`]
					expect.eq(piece.part.Color, tint.Color, `{setName} {name} tint`)
					expect.near(piece.part.Reflectance, 0.05, `{setName} {name} tint reflectance`, 1e-6)
				else -- no tint: the body colour
					expect.eq(piece.part.Color, piece.skin, `{setName} {name} bare`)
					expect.eq(piece.part.Material, Enum.Material.SmoothPlastic, `{setName} {name} bare material`)
					expect.eq(piece.part.Reflectance, 0, `{setName} {name} bare reflectance`)
				end
				for _, item in piece.items do
					local src = assets[setName][piece.side .. " Arm"][`{setName}_{piece.side}Arm_{item.spec.key}`]
					expect.eq(item.part.Color, src.Color, `{setName} {name} {item.spec.key} colour`)
					expect.eq(item.part.Material, src.Material, `{setName} {name} {item.spec.key} material`)
				end
			end
		end
		vm:Destroy()
		assets:Destroy()
	end)

	test("Leather -> Plate -> none leaves no stray instances and gives back bare arms", function()
		local assets = placeholderSets()
		local vm, arms, pieces = rig(VA, assets)
		arms:setSkin("Right", Color3.fromRGB(200, 150, 120))
		arms:setSkin("Left", Color3.fromRGB(190, 140, 110))
		local bare = #vm:GetDescendants()
		expect.eq(bare, 8, "four parts and their meshes")
		arms:setArmor("Leather")
		local leather = #vm:GetDescendants()
		expect.truthy(leather > bare, "leather adds parts")
		arms:setArmor("Plate")
		local plate = #vm:GetDescendants()
		local want = 8 + 1 -- the folder
		for _, piece in pieces do
			want += #piece.items
		end
		expect.eq(plate, want, "only plate's parts")
		for _, d in vm:GetDescendants() do
			if d:IsA("BasePart") and d.Parent and d.Parent.Name == VA.FolderName then
				expect.truthy(string.find(d.Name, "Strap") == nil and string.find(d.Name, "Red") == nil, "no leather left: " .. d.Name)
			end
		end
		arms:setArmor("Leather")
		arms:setArmor(nil)
		expect.eq(#vm:GetDescendants(), bare, "back to the bare pieces")
		for name, piece in pieces do
			expect.eq(#piece.items, 0, name .. " items")
			expect.eq(piece.part.Material, Enum.Material.SmoothPlastic, name .. " material")
			expect.eq(piece.part.Reflectance, 0, name .. " reflectance")
			local want = if piece.side == "Right" then Color3.fromRGB(200, 150, 120) else Color3.fromRGB(190, 140, 110)
			expect.eq(piece.part.Color, want, name .. " body colour")
		end
		vm:Destroy()
		assets:Destroy()
	end)

	test("Hunter: bare hand and upper arm, a studded leather bracer with steel rims from the wrist to mid-forearm", function()
		local assets = placeholderSets()
		local vm, arms, pieces = rig(VA, assets)
		arms:setSkin("Right", Color3.fromRGB(200, 150, 120))
		arms:setSkin("Left", Color3.fromRGB(190, 140, 110))
		arms:setArmor("Leather") -- a set that tints the whole arm first
		arms:setArmor("Hunter")
		for name, piece in pieces do
			expect.eq(piece.dressed, false, name .. " not dressed")
			expect.eq(piece.part.Color, piece.skin, name .. " body colour")
			expect.eq(piece.part.Material, Enum.Material.SmoothPlastic, name .. " bare material")
			if piece.kind == "Upper" then
				expect.eq(#piece.items, 0, name .. ": no sleeve")
				continue
			end
			local len = BASE.Fore
			local h = len / 2
			arms:place(piece, CFrame.new(3, 4, 5) * CFrame.Angles(0.3, 1.1, -0.4), len)
			expect.truthy(#piece.items > 0 and #piece.items <= 20, name .. ": a light bracer, " .. #piece.items .. " parts")
			local leather, steel, studs = {}, {}, {}
			for _, item in piece.items do
				local m = measure(piece, item)
				if item.spec.studs then
					expect.eq(item.spec.key, "Steel", name .. " studs are steel")
					expect.eq(item.part.Material, Enum.Material.Metal, name .. " stud material")
					table.insert(studs, m)
				elseif item.spec.key == "Leather" then
					expect.eq(item.part.Material, Enum.Material.Leather, name .. " bracer material")
					table.insert(leather, m)
				else
					expect.eq(item.spec.key, "Steel", name .. " rims are steel")
					expect.eq(item.part.Material, Enum.Material.Metal, name .. " rim material")
					table.insert(steel, m)
				end
			end
			-- the bracer, in mesh units: from just above the wrist (the hand
			-- bare) to the upper half of the forearm, flared at that end
			local bottom, top = leather[1], leather[1]
			for _, m in leather do
				if m.e0.Y < bottom.e0.Y then
					bottom = m
				end
				if m.e1.Y > top.e1.Y then
					top = m
				end
			end
			local lo, hi = bottom.e0.Y / h, top.e1.Y / h
			expect.truthy(lo > VA.Mesh.Wrist and lo < VA.Mesh.Wrist + 0.1, `{name} bracer starts just above the wrist ({lo})`)
			expect.truthy(hi > 0.3 and hi < 0.7, `{name} bracer ends past mid-forearm, short of the elbow ({hi})`)
			expect.truthy(top.girth > bottom.girth, name .. " bracer flares at the elbow end")
			expect.near(top.girth / piece.width / 2, 0.585, name .. " flare half-width (arm 0.5)", 0.01)
			expect.truthy(bottom.girth / piece.width / 2 > VA.Mesh.Girth, name .. " bracer clears the bare arm")
			-- a narrow steel rim round each end, standing proud of the leather
			expect.eq(#steel, 2, name .. " rims")
			table.sort(steel, function(a, b)
				return a.e0.Y < b.e0.Y
			end)
			for i, m in steel do
				local edge = if i == 1 then lo else hi
				local under = if i == 1 then bottom else top
				expect.truthy((m.e1.Y - m.e0.Y) / h <= 0.1, `{name} rim {i} narrow`)
				expect.truthy(m.e0.Y / h <= edge + 1e-3 and m.e1.Y / h >= edge - 1e-3, `{name} rim {i} on the bracer's end`)
				expect.truthy(m.girth > under.girth, `{name} rim {i} over the leather`)
			end
			-- studs between the rims, sitting on the leather under them
			expect.truthy(#studs >= 6, name .. " studs")
			for _, s in studs do
				expect.truthy(s.y > steel[1].e1.Y and s.y < steel[2].e0.Y, name .. " stud between the rims")
				local girth = 0
				for _, m in leather do
					if s.y >= m.e0.Y and s.y <= m.e1.Y then
						girth = math.max(girth, m.girth)
					end
				end
				expect.truthy(girth > 0, name .. " stud on the bracer")
				expect.truthy(s.r >= girth / 2 - 1e-4 and s.r <= girth / 2 + VA.StudSize, name .. " stud on the leather's surface")
			end
		end
		arms:setArmor(nil)
		expect.eq(#vm:GetDescendants(), 8, "bare again")
		vm:Destroy()
		assets:Destroy()
	end)

	test("every part drawn is anchored, never collides, is queried or touched, casts no shadow, and is in the viewmodel", function()
		local assets = placeholderSets()
		local vm, arms = rig(VA, assets)
		local seen = 0
		for _, setName in { "Leather", "Plate", "Hunter" } do
			arms:setArmor(setName)
			for _, d in vm:GetDescendants() do
				if d:IsA("BasePart") then
					seen += 1
					expect.truthy(d.Anchored, d.Name .. " anchored")
					expect.eq(d.CanCollide, false, d.Name .. " CanCollide")
					expect.eq(d.CanQuery, false, d.Name .. " CanQuery")
					expect.eq(d.CanTouch, false, d.Name .. " CanTouch")
					expect.eq(d.CastShadow, false, d.Name .. " CastShadow")
					expect.truthy(d:IsDescendantOf(vm), d.Name .. " in the viewmodel")
				end
			end
		end
		expect.truthy(seen > 40, "parts checked")
		vm:Destroy()
		assets:Destroy()
	end)

	test("a missing set, arm or material falls back without error", function()
		local assets = placeholderSets()
		local vm, arms, pieces = rig(VA, assets)
		arms:setSkin("Right", Color3.fromRGB(10, 20, 30))
		arms:setArmor("Chain") -- no such set
		expect.eq(#vm:GetDescendants(), 8, "unknown set: bare")
		expect.eq(pieces.RightFore.part.Color, Color3.fromRGB(10, 20, 30), "unknown set: body colour")
		assets.Plate["Left Arm"]:Destroy()
		assets.Plate["Right Arm"]["Plate_RightArm_Etched"]:Destroy()
		arms:setArmor("Plate")
		expect.eq(#pieces.LeftFore.items, 0, "no left arm piece: left forearm bare")
		expect.eq(#pieces.LeftUpper.items, 0, "no left arm piece: left upper arm bare")
		expect.eq(pieces.LeftFore.part.Material, Enum.Material.SmoothPlastic, "left bare")
		expect.truthy(#pieces.RightFore.items > 0, "right still dressed")
		for _, item in pieces.RightFore.items do
			expect.truthy(item.spec.key ~= "Etched", "no etched parts without the material")
		end
		arms:setArmor(nil)
		local nothing = Instance.new("Folder") -- no sets at all
		arms.assets = nothing
		arms:setArmor("Plate")
		expect.eq(#vm:GetDescendants(), 8, "no sets: bare")
		-- a set with no recipe here: the arm wears its largest piece's look
		local cloak = Instance.new("Folder")
		cloak.Name = "Cloak"
		for _, side in { "Right", "Left" } do
			local p = Instance.new("Part")
			p.Name = side .. " Arm"
			p.Color = Color3.fromRGB(40, 90, 40)
			p.Material = Enum.Material.Fabric
			p.Parent = cloak
		end
		cloak.Parent = nothing
		arms:setArmor(nil)
		arms:setArmor("Cloak")
		expect.eq(pieces.LeftUpper.part.Color, Color3.fromRGB(40, 90, 40), "no recipe: the set's colour")
		expect.eq(#vm:GetDescendants(), 8, "no recipe: no extra parts")
		vm:Destroy()
		assets:Destroy()
		nothing:Destroy()
	end)

	test("watch follows the character's Armor attribute and body colours, and only the latest character", function()
		local assets = placeholderSets()
		local vm, arms, pieces = rig(VA, assets)
		local function character(colour)
			local c = Instance.new("Model")
			for _, side in { "Right", "Left" } do
				local p = Instance.new("Part")
				p.Name = side .. " Arm"
				p.Color = colour
				p.Parent = c
			end
			return c
		end
		local a = character(Color3.fromRGB(120, 80, 60))
		a:SetAttribute("Armor", "Leather")
		settle()
		arms:watch(a)
		expect.eq(arms.set, "Leather", "spawned in leather")
		a:SetAttribute("Armor", "Plate")
		settle()
		expect.eq(arms.set, "Plate", "changed to plate")
		a:SetAttribute("Armor", nil)
		settle()
		expect.eq(arms.set, nil, "took it off")
		expect.eq(pieces.RightFore.part.Color, Color3.fromRGB(120, 80, 60), "body colour")
		a["Left Arm"].Color = Color3.fromRGB(1, 2, 3)
		settle()
		expect.eq(pieces.LeftUpper.part.Color, Color3.fromRGB(1, 2, 3), "body colour follows")
		local b = character(Color3.fromRGB(90, 60, 40))
		arms:watch(b)
		a:SetAttribute("Armor", "Plate")
		settle()
		a["Right Arm"].Color = Color3.fromRGB(255, 0, 0)
		settle()
		expect.eq(arms.set, nil, "the old character no longer counts")
		expect.eq(pieces.RightFore.part.Color, Color3.fromRGB(90, 60, 40), "the new body colour")
		b:SetAttribute("Armor", "Plate")
		settle()
		expect.eq(arms.set, "Plate", "the new one does")
		b["Right Arm"].Color = Color3.fromRGB(0, 255, 0)
		settle()
		expect.eq(pieces.RightFore.part.Color, assets.Plate["Right Arm"].Plate_RightArm_Steel.Color, "armour keeps its tint")
		b:SetAttribute("Armor", nil)
		settle()
		expect.eq(pieces.RightFore.part.Color, Color3.fromRGB(0, 255, 0), "the colour it took meanwhile")
		arms:destroy()
		expect.eq(#vm:GetDescendants(), 0, "destroy leaves nothing")
		vm:Destroy()
		a:Destroy()
		b:Destroy()
		assets:Destroy()
	end)

	local real = ReplicatedStorage:FindFirstChild("Blades") and ReplicatedStorage.Blades:FindFirstChild("Armor")
	test("the place's own sets: every recipe material is there, and the parts wear it", function()
		if not real then
			table.insert(lines, "  (no ReplicatedStorage.Blades.Armor: skipped)")
			return
		end
		local vm, arms, pieces = rig(VA, nil)
		local summary = {}
		for setName in VA.Recipes do
			local set = real:FindFirstChild(setName)
			if not set then -- a recipe ahead of its asset: that set's arms stay bare
				table.insert(summary, `{setName} not installed: skipped`)
				continue
			end
			arms:setArmor(setName)
			local n = 0
			for name, piece in pieces do
				local armPiece = set:FindFirstChild(piece.side .. " Arm")
				expect.truthy(armPiece, setName .. " " .. piece.side .. " Arm")
				local recipe = VA.Recipes[setName][piece.kind]
				if recipe.tint then
					local tint = VA.look(armPiece, recipe.tint)
					expect.truthy(tint, `{setName} {name} tint {recipe.tint}`)
					expect.eq(piece.part.Color, tint.Color, `{setName} {name} tint colour`)
				else
					expect.eq(piece.dressed, false, `{setName} {name} bare`)
				end
				local want = 0
				for _, spec in recipe.parts do
					expect.truthy(VA.look(armPiece, spec.key), `{setName} {piece.side} has {spec.key}`)
					want += spec.studs or 1
				end
				expect.eq(#piece.items, want, `{setName} {name} parts`)
				for _, item in piece.items do
					expect.eq(item.part.Color, VA.look(armPiece, item.spec.key).Color, `{setName} {name} {item.spec.key}`)
				end
				n += #piece.items
			end
			table.insert(summary, `{setName} {n} parts`)
		end
		arms:setArmor(nil)
		expect.eq(#vm:GetDescendants(), 8, "bare again")
		table.insert(lines, "  (" .. table.concat(summary, ", ") .. ")")
		vm:Destroy()
	end)

	return { passed = passed, failed = failed, report = table.concat(lines, "\n") }
end

return Tests
