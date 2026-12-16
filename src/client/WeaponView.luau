--!strict
-- What the client needs to draw a fighter's weapon (StarterPlayerScripts.WeaponView):
-- which weapon a fighter carries with its parameters and hit geometry, a
-- drawable copy of its model, where the blade trail runs, how far the grip
-- reaches, and the weapon list for menus. Everything here is read fresh on
-- each call (Config numbers may change, a model may be imported later).
-- Pure parts are unit-tested in tests/WeaponView.luau.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local WeaponView = {}

type Shared = { Config: any, Weapons: any, SwingMath: any }
local shared: Shared? = nil
local function mods(): Shared
	if not shared then
		local blades = ReplicatedStorage:WaitForChild("Blades")
		shared = {
			Config = require(blades:WaitForChild("Config")) :: any,
			Weapons = require(blades:WaitForChild("Weapons")) :: any,
			SwingMath = require(blades:WaitForChild("SwingMath")) :: any,
		}
	end
	return shared :: Shared
end

-- Tests hand in fresh clones of Config, Weapons and SwingMath.
function WeaponView.use(config: any, weapons: any, swingMath: any)
	shared = { Config = config, Weapons = weapons, SwingMath = swingMath }
end

-- What the first-person view draws for a fighter carrying `weapon` (before
-- the pose blend smooths jumps): its swing `swing.elapsed` seconds into
-- `swing.action`, else the pull-back of a feint (`feint`: `action` cut `cut`
-- seconds in, at server time `feint.at`; `now` is server time), else the
-- weapon's own rest pose (SwingMath.idleOf). Returns the pose, its phase and
-- progress, and whether the feint is still being drawn (false once it is
-- home, or with none).
function WeaponView.viewPose(
	weapon: string,
	swing: { action: string, elapsed: number }?,
	feint: { action: string, cut: number, at: number }?,
	now: number
): (CFrame, string, number, boolean)
	local S = mods().SwingMath
	if swing then
		local pose, phase, progress = S.poseAt(swing.action, swing.elapsed, weapon)
		return pose, phase, progress, false
	end
	if feint then
		local since = now - feint.at
		if since < S.feintRecoverTime() then
			return (S.feintPose(feint.action, feint.cut, since, weapon)), "Idle", 0, true
		end
	end
	return S.idleOf(weapon), "Idle", 0, false
end

export type Fighter = {
	name: string, -- the weapon carried (a known name)
	P: any, -- its parameters (Config.forWeapon)
	geom: any, -- where it hits (Weapons.geometry)
}

-- The weapon a character model carries (or a weapon name), its parameters
-- and where it hits.
function WeaponView.fighter(who: any): Fighter
	local W = mods().Weapons
	local name = if typeof(who) == "Instance" then W.of(who) else W.resolve(who)
	return { name = name, P = W.params(name), geom = W.geometry(name) }
end

-- A drawable copy of the weapon's model (the default weapon's model while
-- its own is not imported): every part anchored, no collision, touch or
-- query, so no sweep or ray ever meets it. Also returns whether it is the
-- weapon's own model.
function WeaponView.clone(name: any, parent: Instance?): (Model, boolean)
	local asset, own = mods().Weapons.asset(name)
	local model: Model
	if asset then
		model = asset:Clone()
	else
		model = Instance.new("Model") -- nothing to draw (no Assets at all)
	end
	model.Name = mods().Weapons.resolve(name)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
		end
	end
	model.Parent = parent
	return model, own
end

-- The part the trail is drawn on: the PrimaryPart, else any part.
function WeaponView.trailHost(model: Model): BasePart?
	if model.PrimaryPart then
		return model.PrimaryPart
	end
	return model:FindFirstChildWhichIsA("BasePart", true)
end

-- Where the blade trail runs, in pivot space (LookVector is -Z, UpVector +Y):
-- a sword's from TrailFrom of the way up its hitting part to the tip; an axe's
-- (a weapon whose edge stands off its haft) along the whole edge.
WeaponView.TrailFrom = 0.35
function WeaponView.trailPoints(geom: any): (Vector3, Vector3)
	local base, tip, edge = geom.base, geom.tip, geom.edge or 0
	if math.abs(edge) > 1e-3 then
		return Vector3.new(0, edge, -base), Vector3.new(0, edge, -tip)
	end
	return Vector3.new(0, 0, -(base + (tip - base) * WeaponView.TrailFrom)), Vector3.new(0, 0, -tip)
end

-- How far the grip (the model's PrimaryPart: Grip or Haft) runs along the
-- weapon, studs from the pivot toward the tip: (low, high). nil without one.
-- The hands hold at fixed points round the pivot (SwingMath.Arms in first
-- person, ThirdPerson's grip in third); this says whether they land on it.
function WeaponView.gripSpan(model: Model): (number?, number?)
	local grip = model.PrimaryPart
	if not grip then
		return nil, nil
	end
	local rel = model:GetPivot():ToObjectSpace(grip.CFrame)
	local half = grip.Size / 2
	local lo, hi = math.huge, -math.huge
	for _, x in { -1, 1 } do
		for _, y in { -1, 1 } do
			for _, z in { -1, 1 } do
				local along = -(rel * Vector3.new(half.X * x, half.Y * y, half.Z * z)).Z
				lo, hi = math.min(lo, along), math.max(hi, along)
			end
		end
	end
	return lo, hi
end

-- Every weapon a menu offers, in Config.WeaponOrder, then any other weapon
-- in Config.Weapons by name; names not in Config.Weapons are left out.
function WeaponView.choices(): { string }
	local C = mods().Config
	local list, seen = {}, {}
	for _, name in C.WeaponOrder or {} do
		if C.Weapons[name] and not seen[name] then
			table.insert(list, name)
			seen[name] = true
		end
	end
	local rest = {}
	for name in C.Weapons do
		if not seen[name] then
			table.insert(rest, name)
		end
	end
	table.sort(rest)
	for _, name in rest do
		table.insert(list, name)
	end
	return list
end

return WeaponView
