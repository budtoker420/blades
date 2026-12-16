--!strict
-- Which weapon a fighter carries and what that means: its parameters (Config
-- bent by Config.Weapons, as Config.forWeapon gives them), its model and the
-- part of it that hits. Shared by server and clients.
--
-- A fighter's weapon is the replicated attribute "Weapon" on its character
-- model, set by the server; absent or unknown means Config.DefaultWeapon.
--
-- Models live in ReplicatedStorage.Assets.<Asset>: a Model whose pivot sits
-- at the grip, LookVector to the tip, UpVector along the cutting edge, with
-- attributes BladeBase / BladeTip (studs from the pivot along LookVector
-- between which it hits) and, for a weapon whose edge stands off the haft
-- (an axe), EdgeOffset (studs along UpVector). Until a weapon's model has
-- been imported its Config Blade numbers are used and the default weapon's
-- model stands in, so the rules work before the art is in.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(script.Parent.Config)
local SwingMath = require(script.Parent.SwingMath)

local Weapons = {}

Weapons.Attribute = "Weapon"

export type Geometry = {
	base: number, -- hitting part: from here...
	tip: number, -- ...to here along LookVector, studs from the pivot
	edge: number, -- and this far off the axis along UpVector
	span: { number }?, -- the drawn hitting part along UpVector from the axis, { lo, hi }, at base...
	tipSpan: { number }?, -- ...and at tip (Sweep.outline); nil: the edge line alone
	reach: number, -- furthest the tip gets from the eye (range checks)
	threat: number, -- point along the weapon a parry is aimed at
}

-- A known weapon name, whatever was given.
function Weapons.resolve(name: any): string
	if typeof(name) == "string" and Config.Weapons[name] then
		return name
	end
	return Config.DefaultWeapon
end

-- The weapon a character model carries.
function Weapons.of(model: Instance?): string
	return Weapons.resolve(model and model:GetAttribute(Weapons.Attribute))
end

-- Parameters for a weapon name or for the weapon a model carries.
function Weapons.params(who: any): any
	if typeof(who) == "Instance" then
		return Config.forWeapon(Weapons.of(who))
	end
	return Config.forWeapon(Weapons.resolve(who))
end

local function assetNamed(name: string): Model?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local def = Config.Weapons[name]
	local model = assets and def and assets:FindFirstChild(def.Asset or name)
	return if model and model:IsA("Model") then model else nil
end

-- The weapon's model, and whether it is its own (false: the default
-- weapon's model standing in for one not imported yet).
function Weapons.asset(name: any): (Model?, boolean)
	local weapon = Weapons.resolve(name)
	local own = assetNamed(weapon)
	if own then
		return own, true
	end
	return assetNamed(Config.DefaultWeapon), false
end

local geometry: { [string]: Geometry } = {}

-- Where the weapon hits. From its own model's attributes when it is there,
-- else from Config.Weapons[...].Blade; its outline (Span / TipSpan) always
-- from Config.
function Weapons.geometry(name: any): Geometry
	local weapon = Weapons.resolve(name)
	local cached = geometry[weapon]
	if cached then
		return cached
	end
	local blade = Config.Weapons[weapon].Blade or {}
	local base, tip, edge = blade.Base or 0.35, blade.Tip or 2.9, blade.Edge or 0
	local model, own = Weapons.asset(weapon)
	if model and own then
		local b, t, e = model:GetAttribute("BladeBase"), model:GetAttribute("BladeTip"), model:GetAttribute("EdgeOffset")
		if typeof(b) == "number" and typeof(t) == "number" and t > b then
			base, tip = b, t
			edge = if typeof(e) == "number" then e else 0
		end
	end
	local g: Geometry = {
		base = base,
		tip = tip,
		edge = edge,
		span = blade.Span,
		tipSpan = blade.TipSpan,
		reach = SwingMath.maxReach(math.sqrt(tip * tip + edge * edge), weapon),
		threat = base + (tip - base) * 0.6,
	}
	if model and own then
		geometry[weapon] = g -- a stand-in is not cached: the model may yet arrive
	end
	return g
end

-- Forgets cached geometry (after a model is installed in Edit mode, in tests).
function Weapons.refresh()
	table.clear(geometry)
end

return Weapons
