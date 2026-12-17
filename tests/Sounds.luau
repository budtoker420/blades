--!nonstrict
-- Unit tests for ReplicatedStorage.Blades.Sounds (cue table and pure helpers).
-- Runs in Edit mode; requires a fresh clone of Sounds so an edited module is
-- always the one tested.
--   local T = require(game.ServerStorage.BladesTests.Sounds:Clone())
--   local res = T.run()   -- { passed, failed, report }
--   print(res.report)
-- Checks the table's shape only; whether an asset loads is checked in Studio
-- (see the commit that added this file), and how it sounds needs ears.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Tests = {}

local function load()
	local m = ReplicatedStorage:WaitForChild("Blades"):FindFirstChild("Sounds")
	assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades.Sounds")
	local holder = Instance.new("Folder")
	holder.Name = "_SoundsTest"
	m:Clone().Parent = holder
	local ok, mod = pcall(require, holder.Sounds)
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

-- Every cue BladesEffects plays by name (the rest come through Sounds.Material).
local USED = {
	"WhooshStrike", "WhooshHeavy", "WhooshStab",
	"ParryClash", "ParryRing", "ChamberScrape", "Disarm", "FeintCloth", "FeintShing",
	"Sever", "LimbThud", "FleshSlash",
}
local EVENTS = { "React", "Step", "Jump", "Land", "Fall", "Windup" }

-- A waveform of `length` seconds at `rate` samples/s: silence, then a burst
-- of amplitude `amp` from `from` to `to` seconds.
local function burst(length, rate, from, to, amp)
	local wave = {}
	for i = 1, math.floor(length * rate) do
		local t = (i - 1) / rate
		wave[i] = if t >= from and t < to then (if i % 2 == 0 then amp else -amp) else 0
	end
	return wave
end

function Tests.run()
	local S = load()
	local lines, passed, failed = {}, 0, 0

	local function test(name, fn)
		local ok, err = pcall(fn)
		if ok then
			passed += 1
			table.insert(lines, "[PASS] " .. name)
		else
			failed += 1
			table.insert(lines, "[FAIL] " .. name .. " | " .. tostring(err))
		end
	end

	-- Cue table ---------------------------------------------------------------------

	test("every cue BladesEffects plays exists", function()
		for _, name in USED do
			expect.truthy(S.Cues[name], name)
		end
	end)

	test("every cue is well formed", function()
		for name, cue in S.Cues do
			expect.eq(typeof(cue.ids), "table", name .. ".ids")
			for i, id in cue.ids do
				expect.truthy(typeof(id) == "number" and id > 0 and id % 1 == 0, `{name}.ids[{i}] is an asset id`)
			end
			expect.truthy(cue.volume > 0 and cue.volume <= 2, name .. ".volume in (0, 2]")
			expect.eq(typeof(cue.pitch), "NumberRange", name .. ".pitch")
			expect.truthy(cue.pitch.Min >= 0.5 and cue.pitch.Max <= 1.5, name .. ".pitch within 0.5..1.5")
			expect.eq(typeof(cue.range), "NumberRange", name .. ".range")
			expect.truthy(cue.range.Min > 0 and cue.range.Max > cue.range.Min, name .. ".range")
			expect.truthy(cue.voices >= 1 and cue.voices <= 4, name .. ".voices in 1..4")
			if cue.lead ~= nil then
				expect.truthy(cue.trim, name .. ".lead needs trim")
				expect.truthy(cue.lead >= 0 and cue.lead <= 0.2, name .. ".lead in 0..0.2")
			end
			if cue.clip ~= nil then
				expect.truthy(cue.clip > 0.1 and cue.clip < 1, name .. ".clip in 0.1..1")
			end
		end
	end)

	-- A whoosh swells from nothing: trimmed to its rise, with more lead-in
	-- than an impact's, so it neither waits out a silent opening nor starts
	-- with a step.
	test("whooshes are trimmed with a lead-in", function()
		for _, name in { "WhooshStrike", "WhooshHeavy", "WhooshStab" } do
			local cue = S.Cues[name]
			expect.truthy(cue.trim, name .. ".trim")
			expect.truthy(cue.lead and cue.lead >= 0.03, name .. ".lead")
			expect.truthy(not cue.scatter, name .. " plays from its start")
		end
		local shared = {}
		for _, id in S.Cues.WhooshStrike.ids do
			shared[id] = true
		end
		for _, id in S.Cues.WhooshStab.ids do
			expect.truthy(not shared[id], `stab and strike share {id}`)
		end
	end)

	test("no cue lists the same id twice", function()
		for name, cue in S.Cues do
			local seen = {}
			for _, id in cue.ids do
				expect.truthy(not seen[id], `{name} repeats {id}`)
				seen[id] = true
			end
		end
	end)

	test("cues heard on every hit have several variants", function()
		for _, name in { "WhooshStrike", "WhooshHeavy", "WhooshStab", "FleshChop", "FleshStab", "ParryClash" } do
			expect.truthy(#S.Cues[name].ids >= 3, name .. " has 3+ variants")
		end
	end)

	-- Armour --------------------------------------------------------------------------

	local function checkLayers(layers, where)
		expect.eq(typeof(layers), "table", where)
		for i, layer in layers do
			expect.truthy(S.Cues[layer.cue], `{where}[{i}] cue {fmt(layer.cue)} exists`)
			if layer.volume ~= nil then
				expect.truthy(layer.volume > 0 and layer.volume <= 2, `{where}[{i}].volume`)
			end
			if layer.pitch ~= nil then
				expect.truthy(layer.pitch >= 0.5 and layer.pitch <= 1.5, `{where}[{i}].pitch`)
			end
		end
	end

	test("None, Leather, Hunter and Plate each define every event", function()
		for _, mat in { "None", "Leather", "Hunter", "Plate" } do
			local m = S.Material[mat]
			expect.truthy(m, mat)
			checkLayers(m.Hit.Strike, mat .. ".Hit.Strike")
			checkLayers(m.Hit.Stab, mat .. ".Hit.Stab")
			for _, event in EVENTS do
				checkLayers(m[event], `{mat}.{event}`)
			end
		end
		checkLayers(S.Kill, "Kill")
		checkLayers(S.BotStep, "BotStep")
	end)

	test("every armour's hits are heard, and differ by material", function()
		local first = {}
		for _, mat in { "None", "Leather", "Plate" } do
			for _, kind in { "Strike", "Stab" } do
				local layers = S.Material[mat].Hit[kind]
				expect.truthy(#layers >= 1, `{mat}.Hit.{kind} has a layer`)
				first[mat .. kind] = layers[1].cue
			end
		end
		expect.truthy(first.NoneStrike ~= first.LeatherStrike and first.LeatherStrike ~= first.PlateStrike
			and first.NoneStrike ~= first.PlateStrike, "strike leads differ")
		expect.eq(first.PlateStrike, "ArmorPlate", "plate leads with the clank")
		expect.eq(first.LeatherStrike, "ArmorLeather", "leather leads with the thud")
	end)

	-- Plate rings and thumps; a cut is not heard through it. Only a thrust,
	-- which finds the gaps, keeps a flesh layer.
	test("plate hits: a clank over the body's thump, no meat chop", function()
		expect.truthy(#S.Cues.ArmorPlate.ids >= 4, "ArmorPlate has 4+ variants")
		expect.truthy(#S.Cues.PlateThud.ids >= 4, "PlateThud has 4+ variants")
		expect.truthy(S.Cues.ArmorPlate.trim and S.Cues.PlateThud.trim, "both land on their frame")
		for _, kind in { "Strike", "Stab" } do
			local cues = {}
			for _, layer in S.Material.Plate.Hit[kind] do
				cues[layer.cue] = true
			end
			expect.truthy(cues.ArmorPlate and cues.PlateThud, kind .. " has clank and thump")
			expect.truthy(not cues.FleshChop and not cues.FleshSlash, kind .. " has no cut")
		end
		local strike = S.Material.Plate.Hit.Strike
		expect.eq(#strike, 2, "a strike is clank and thump alone")
	end)

	-- Hunter only looks different: every layer of every event is Leather's.
	test("Hunter sounds exactly like Leather", function()
		local h, l = S.Material.Hunter, S.Material.Leather
		expect.truthy(h and l, "both listed")
		local function same(a, b, where)
			expect.eq(#a, #b, where .. " layer count")
			for i, layer in b do
				expect.eq(a[i].cue, layer.cue, `{where}[{i}].cue`)
				expect.eq(a[i].volume, layer.volume, `{where}[{i}].volume`)
				expect.eq(a[i].pitch, layer.pitch, `{where}[{i}].pitch`)
			end
		end
		for _, kind in { "Strike", "Stab" } do
			same(h.Hit[kind], l.Hit[kind], "Hit." .. kind)
		end
		for _, event in EVENTS do
			same(h[event], l[event], event)
		end
		expect.eq(h.React[1].cue, "LeatherCreak", "creaks like leather")
	end)

	test("materialOf reads the Armor attribute, unknown or absent = None", function()
		local m = Instance.new("Model")
		expect.eq(S.materialOf(m), "None", "absent")
		m:SetAttribute("Armor", "Plate")
		expect.eq(S.materialOf(m), "Plate", "Plate")
		m:SetAttribute("Armor", "Leather")
		expect.eq(S.materialOf(m), "Leather", "Leather, changed at run time")
		m:SetAttribute("Armor", "Hunter")
		expect.eq(S.materialOf(m), "Hunter", "Hunter")
		m:SetAttribute("Armor", "")
		expect.eq(S.materialOf(m), "None", "empty")
		m:SetAttribute("Armor", "Mithril")
		expect.eq(S.materialOf(m), "None", "unknown set")
		m:SetAttribute("Armor", 3)
		expect.eq(S.materialOf(m), "None", "not a string")
		expect.eq(S.materialOf(nil), "None", "no character")
		m:Destroy()
	end)

	test("scatter cues are clipped", function()
		for name, cue in S.Cues do
			if cue.scatter then
				expect.truthy(cue.clip and cue.clip > 0.1 and cue.clip < 1, name .. ".clip")
			end
		end
	end)

	-- pick --------------------------------------------------------------------------

	test("pick never repeats the last variant", function()
		for n = 2, 6 do
			for last = 1, n do
				for step = 0, 99 do
					local i = S.pick(n, last, function()
						return step / 100
					end)
					expect.truthy(i >= 1 and i <= n, `in range n={n}`)
					expect.truthy(i ~= last, `n={n} last={last} roll={step / 100}`)
				end
			end
		end
	end)

	test("pick reaches every other variant", function()
		local n, last = 5, 3
		local hit = {}
		for step = 0, 99 do
			hit[S.pick(n, last, function()
				return step / 100
			end)] = true
		end
		for i = 1, n do
			expect.eq(hit[i] == true, i ~= last, "variant " .. i)
		end
	end)

	test("pick with one variant or no last", function()
		expect.eq(S.pick(1, 1, function()
			return 0.7
		end), 1)
		expect.eq(S.pick(4, nil, function()
			return 0.999
		end), 4)
		expect.eq(S.pick(4, nil, function()
			return 0
		end), 1)
	end)

	-- weapons -----------------------------------------------------------------------

	test("weapon sounds: every field filled, neutral for the default and the unknown", function()
		for _, name in { "Longsword", "NoSuchWeapon", 42, nil } do
			local w = S.weaponOf(name)
			for _, key in { "Whoosh", "Hit", "Parry" } do
				expect.near(w[key].volume, 1, tostring(name) .. " " .. key .. " volume")
				expect.near(w[key].pitch, 1, tostring(name) .. " " .. key .. " pitch")
			end
			expect.eq(#w.Chop, 0, tostring(name) .. " no extra chop")
		end
	end)

	test("weapon sounds: heavier weapons swing and land lower and louder, the axe chops", function()
		local Config = require(ReplicatedStorage.Blades.Config:Clone())
		for name in S.Weapon do
			expect.truthy(Config.Weapons[name], name .. " is a weapon in Config")
		end
		for _, name in { "Greatsword", "Battleaxe" } do
			local w = S.weaponOf(name)
			for _, key in { "Whoosh", "Hit" } do
				expect.truthy(w[key].pitch < 1, name .. " " .. key .. " lower")
				expect.truthy(w[key].volume > 1 and w[key].volume <= 1.3, name .. " " .. key .. " a little louder")
			end
			expect.truthy(w.Parry.pitch < 1, name .. " parry rings lower")
		end
		local axe = S.weaponOf("Battleaxe")
		expect.truthy(#axe.Chop > 0, "axe strikes chop")
		for _, layer in axe.Chop do
			expect.truthy(S.Cues[layer.cue], "chop cue " .. tostring(layer.cue) .. " exists")
		end
		expect.truthy(S.weaponOf("Battleaxe").Whoosh.pitch < S.weaponOf("Greatsword").Whoosh.pitch, "the axe whooshes lowest")
	end)

	test("weapon sounds: every weapon has its own set", function()
		local Config = require(ReplicatedStorage.Blades.Config:Clone())
		for _, name in Config.WeaponOrder do
			expect.truthy(S.Weapon[name], name .. " is listed in Sounds.Weapon")
		end
	end)

	-- The messer, a short one-handed cleaver: lighter and higher than the
	-- longsword in every tint, made of the shared cues alone (no chop layer).
	test("weapon sounds: the messer swings, lands and rings higher and lighter than the longsword", function()
		local w, long = S.weaponOf("Messer"), S.weaponOf("Longsword")
		for _, key in { "Whoosh", "Hit", "Parry" } do
			expect.truthy(w[key].pitch > long[key].pitch and w[key].pitch <= 1.2, "Messer " .. key .. " higher, within reason")
			expect.truthy(w[key].volume < long[key].volume and w[key].volume >= 0.8, "Messer " .. key .. " a little quieter")
		end
		expect.eq(#w.Chop, 0, "no extra chop layer")
		local highest = true
		for name in S.Weapon do
			if name ~= "Messer" and S.weaponOf(name).Whoosh.pitch >= w.Whoosh.pitch then
				highest = false
			end
		end
		expect.truthy(highest, "the messer whooshes highest")
	end)

	-- envelope ----------------------------------------------------------------------

	test("envelope finds onset and peak of a burst", function()
		local env = S.envelope(burst(1, 8000, 0.25, 0.4, 0.5), 1)
		expect.truthy(env, "envelope")
		expect.near(env.onset, 0.25, "onset", 0.011)
		expect.truthy(env.peakAt >= 0.25 and env.peakAt < 0.4, "peak inside the burst")
		expect.near(env.loudness, 0.5, "loudness of a full 100 ms of +-0.5", 0.01)
		expect.eq(#env.hits, 1, "one transient")
	end)

	test("envelope lists separate transients", function()
		local wave = burst(1, 8000, 0.1, 0.15, 0.6)
		local second = burst(1, 8000, 0.6, 0.65, 0.5)
		for i, v in second do
			if v ~= 0 then
				wave[i] = v
			end
		end
		local env = S.envelope(wave, 1)
		expect.eq(#env.hits, 2, "two transients")
		expect.near(env.hits[1], 0.1, "first", 0.011)
		expect.near(env.hits[2], 0.6, "second", 0.011)
	end)

	test("envelope of a sample that starts at once", function()
		local env = S.envelope(burst(0.5, 8000, 0, 0.05, 0.8), 0.5)
		expect.near(env.onset, 0, "onset")
		expect.near(env.peakAt, 0, "peak")
	end)

	test("envelope of silence or nothing is nil", function()
		expect.eq(S.envelope(burst(0.5, 8000, 0, 0, 0), 0.5), nil, "silence")
		expect.eq(S.envelope({}, 1), nil, "empty")
		expect.eq(S.envelope({ 0.5 }, 0), nil, "zero length")
	end)

	-- levelling ---------------------------------------------------------------------

	test("levelGain brings a variant to the reference, within limits", function()
		expect.near(S.levelGain(0.1, 0.1), 1, "same")
		expect.near(S.levelGain(0.1, 0.12), 1.2, "quieter one up")
		expect.near(S.levelGain(0.2, 0.01), 0.6, "floor")
		expect.near(S.levelGain(0.01, 0.2), 1.7, "ceiling")
		expect.near(S.levelGain(0, 0.2), 1, "unmeasured")
	end)

	test("median", function()
		expect.eq(S.median({}), nil, "empty")
		expect.near(S.median({ 3, 1, 2 }), 2, "odd")
		expect.near(S.median({ 4, 1, 3, 2 }), 2.5, "even")
	end)

	local report = table.concat(lines, "\n") .. string.format("\n[SUMMARY] %d passed, %d failed", passed, failed)
	return { passed = passed, failed = failed, report = report }
end

return Tests
