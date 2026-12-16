--!strict
-- What the first-person arms look like (StarterPlayerScripts.ViewmodelArms):
-- the four arm pieces of the viewmodel and, over them, the armour the
-- fighter wears. BladesClient builds the pieces once, places each one every
-- frame (its CFrame and its length: SwingMath.viewmodelRig solves them,
-- PlayerOptions.squashArms stretches them) and points watch() at its
-- character; everything else happens here. Pure fitting maths is tested in
-- tests/ViewmodelArms.luau.
--
-- A piece is the Robloxian 2.0 R6 arm mesh (asset 27112039 right, 27112052
-- left) on a Part `width` x length x `width`: the forearm is the mesh with its
-- fist, the upper arm the same mesh turned round, its fist hidden at the
-- shoulder. In both the mesh's top (+Y) is at the elbow.
--
-- Armour: the character's Armor attribute names a set in
-- ReplicatedStorage.Blades.Armor (BladesArmor). Its arm pieces are one mesh
-- per material spanning the whole arm, shoulder to hand, so they cannot be
-- cut at the elbow and bent with the viewmodel's two pieces. The viewmodel
-- draws each set instead from simple parts after the set's own design
-- (tools/blender/build_armor.py: plate gauntlet, cuff, vambrace and couter
-- over a mail sleeve; leather glove and bracer under a red sleeve; the
-- hunter's studded bracer on a bare arm), every part in the look (Color,
-- Material, MaterialVariant, Reflectance) of the set's own piece for that
-- material, read from the asset (named <Set>_<Limb>_<Material>). A recipe
-- with no tint leaves that piece in the body colour. A set with no recipe
-- here wears its largest piece's look on the arm itself. A missing set, or a
-- set without that arm, leaves the arm bare; a missing material only drops
-- what is made of it.
--
-- Fitting: every armour part is placed along its arm piece in mesh units
-- (Mesh below: the top of the mesh is 1, the knuckles about -1.26), so it
-- stretches with the piece's length along the arm only; its girth is a
-- multiple of the piece's width and never changes with length. Tubes and
-- rings of studs are round about the arm's axis, so they read the same
-- however the arm rolls.
--
-- Every part is Anchored, shadowless, and CanCollide / CanQuery / CanTouch
-- off, inside the viewmodel Model (the hit sweep filters its descendants).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ViewmodelArms = {}

ViewmodelArms.MeshIds = { Right = "rbxassetid://27111864", Left = "rbxassetid://27111419" }

-- The arm mesh along its axis, in its own units (it fits a 1x2x1 arm: the
-- part's ends are at +-1). Measured from the mesh (bounds 0.91 x 2.28 x 0.87,
-- and a ray-cast profile of its collision hull): it runs from the top of the
-- shoulder ball (Top) down past the part's end to the knuckles (Bottom); the
-- wrist is where the fist begins. Across, it stays within about Girth of
-- the axis (mesh units, times the piece's width in studs) above the wrist;
-- where it bulges a little past a tube, the arm under it wears the same set
-- material (Recipe.tint), so nothing of another colour shows through. A
-- tube over a bare arm (no tint) gives it a little more room instead.
ViewmodelArms.Mesh = { Top = 1, Wrist = -0.95, Bottom = -1.275, Girth = 0.5 }

ViewmodelArms.FolderName = "Armor" -- under the viewmodel: every armour part
ViewmodelArms.Attribute = "Armor" -- on the character: the set it wears
ViewmodelArms.StudSize = 0.045 -- a rivet's diameter, studs

-- An armour part: a tube from u0 to u1 along the piece (mesh units, see
-- Mesh) of diameter d (times the piece's width), or a ring of `studs` round
-- studs at `at` on a circle of diameter d. `key`: the set's material it is
-- made of (the asset part <Set>_<Limb>_<key>).
export type Spec = {
	key: string,
	u0: number?,
	u1: number?,
	d: number,
	studs: number?,
	at: number?,
}
-- Per piece: `tint` is the material the arm mesh itself takes (the hand in
-- a gauntlet or glove, the arm in a sleeve), `parts` what goes over it.
export type Recipe = { tint: string?, parts: { Spec } }

local function tube(key: string, u0: number, u1: number, d: number): Spec
	return { key = key, u0 = u0, u1 = u1, d = d }
end
local function studs(key: string, n: number, at: number, d: number): Spec
	return { key = key, studs = n, at = at, d = d }
end

-- After the sets' own arms in tools/blender/build_armor.py.
ViewmodelArms.Recipes = {
	Plate = {
		-- steel gauntlet, flared cuff with an etched band and brass rivets,
		-- vambrace, couter over the elbow
		Fore = {
			tint = "Steel",
			parts = {
				tube("Steel", -0.92, 0.42, 1.05),
				tube("Etched", -0.3, -0.24, 1.08),
				tube("Steel", -1.02, -0.78, 1.16),
				tube("Etched", -0.88, -0.82, 1.19),
				studs("Brass", 8, -0.95, 1.17),
				tube("Steel", 0.45, 1.02, 1.13),
				tube("Etched", 0.47, 0.53, 1.16),
			},
		},
		-- mail sleeve, the couter's upper half, lames below the pauldron
		Upper = {
			tint = "Mail",
			parts = {
				tube("Mail", -1, 0.5, 1.06),
				tube("Steel", 0.45, 1.02, 1.13),
				tube("Etched", 0.47, 0.53, 1.16),
				tube("Steel", -0.66, -0.3, 1.14),
				tube("Steel", -1, -0.62, 1.19),
				studs("Brass", 6, -0.42, 1.16),
			},
		},
	} :: { [string]: Recipe },
	Leather = {
		-- leather glove and bracer, flared at the elbow, studded, strapped
		Fore = {
			tint = "Leather",
			parts = {
				tube("Leather", -0.94, 0.22, 1.06),
				tube("Leather", 0.2, 0.5, 1.17),
				tube("Strap", -0.74, -0.64, 1.1),
				tube("Strap", -0.12, -0.02, 1.1),
				studs("Steel", 10, 0.36, 1.19),
			},
		},
		-- red sleeve, brass band at its hem
		Upper = {
			tint = "Red",
			parts = {
				tube("Red", -1, 0.55, 1.1),
				tube("Brass", 0.5, 0.58, 1.15),
			},
		},
	} :: { [string]: Recipe },
	Hunter = {
		-- bare hand; studded bracer from the wrist, flared at the elbow end,
		-- a steel rim at each end
		Fore = {
			parts = {
				tube("Leather", -0.92, 0.22, 1.09),
				tube("Leather", 0.2, 0.5, 1.17),
				tube("Steel", -0.93, -0.87, 1.12),
				tube("Steel", 0.45, 0.51, 1.2),
				studs("Steel", 6, -0.7, 1.11),
				studs("Steel", 6, 0.33, 1.19),
			},
		},
		-- bare: no sleeve
		Upper = { parts = {} },
	} :: { [string]: Recipe },
} :: { [string]: { [string]: Recipe } }

-- Pure fitting -----------------------------------------------------------------

-- A tube on a piece at `cf`, `length` long and `width` wide: its CFrame (a
-- Cylinder part: its X axis along the arm) and size.
function ViewmodelArms.tube(cf: CFrame, length: number, width: number, u0: number, u1: number, d: number): (CFrame, Vector3)
	local h = length / 2
	local y0, y1 = u0 * h, u1 * h
	local at = cf * CFrame.new(0, (y0 + y1) / 2, 0) * CFrame.Angles(0, 0, math.pi / 2)
	return at, Vector3.new(math.max(y1 - y0, 0.001), d * width, d * width)
end

-- Stud `i` of `n` in a ring at `at` (mesh units) of diameter `d` (times the width).
function ViewmodelArms.stud(cf: CFrame, length: number, width: number, at: number, d: number, i: number, n: number): CFrame
	local r = d * width / 2
	local a = (i - 1) / n * 2 * math.pi
	return cf * CFrame.new(r * math.cos(a), at * length / 2, r * math.sin(a))
end

-- The look of the set's part of material `key` in `armPiece` (a Model or a
-- BasePart: the set's "Right Arm" or "Left Arm"), or nil.
export type Look = { Color: Color3, Material: Enum.Material, MaterialVariant: string, Reflectance: number }
local function lookOf(p: BasePart): Look
	return { Color = p.Color, Material = p.Material, MaterialVariant = p.MaterialVariant, Reflectance = p.Reflectance }
end
function ViewmodelArms.look(armPiece: Instance, key: string): Look?
	local suffix = "_" .. key
	local list = armPiece:GetDescendants()
	table.insert(list, armPiece)
	for _, d in list do
		if d:IsA("BasePart") and (d.Name == key or string.sub(d.Name, -#suffix) == suffix) then
			return lookOf(d)
		end
	end
	return nil
end

-- The look of the largest part in `armPiece` (for a set with no recipe).
local function mainLook(armPiece: Instance): Look?
	local best: BasePart? = nil
	local most = -1
	local list = armPiece:GetDescendants()
	table.insert(list, armPiece)
	for _, d in list do
		if d:IsA("BasePart") then
			local v = d.Size.X * d.Size.Y * d.Size.Z
			if v > most then
				best, most = d, v
			end
		end
	end
	return if best then lookOf(best) else nil
end

-- Pieces ---------------------------------------------------------------------------

type Item = { part: BasePart, spec: Spec, index: number }
export type Piece = {
	part: Part,
	mesh: SpecialMesh,
	width: number,
	side: string, -- "Right" / "Left"
	kind: string, -- "Fore" / "Upper"
	skin: Color3, -- the body colour it shows bare
	dressed: boolean, -- wears a set's look on the arm itself
	items: { Item },
	cf: CFrame, -- where it was last placed
	length: number,
	sized: number, -- the length its parts were last sized for
}

local Arms = {}
Arms.__index = Arms
export type Arms = typeof(setmetatable(
	{} :: {
		viewmodel: Model,
		assets: Instance?,
		pieces: { Piece },
		set: string?,
		folder: Folder?,
		conns: { RBXScriptConnection },
		watching: number,
	},
	Arms
))

-- `assets`: where the sets are looked up (nil = ReplicatedStorage.Blades.Armor;
-- tests hand in placeholder sets).
function ViewmodelArms.new(viewmodel: Model, assets: Instance?): Arms
	return setmetatable({ viewmodel = viewmodel, assets = assets, pieces = {}, set = nil, folder = nil, conns = {}, watching = 0 }, Arms)
end

local function quiet(p: BasePart)
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.Massless = true
end

local BARE: Look = { Color = Color3.fromRGB(234, 184, 146), Material = Enum.Material.SmoothPlastic, MaterialVariant = "", Reflectance = 0 }

local function dress(p: BasePart, look: Look)
	p.Color = look.Color
	p.Material = look.Material
	p.MaterialVariant = look.MaterialVariant
	p.Reflectance = look.Reflectance
end

-- One arm piece: `side` "Right" / "Left", `kind` "Fore" (the forearm and
-- fist, named "<side> Arm") or "Upper" ("<side> Upper Arm").
function Arms.build(self: Arms, side: string, kind: string, width: number): Piece
	local part = Instance.new("Part")
	part.Name = side .. (if kind == "Upper" then " Upper Arm" else " Arm")
	part.Size = Vector3.new(width, 1, width)
	quiet(part)
	dress(part, BARE)
	local mesh = Instance.new("SpecialMesh")
	mesh.MeshType = Enum.MeshType.FileMesh
	mesh.MeshId = ViewmodelArms.MeshIds[side] or ViewmodelArms.MeshIds.Right
	mesh.Scale = Vector3.new(width, 0.5, width) -- the mesh fits a 1x2x1 arm
	mesh.Parent = part
	part.Parent = self.viewmodel
	local piece: Piece = {
		part = part,
		mesh = mesh,
		width = width,
		side = side,
		kind = kind,
		skin = BARE.Color,
		dressed = false,
		items = {},
		cf = CFrame.identity,
		length = 1,
		sized = 1,
	}
	table.insert(self.pieces, piece)
	if self.set then
		self:_dressPiece(piece)
	end
	return piece
end

local function sizeItems(piece: Piece, length: number)
	for _, item in piece.items do
		local s = item.spec
		if not s.studs then
			local _, size = ViewmodelArms.tube(CFrame.identity, length, piece.width, s.u0 :: number, s.u1 :: number, s.d)
			item.part.Size = size
		end
	end
	piece.sized = length
end

-- Puts a piece at `cf`, `length` long, with everything it wears.
function Arms.place(self: Arms, piece: Piece, cf: CFrame, length: number)
	local part = piece.part
	if math.abs(part.Size.Y - length) > 0.005 then
		part.Size = Vector3.new(piece.width, length, piece.width)
		piece.mesh.Scale = Vector3.new(piece.width, length / 2, piece.width)
	end
	part.CFrame = cf
	piece.cf, piece.length = cf, length
	if #piece.items == 0 then
		return
	end
	if math.abs(piece.sized - length) > 0.005 then
		sizeItems(piece, length)
	end
	local w = piece.width
	for _, item in piece.items do
		local s = item.spec
		if s.studs then
			item.part.CFrame = ViewmodelArms.stud(cf, length, w, s.at :: number, s.d, item.index, s.studs)
		else
			item.part.CFrame = (ViewmodelArms.tube(cf, length, w, s.u0 :: number, s.u1 :: number, s.d))
		end
	end
end

-- The bare arm's colour (the character's body colour for that arm); shown
-- by every piece on that side not dressed in armour.
function Arms.setSkin(self: Arms, side: string, color: Color3)
	for _, piece in self.pieces do
		if piece.side == side then
			piece.skin = color
			if not piece.dressed then
				piece.part.Color = color
			end
		end
	end
end

function Arms._clear(self: Arms)
	if self.folder then
		self.folder:Destroy()
		self.folder = nil
	end
	for _, piece in self.pieces do
		table.clear(piece.items)
		piece.dressed = false
		dress(piece.part, { Color = piece.skin, Material = BARE.Material, MaterialVariant = "", Reflectance = 0 })
	end
end

local function armorRoot(): Instance?
	local blades = ReplicatedStorage:FindFirstChild("Blades")
	return blades and blades:FindFirstChild("Armor")
end

function Arms._dressPiece(self: Arms, piece: Piece)
	local setName = self.set
	local root = self.assets or armorRoot()
	local set = setName and root and root:FindFirstChild(setName)
	local armPiece = set and set:FindFirstChild(piece.side .. " Arm")
	if not armPiece then
		return -- bare
	end
	local recipes = ViewmodelArms.Recipes[setName :: string]
	local recipe = recipes and recipes[piece.kind]
	if not recipe then
		local main = mainLook(armPiece)
		if main then
			dress(piece.part, main)
			piece.dressed = true
		end
		return
	end
	local tint = if recipe.tint then ViewmodelArms.look(armPiece, recipe.tint) else nil
	if tint then
		dress(piece.part, tint)
		piece.dressed = true
	end
	local folder = self.folder
	if not folder then
		local f = Instance.new("Folder")
		f.Name = ViewmodelArms.FolderName
		f.Parent = self.viewmodel
		self.folder = f
		folder = f
	end
	for _, spec in recipe.parts do
		local look = ViewmodelArms.look(armPiece, spec.key)
		if look then
			for i = 1, spec.studs or 1 do
				local p = Instance.new("Part")
				p.Name = `{piece.part.Name} {spec.key}`
				if spec.studs then
					p.Shape = Enum.PartType.Ball
					p.Size = Vector3.one * ViewmodelArms.StudSize
				else
					p.Shape = Enum.PartType.Cylinder
				end
				quiet(p)
				dress(p, look)
				p.Parent = folder
				table.insert(piece.items, { part = p, spec = spec, index = i })
			end
		end
	end
	piece.sized = -1 -- sized on the next place
	self:place(piece, piece.cf, piece.length)
end

function Arms._rebuild(self: Arms)
	self:_clear()
	for _, piece in self.pieces do
		self:_dressPiece(piece)
	end
end

-- Dresses every piece in armour set `setName` (nil: bare arms). No work if
-- it already is.
function Arms.setArmor(self: Arms, setName: string?)
	if typeof(setName) ~= "string" or setName == "" then
		setName = nil
	end
	if setName == self.set then
		return
	end
	self.set = setName
	self:_rebuild()
end

-- Follows a character: its arms' body colours and its Armor attribute. A
-- new character replaces the last one. Does not yield.
function Arms.watch(self: Arms, character: Model)
	for _, c in self.conns do
		c:Disconnect()
	end
	table.clear(self.conns)
	local function armor()
		self:setArmor(character:GetAttribute(ViewmodelArms.Attribute) :: any)
	end
	table.insert(self.conns, character:GetAttributeChangedSignal(ViewmodelArms.Attribute):Connect(armor))
	armor()
	self.watching += 1
	local watching = self.watching
	for _, side in { "Right", "Left" } do
		task.spawn(function()
			local limb = character:WaitForChild(side .. " Arm", 5)
			if not (limb and limb:IsA("BasePart")) or self.watching ~= watching then
				return -- no arm, or another character since
			end
			local function colour()
				self:setSkin(side, limb.Color)
			end
			table.insert(self.conns, limb:GetPropertyChangedSignal("Color"):Connect(colour))
			colour()
		end)
	end
end

function Arms.destroy(self: Arms)
	self.watching += 1
	for _, c in self.conns do
		c:Disconnect()
	end
	table.clear(self.conns)
	self:_clear()
	for _, piece in self.pieces do
		piece.part:Destroy()
	end
	table.clear(self.pieces)
end

return ViewmodelArms
