--!nonstrict
-- The debug menu's Stats tab, pure part (StarterPlayerScripts.DebugStats):
-- every weapon's numbers read live from Config (through Weapons.params, so a
-- weapon's own overrides count) each time they are asked for, so values
-- changed at runtime show at once. Tested in tests/DebugStats.luau.
--   DebugStats.rows(Config, Weapons) -> { WeaponRow }   in Config.WeaponOrder
--   DebugStats.lines(rows) -> { string }                 a mono table, ~38 columns
-- Times are whole milliseconds.

local DebugStats = {}

DebugStats.ATTACKS = { "Right", "Left", "Overhead", "Under", "Stab" }

local function ms(seconds: any): number?
	if type(seconds) ~= "number" then
		return nil
	end
	return math.floor(seconds * 1000 + 0.5)
end

local function pair(t: any): { Strike: number?, Stab: number? }
	t = if type(t) == "table" then t else {}
	return {
		Strike = if type(t.Strike) == "number" then t.Strike else nil,
		Stab = if type(t.Stab) == "number" then t.Stab else nil,
	}
end

-- The weapons to list: Config.WeaponOrder entries that are in Config.Weapons,
-- then any other weapon by name.
local function weaponNames(Config): { string }
	local list, seen = {}, {}
	for _, name in Config.WeaponOrder or {} do
		if Config.Weapons[name] and not seen[name] then
			seen[name] = true
			table.insert(list, name)
		end
	end
	local rest = {}
	for name in Config.Weapons or {} do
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

function DebugStats.rows(Config, Weapons)
	local out = {}
	for _, weapon in weaponNames(Config) do
		local P = Weapons.params(weapon)
		local actions = P.Actions or {}
		local attacks = {}
		for _, name in DebugStats.ATTACKS do
			local a = actions[name]
			if type(a) == "table" then
				local w, r, c = ms(a.windup), ms(a.release), ms(a.recovery)
				table.insert(attacks, {
					name = name,
					windup = w,
					release = r,
					recovery = c,
					total = if w and r and c then w + r + c else nil,
					damage = a.damage,
				})
			end
		end
		local parry = actions.Parry
		local okGeom, geom = pcall(Weapons.geometry, weapon)
		local stamina = P.Stamina or {}
		local combo = P.Combo or {}
		table.insert(out, {
			weapon = weapon,
			attacks = attacks,
			reach = if okGeom and type(geom) == "table" then geom.reach else nil,
			pierce = P.ArmorPierce or 0,
			parry = if type(parry) == "table"
				then {
					windup = ms(parry.windup),
					release = ms(parry.release),
					recovery = ms(parry.recovery),
					block = ms((parry.windup or 0) + (parry.release or 0)), -- the block is active from the press
				}
				else nil,
			combo = { Strike = ms(pair(combo.Time).Strike), Stab = ms(pair(combo.Time).Stab) },
			stamina = {
				attack = pair(stamina.AttackCost),
				miss = pair(stamina.MissCost),
				drain = pair(stamina.Drain),
				negation = stamina.ParryNegation,
			},
		})
	end
	return out
end

local function n(v: any): string
	if type(v) ~= "number" then
		return "-"
	end
	if v == math.floor(v) then
		return tostring(v)
	end
	return string.format("%.2f", v)
end

local function slash(p): string
	return n(p.Strike) .. "/" .. n(p.Stab)
end

function DebugStats.lines(rows): { string }
	local lines = { "times in ms; x/y = strike/stab" }
	for _, r in rows do
		table.insert(lines, "")
		table.insert(lines, string.format("%s  reach %s  pierce %s", string.upper(r.weapon), if r.reach then string.format("%.2f", r.reach) else "-", n(r.pierce)))
		table.insert(lines, "attack     wind  rel  rec  all  dmg")
		for _, a in r.attacks do
			table.insert(lines, string.format("%-9s %5s %4s %4s %4s %4s", a.name, n(a.windup), n(a.release), n(a.recovery), n(a.total), n(a.damage)))
		end
		local p = r.parry
		if p then
			table.insert(lines, string.format("%-9s %5s %4s %4s  block %s", "Parry", n(p.windup), n(p.release), n(p.recovery), n(p.block)))
		end
		table.insert(lines, string.format("combo ms  strike %s  stab %s", n(r.combo.Strike), n(r.combo.Stab)))
		local s = r.stamina
		table.insert(lines, string.format("stamina   cost %s  miss %s", slash(s.attack), slash(s.miss)))
		table.insert(lines, string.format("          drain %s  negate %s", slash(s.drain), n(s.negation)))
	end
	return lines
end

return DebugStats
