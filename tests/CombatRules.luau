--!nonstrict
-- Unit tests for ReplicatedStorage.Blades.CombatRules (pure module).
-- Runs in Edit mode; requires fresh clones of Config and CombatRules so an
-- edited module is always the one tested.
--   local T = require(game.ServerStorage.BladesTests.CombatRules:Clone())
--   local res = T.run()   -- { passed, failed, report }
--   print(res.report)
-- Expected values come from the rules' contract (Config numbers and the
-- Mordhau behaviour each case names), never from reading the result back.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Tests = {}

local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_CombatRulesTest"
	for _, name in { "Config", "CombatRules" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = holder
	end
	local ok, mods = pcall(function()
		return { P = require(holder.Config), R = require(holder.CombatRules) }
	end)
	holder:Destroy()
	if not ok then
		error(mods, 0)
	end
	return mods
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
function expect.falsy(v, what)
	if v then
		error((what or "value") .. ": expected falsy, got " .. fmt(v), 2)
	end
end

function Tests.run()
	local mods = load()
	local P, R = mods.P, mods.R
	local A = P.Actions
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

	local T0 = 100 -- arbitrary clock origin
	local function fresh()
		return R.new(T0, P)
	end
	local function stam(s, t)
		return R.staminaAt(s, t, P)
	end
	-- an attacker whose swing is in release at time t (started at t0)
	local function swinging(action, t0)
		local s = fresh()
		R.input(s, action, t0, 1, P)
		return s
	end
	local drain = P.Stamina.Drain.Strike - P.Stamina.ParryNegation

	-- Basics -----------------------------------------------------------------------

	-- An attack input while idle starts it and walks the nominal phases.
	test("idle attack starts and walks windup/release/recovery/idle", function()
		local s = fresh()
		local r = R.input(s, "Right", T0, 1, P)
		expect.eq(r.kind, "Start", "result")
		expect.eq(s.action, "Right", "action")
		local w, rl, rc = A.Right.windup, A.Right.release, A.Right.recovery
		expect.eq((R.phaseOf(s, T0 + w * 0.5, P)), "Windup")
		expect.eq((R.phaseOf(s, T0 + w + rl * 0.5, P)), "Release")
		expect.eq((R.phaseOf(s, T0 + w + rl + rc * 0.5, P)), "Recovery")
		R.tick(s, T0 + w + rl + rc + 0.01, P)
		expect.eq(s.action, nil, "action after the end")
	end)

	-- classify reports what an input would do without changing anything visible.
	test("classify: idle attack is Start, attack during own windup is Ignored", function()
		local s = fresh()
		expect.eq(R.classify(s, "Right", T0, P), "Start")
		R.input(s, "Right", T0, 1, P)
		expect.eq(R.classify(s, "Left", T0 + 0.1, P), "Ignored")
		expect.eq(s.action, "Right")
	end)

	-- An input that arrives while busy is buffered and starts the moment the
	-- action ends, if that is within InputBuffer.
	test("buffered input starts exactly when the action ends", function()
		local s = fresh()
		R.input(s, "Right", T0, 1, P)
		local finish = T0 + R.duration("Right", P)
		local r = R.input(s, "Stab", finish - 0.1, 2, P)
		expect.eq(r.kind, "Queued")
		R.tick(s, finish + 0.05, P)
		expect.eq(s.action, "Stab", "buffered action")
		expect.near(s.began, finish, "buffered start time")
		expect.eq(s.seq, 2, "seq")
	end)

	-- A buffered input older than InputBuffer when the fighter frees up is dropped.
	test("stale buffered input is dropped", function()
		local s = fresh()
		R.input(s, "Right", T0, 1, P)
		local finish = T0 + R.duration("Right", P)
		R.input(s, "Stab", finish - P.InputBuffer - 0.1, 2, P)
		R.tick(s, finish + 0.05, P)
		expect.eq(s.action, nil)
	end)

	-- Feint ----------------------------------------------------------------------------

	-- Q in windup before the cutoff cancels, costs FeintCost and locks attacks out.
	test("feint cancels the windup, costs stamina, locks out attacks", function()
		local s = swinging("Right", T0)
		local t = T0 + A.Right.windup * 0.5
		local r = R.input(s, "Feint", t, 1, P)
		expect.eq(r.kind, "Feint")
		expect.eq(s.action, nil, "action")
		expect.near(stam(s, t), P.Stamina.Max - P.Stamina.AttackCost.Strike - P.Stamina.FeintCost, "stamina")
		expect.near(s.lockUntil, t + P.Feint.Lockout, "lockout")
		expect.eq(R.classify(s, "Right", t + P.Feint.Lockout * 0.5, P), "Queued", "attack during lockout")
		expect.eq(R.classify(s, "Right", t + P.Feint.Lockout + 0.01, P), "Start", "attack after lockout")
	end)

	-- Parry is not affected by the feint lockout.
	test("parry is allowed right after a feint", function()
		local s = swinging("Right", T0)
		local t = T0 + 0.1
		R.input(s, "Feint", t, 1, P)
		expect.eq(R.input(s, "Parry", t + 0.01, 2, P).kind, "Start")
	end)

	-- The feint window closes Feint.Cutoff before release.
	test("feint after the cutoff is ignored and the attack goes on", function()
		local s = swinging("Right", T0)
		local t = T0 + A.Right.windup - P.Feint.Cutoff * 0.5
		expect.eq(R.input(s, "Feint", t, 1, P).kind, "Ignored")
		expect.eq(s.action, "Right")
		expect.near(stam(s, t), P.Stamina.Max - P.Stamina.AttackCost.Strike, "no feint cost")
	end)

	-- No feinting in release.
	test("feint during release is ignored", function()
		local s = swinging("Right", T0)
		expect.eq(R.input(s, "Feint", T0 + A.Right.windup + 0.05, 1, P).kind, "Ignored")
	end)

	-- Not enough stamina: no feint.
	test("feint needs FeintCost stamina", function()
		local s = swinging("Right", T0)
		s.stamina, s.staminaAt, s.regenAt = P.Stamina.FeintCost - 1, T0, T0 + 10
		expect.eq(R.input(s, "Feint", T0 + 0.1, 1, P).kind, "Ignored")
		expect.eq(s.action, "Right")
	end)

	-- Parry pressed in a feintable windup feints into a parry at once.
	test("parry during windup is a feint-to-parry", function()
		local s = swinging("Overhead", T0)
		local t = T0 + 0.15
		local r = R.input(s, "Parry", t, 2, P)
		expect.eq(r.kind, "FeintParry")
		expect.eq(s.action, "Parry")
		expect.near(s.began, t, "parry start")
		expect.near(stam(s, t), P.Stamina.Max - P.Stamina.AttackCost.Strike - P.Stamina.FeintCost, "feint cost")
	end)

	-- The server, judging a feint that left the client just before the cutoff,
	-- accepts it with InputSlack; strict judging would not.
	test("lenient server accepts a feint claimed just before the cutoff", function()
		local t = T0 + A.Right.windup - P.Feint.Cutoff + P.Validation.InputSlack * 0.5
		local strict = swinging("Right", T0)
		expect.eq(R.input(strict, "Feint", t, 1, P, "Feint", false).kind, "Ignored", "strict")
		local lenient = swinging("Right", T0)
		expect.eq(R.input(lenient, "Feint", t, 1, P, "Feint", true).kind, "Feint", "lenient")
	end)

	-- A feint that reaches the server before its attack could start there
	-- cancels the waiting attack instead of letting it start later.
	test("feint cancels an attack still queued on the server", function()
		local s = fresh()
		s.lockUntil = T0 + 0.2
		expect.eq(R.input(s, "Right", T0, 1, P, "Start", true).kind, "Queued")
		expect.eq(R.input(s, "Feint", T0 + 0.05, 1, P, "Feint", true).kind, "Feint")
		R.tick(s, T0 + 1, P)
		expect.eq(s.action, nil)
	end)

	-- Morph ------------------------------------------------------------------------------

	-- Attack input of the other type in the morph window switches the attack,
	-- keeps seq, costs MorphCost and keeps Morph.Keep of the windup progress.
	test("morph strike to stab keeps part of the windup", function()
		local s = swinging("Right", T0)
		local p = 0.4
		local t = T0 + A.Right.windup * p
		local r = R.input(s, "Stab", t, 7, P)
		expect.eq(r.kind, "Morph")
		expect.eq(s.action, "Stab")
		expect.eq(s.seq, 1, "seq kept")
		expect.near(t - s.start, p * P.Morph.Keep * A.Stab.windup, "time into the stab windup")
		expect.near(stam(s, t), P.Stamina.Max - P.Stamina.AttackCost.Strike - P.Stamina.MorphCost, "stamina")
	end)

	test("morph stab to strike uses the strike named", function()
		local s = swinging("Stab", T0)
		expect.eq(R.input(s, "Overhead", T0 + 0.1, 1, P).kind, "Morph")
		expect.eq(s.action, "Overhead")
	end)

	-- The morph window closes Morph.Cutoff before release.
	test("morph after the morph cutoff is ignored", function()
		local s = swinging("Right", T0)
		expect.eq(R.input(s, "Stab", T0 + A.Right.windup - P.Morph.Cutoff * 0.5, 1, P).kind, "Ignored")
		expect.eq(s.action, "Right")
	end)

	-- A strike pressed while winding up a strike does nothing.
	test("same-type input during windup is not a morph", function()
		local s = swinging("Right", T0)
		expect.eq(R.input(s, "Left", T0 + 0.1, 1, P).kind, "Ignored")
		expect.eq(s.action, "Right")
	end)

	-- Combo --------------------------------------------------------------------------------

	-- Attack input in release chains: next release lands Combo.Time after this
	-- release ends, with a new seq and chain count.
	test("combo after a miss: timing, seq, chain", function()
		local s = swinging("Right", T0)
		local rEnd = T0 + A.Right.windup + A.Right.release
		local r = R.input(s, "Left", rEnd - 0.1, 2, P)
		expect.eq(r.kind, "Combo")
		R.tick(s, rEnd + 0.001, P)
		local began = math.max(rEnd, rEnd + P.Combo.Time.Strike - A.Left.windup)
		R.tick(s, began + 0.001, P)
		expect.eq(s.action, "Left", "combo action")
		expect.eq(s.seq, 2, "combo seq")
		expect.eq(s.chain, 1, "chain")
		expect.near(s.start + A.Left.windup, rEnd + P.Combo.Time.Strike, "combo release start")
	end)

	-- A combo is faster than recovering and starting fresh.
	test("combo release comes sooner than recovery + fresh windup", function()
		local comboRelease = A.Right.windup + A.Right.release + P.Combo.Time.Strike
		local freshRelease = R.duration("Right", P) + A.Right.windup
		expect.truthy(comboRelease < freshRelease, "combo faster")
	end)

	-- Combos work after a hit too, and a hit costs no stamina.
	test("combo after a hit, no miss cost", function()
		local s = swinging("Right", T0)
		s.hitAny = true
		local rEnd = T0 + A.Right.windup + A.Right.release
		R.input(s, "Stab", rEnd - 0.05, 2, P)
		R.tick(s, rEnd + 1, P)
		-- both attacks were thrown (the chained stab has begun by now), neither missed
		expect.near(s.stamina, P.Stamina.Max - P.Stamina.AttackCost.Strike - P.Stamina.AttackCost.Stab, "no miss cost")
		expect.eq(s.chain >= 1, true, "chained")
	end)

	-- Combo input shortly after release end (LateInput) still chains.
	test("late combo input in early recovery chains", function()
		local s = swinging("Right", T0)
		local rEnd = T0 + A.Right.windup + A.Right.release
		R.tick(s, rEnd + 0.01, P)
		expect.eq(R.input(s, "Right", rEnd + P.Combo.LateInput * 0.5, 2, P).kind, "Combo")
		R.tick(s, rEnd + P.Combo.Time.Strike, P)
		expect.eq(s.seq, 2)
		expect.near(s.start + A.Right.windup, rEnd + P.Combo.Time.Strike, "release time")
	end)

	-- A parried swing cannot combo; its queued combo is dropped.
	test("no combo out of a parried swing", function()
		local s = swinging("Right", T0)
		local t = T0 + A.Right.windup + 0.05
		R.input(s, "Left", t, 2, P)
		R.onStopped(s, t + 0.02, P)
		R.tick(s, t + 2, P)
		expect.eq(s.seq, 1, "no combo started")
		expect.eq(R.classify(s, "Left", t + 0.1, P) == "Combo", false)
	end)

	-- Jitter: the server may still be a hair before release when a combo claim
	-- arrives; it must stay a combo, not become a morph.
	test("lenient combo claim just before server release stays a combo", function()
		local s = swinging("Right", T0)
		local t = T0 + A.Right.windup - P.Validation.InputSlack * 0.5
		local r = R.input(s, "Stab", t, 2, P, "Combo", true)
		expect.eq(r.kind, "Combo")
		expect.eq(s.action, "Right", "not morphed")
	end)

	-- Stamina: misses --------------------------------------------------------------------

	test("a missed swing costs MissCost at release end", function()
		local s = swinging("Right", T0)
		local rEnd = T0 + A.Right.windup + A.Right.release
		R.tick(s, rEnd + 0.01, P)
		expect.near(stam(s, rEnd + 0.01), P.Stamina.Max - P.Stamina.AttackCost.Strike - P.Stamina.MissCost.Strike)
	end)

	test("second miss in one combo costs double", function()
		local s = swinging("Right", T0)
		local rEnd = T0 + A.Right.windup + A.Right.release
		R.input(s, "Left", rEnd - 0.05, 2, P)
		local rEnd2 = rEnd + P.Combo.Time.Strike + A.Left.release
		R.tick(s, rEnd + 0.01, P)
		R.tick(s, rEnd2 - 0.2, P)
		R.tick(s, rEnd2 + 0.01, P)
		local m = P.Stamina.MissCost.Strike
		expect.near(stam(s, rEnd2 + 0.01), P.Stamina.Max - 2 * P.Stamina.AttackCost.Strike - m - m * P.Stamina.MissStreakMult)
	end)

	test("a fresh attack resets the miss streak", function()
		local s = swinging("Right", T0)
		local finish = T0 + R.duration("Right", P)
		R.tick(s, finish + 0.01, P)
		R.input(s, "Left", finish + 0.1, 2, P)
		local rEnd = finish + 0.1 + A.Left.windup + A.Left.release
		R.tick(s, rEnd - 0.01, P)
		local before = stam(s, rEnd) -- regen since the first miss included
		R.tick(s, rEnd + 0.01, P)
		expect.near(stam(s, rEnd + 0.01), before - P.Stamina.MissCost.Strike, "single miss cost")
	end)

	-- A hit that reaches the server just after it settled the release as a
	-- miss gives the miss cost back.
	test("late hit after a settled miss refunds the miss cost", function()
		local att = swinging("Right", T0)
		local rEnd = T0 + A.Right.windup + A.Right.release
		R.tick(att, rEnd + 0.05, P)
		local thrown = P.Stamina.Max - P.Stamina.AttackCost.Strike
		expect.near(stam(att, rEnd + 0.05), thrown - P.Stamina.MissCost.Strike, "charged")
		local out = R.resolveHit(att, fresh(), rEnd + 0.1, false, P)
		expect.eq(out.kind, "Hit")
		-- the miss cost comes back, and the hit pays HitGain on top
		expect.near(stam(att, rEnd + 0.1), math.min(P.Stamina.Max, thrown + P.Stamina.HitGain), "refunded")
	end)

	test("stamina waits RegenDelay, then regenerates at RegenRate up to Max", function()
		local s = fresh()
		R.spend(s, T0, 30, P)
		expect.near(stam(s, T0 + P.Stamina.RegenDelay - 0.01), P.Stamina.Max - 30, "during delay")
		expect.near(stam(s, T0 + P.Stamina.RegenDelay + 1), P.Stamina.Max - 30 + P.Stamina.RegenRate, "1 s of regen")
		expect.near(stam(s, T0 + 60), P.Stamina.Max, "capped")
	end)

	-- Weapons (Config.Weapons, Config.forWeapon) -------------------------------------------------

	local ATTACK_NAMES = { "Right", "Left", "Overhead", "Under", "Stab" }

	test("every weapon gives complete parameters; the default weapon is Config itself", function()
		expect.eq(P.forWeapon(P.DefaultWeapon), P, "default weapon")
		expect.eq(P.forWeapon(nil), P, "nil")
		expect.eq(P.forWeapon("NoSuchWeapon"), P, "unknown name")
		expect.eq(P.Weapon, P.DefaultWeapon, "Config names its weapon")
		expect.truthy(#P.WeaponOrder >= 3, "three or more weapons")
		for _, name in P.WeaponOrder do
			local def = P.Weapons[name]
			expect.truthy(def, name .. " is defined")
			local W = P.forWeapon(name)
			expect.eq(W.Weapon, name, name .. " names itself")
			expect.eq(P.forWeapon(name), W, name .. " is cached")
			for action, base in A do
				local cfg = W.Actions[action]
				expect.truthy(cfg, name .. " has " .. action)
				expect.eq(cfg.kind, base.kind, name .. " " .. action .. " kind")
				expect.truthy(cfg.windup > 0 and cfg.release > 0 and cfg.recovery > 0, name .. " " .. action .. " timings")
			end
			for guard in P.Parry.Guards do
				for _, key in { "windup", "release", "recovery" } do
					expect.eq(W.Actions[guard][key], W.Actions.Parry[key], name .. " " .. guard .. " " .. key)
				end
			end
			-- what a weapon does not list is the longsword's
			expect.eq(W.Parry, P.Parry, name .. " shares Parry")
			expect.eq(W.Combos, P.Combos, name .. " shares Combos")
			expect.eq(W.Stamina.Max, P.Stamina.Max, name .. " Stamina.Max")
			expect.eq(W.Stamina.FeintCost, P.Stamina.FeintCost, name .. " FeintCost")
			expect.truthy(W.Blade.Tip > W.Blade.Base and W.Blade.Base >= 0, name .. " blade")
			expect.truthy(W.ArmorPierce >= 0 and W.ArmorPierce <= 1, name .. " ArmorPierce")
		end
		-- the longsword's own tables were not written to
		expect.eq(A.Right.windup, P.Actions.Right.windup, "base untouched")
	end)

	-- The characters the weapons have in Mordhau, as ratios to its longsword
	-- (Config.Weapons' comment); the bands allow for rounding and tuning.
	test("greatsword and battleaxe keep Mordhau's ratios to the longsword", function()
		local G, X = P.forWeapon("Greatsword"), P.forWeapon("Battleaxe")
		local function ratio(v, base, lo, hi, what)
			local r = v / base
			expect.truthy(r >= lo and r <= hi, string.format("%s: ratio %.3f not in %.2f..%.2f", what, r, lo, hi))
		end
		for _, a in { "Right", "Left", "Overhead", "Under" } do
			ratio(G.Actions[a].windup, A[a].windup, 1.01, 1.06, "greatsword " .. a .. " windup (Mordhau x1.03)")
			ratio(G.Actions[a].release, A[a].release, 1.02, 1.08, "greatsword " .. a .. " release (x1.05)")
			ratio(G.Actions[a].damage, A[a].damage, 1.05, 1.2, "greatsword " .. a .. " damage (about a tenth more)")
			expect.truthy(G.Actions[a].recovery > A[a].recovery, "greatsword " .. a .. " recovers slower")
			ratio(X.Actions[a].windup, A[a].windup, 1.09, 1.15, "battleaxe " .. a .. " windup (x1.12)")
			ratio(X.Actions[a].release, A[a].release, 0.97, 1.03, "battleaxe " .. a .. " release (x1.0)")
			ratio(X.Actions[a].damage, A[a].damage, 1.0, 1.1, "battleaxe " .. a .. " damage on bare flesh (about equal)")
			expect.truthy(X.Actions[a].windup > G.Actions[a].windup, "battleaxe " .. a .. " winds up slowest")
		end
		ratio(G.Actions.Stab.windup, A.Stab.windup, 1.07, 1.13, "greatsword stab windup (x1.10)")
		ratio(G.Actions.Stab.release, A.Stab.release, 0.88, 0.98, "greatsword stab release (x0.93)")
		ratio(G.Actions.Stab.damage, A.Stab.damage, 1.1, 1.25, "greatsword stab damage (x1.0 to x1.25)")
		ratio(X.Actions.Stab.windup, A.Stab.windup, 0.86, 0.93, "battleaxe stab windup (x0.89)")
		ratio(X.Actions.Stab.damage, A.Stab.damage, 0.2, 0.47, "battleaxe stab damage (x0.2 to x0.47)")
		ratio(G.Combo.Time.Strike, P.Combo.Time.Strike, 1.04, 1.1, "greatsword strike combo (x1.07)")
		ratio(G.Stamina.MissCost.Strike, P.Stamina.MissCost.Strike, 1.15, 1.3, "greatsword miss cost (10 against 8)")
		expect.eq(G.Stamina.Drain.Strike, P.Stamina.Drain.Strike, "greatsword drains as the longsword does")
		expect.eq(G.Stamina.ParryNegation, P.Stamina.ParryNegation, "greatsword negates as the longsword does")
		expect.eq(X.Stamina.ParryNegation, P.Stamina.ParryNegation, "battleaxe negates as the longsword does")
		expect.truthy(X.Stamina.Drain.Strike > P.Stamina.Drain.Strike, "the axe is dearer to parry (this game's addition)")
		-- through plate: Mordhau's axe does x1.3 to x1.4 the longsword's strike, the greatsword x1.1 to x1.2
		local function throughPlate(W, a)
			return W.Actions[a].damage * R.armorDamage("Plate", "Strike", W)
		end
		ratio(throughPlate(X, "Right"), throughPlate(P, "Right"), 1.3, 1.6, "battleaxe strike through plate")
		ratio(throughPlate(G, "Right"), throughPlate(P, "Right"), 1.1, 1.3, "greatsword strike through plate")
		expect.truthy(X.ArmorPierce > G.ArmorPierce and G.ArmorPierce > P.ArmorPierce, "the axe ignores the most armour")
		-- shape
		expect.truthy(G.Blade.Tip > P.Blade.Tip * 1.14, "greatsword reaches further (Mordhau x1.14 or more)")
		expect.truthy(X.Blade.Edge > 0 and P.Blade.Edge == 0, "only the axe's edge stands off its haft")
		expect.truthy(X.Blade.Tip - X.Blade.Base < (P.Blade.Tip - P.Blade.Base) / 2, "the axe hits with a short head")
	end)

	test("a fighter acts on its own weapon's timings and costs", function()
		local G = P.forWeapon("Greatsword")
		local s = R.new(T0, G)
		expect.eq(R.input(s, "Right", T0, 1, G).kind, "Start", "start")
		expect.near(R.staminaAt(s, T0, G), G.Stamina.Max - G.Stamina.AttackCost.Strike, "greatsword swing cost")
		local between = T0 + (A.Right.windup + G.Actions.Right.windup) / 2
		expect.eq((R.phaseOf(s, between, G)), "Windup", "still winding up where a longsword would be released")
		local l = swinging("Right", T0)
		expect.eq((R.phaseOf(l, between, P)), "Release", "the longsword is")
		expect.near(R.duration("Right", G), G.Actions.Right.windup + G.Actions.Right.release + G.Actions.Right.recovery, "duration")
	end)

	-- What a parry costs: the attacker's Drain less the defender's ParryNegation.
	test("resolveHit takes the attacker's and the defender's weapons separately", function()
		local X = P.forWeapon("Battleaxe")
		-- axe strike into a longsword guard
		local att = R.new(T0, X)
		R.input(att, "Right", T0, 1, X)
		local t = T0 + X.Actions.Right.windup + 0.1
		local def = fresh()
		R.input(def, "ParryLeft", t - 0.1, 1, P)
		local out = R.resolveHit(att, def, t, true, X, P)
		expect.eq(out.kind, "Parried", "axe parried")
		expect.near(stam(def, t), P.Stamina.Max - (X.Stamina.Drain.Strike - P.Stamina.ParryNegation), "longsword pays the axe's drain less its own negation")
		expect.near(att.lockUntil, t + X.ParriedStun, "attacker stunned")
		-- longsword strike into an axe guard
		att = swinging("Right", T0)
		t = T0 + A.Right.windup + 0.1
		def = R.new(T0, X)
		R.input(def, "ParryLeft", t - 0.1, 1, X)
		out = R.resolveHit(att, def, t, true, P, X)
		expect.eq(out.kind, "Parried", "longsword parried")
		expect.near(R.staminaAt(def, t, X), X.Stamina.Max - (P.Stamina.Drain.Strike - X.Stamina.ParryNegation), "axe pays the longsword's drain less its own negation")
		-- a hit lands by the attacker's rules and flinches by the defender's
		att = R.new(T0, X)
		R.input(att, "Right", T0, 1, X)
		def = fresh()
		R.input(def, "Overhead", T0 + 0.3, 1, P)
		out = R.resolveHit(att, def, T0 + X.Actions.Right.windup + 0.05, false, X, P)
		expect.eq(out.kind, "Hit", "hit")
		expect.truthy(out.flinched, "longsword windup flinched")
		expect.near(R.staminaAt(att, T0 + X.Actions.Right.windup + 0.05, X), X.Stamina.Max - X.Stamina.AttackCost.Strike + math.min(X.Stamina.AttackCost.Strike, X.Stamina.HitGain), "HitGain, capped at Max")
	end)

	-- ArmorPierce: the share of the armour's protection the weapon ignores.
	test("armour protects less against a weapon that pierces it", function()
		local X = P.forWeapon("Battleaxe")
		for set, cfg in P.Armor do
			for kind, m in cfg.Damage do
				expect.near(R.armorDamage(set, kind, P), 1 - (1 - m) * (1 - P.ArmorPierce), "longsword vs " .. set .. " " .. kind)
				expect.near(R.armorDamage(set, kind, X), 1 - (1 - m) * (1 - X.ArmorPierce), "battleaxe vs " .. set .. " " .. kind)
				expect.truthy(R.armorDamage(set, kind, X) > R.armorDamage(set, kind, P), "the axe gets more through " .. set)
				expect.truthy(R.armorDamage(set, kind, X) <= 1, "never more than bare")
			end
		end
		expect.eq(R.armorDamage(nil, "Strike", X), 1, "no armour")
		expect.eq(P.ArmorPierce, 0, "the longsword pierces nothing: armour numbers mean what they say")
	end)

	-- Stamina economy ---------------------------------------------------------------------------

	test("throwing an attack costs AttackCost at once, a parry nothing", function()
		local s = swinging("Right", T0)
		expect.near(stam(s, T0), P.Stamina.Max - P.Stamina.AttackCost.Strike, "strike")
		s = swinging("Stab", T0)
		expect.near(stam(s, T0), P.Stamina.Max - P.Stamina.AttackCost.Stab, "stab")
		local d = fresh()
		R.input(d, "ParryLeft", T0, 1, P)
		expect.near(stam(d, T0), P.Stamina.Max, "raising a guard is free")
	end)

	test("a riposte costs nothing to throw", function()
		local t = T0 + A.Right.windup + 0.1
		local att, def = swinging("Right", T0), fresh()
		R.input(def, "ParryLeft", t - 0.1, 1, P)
		expect.eq(R.resolveHit(att, def, t, true, P).kind, "Parried", "parried")
		local after = stam(def, t)
		expect.eq(R.input(def, "Overhead", t + 0.01, 2, P).kind, "Start", "riposte")
		expect.truthy(def.riposte, "is a riposte")
		expect.near(stam(def, t + 0.01), after, "no AttackCost")
	end)

	test("landing a hit pays HitGain back, capped at Max, and does not restart the regen delay", function()
		local att = swinging("Right", T0)
		R.spend(att, T0, 30, P)
		local t = T0 + A.Right.windup + 0.1
		local before, regenAt = stam(att, t), att.regenAt
		expect.eq(R.resolveHit(att, fresh(), t, false, P).kind, "Hit", "hit")
		expect.near(stam(att, t), before + P.Stamina.HitGain, "gain")
		expect.eq(att.regenAt, regenAt, "regen delay untouched")
		att = swinging("Right", T0)
		R.resolveHit(att, fresh(), t, false, P)
		expect.near(stam(att, t), P.Stamina.Max, "capped")
	end)

	-- The budget the numbers are meant to give (Config.Stamina's comment).
	test("stamina runs out in a fight: the budget holds", function()
		local S = P.Stamina
		local parry = S.Drain.Strike - S.ParryNegation
		local parries = math.ceil(S.Max / parry)
		expect.truthy(parries >= 6 and parries <= 9, "a pure defender lasts 6 to 9 strikes (" .. parries .. ")")
		expect.truthy(S.AttackCost.Strike * 2 <= parry, "attacking is at most half as dear as parrying")
		expect.truthy(S.AttackCost.Strike + S.MissCost.Strike >= parry, "a miss costs at least a parry")
		expect.truthy(S.HitGain > S.AttackCost.Strike, "a landed hit more than pays for itself")
		expect.truthy(S.ChamberCost > parry, "a chamber is dearer than a parry")
		expect.truthy(S.RegenRate * S.RegenDelay < parry * 1.5, "a short breather does not undo a parry and a half")
		-- driven through the rules: parry strike after strike with no rest
		local def, t, blocked = fresh(), T0, 0
		for i = 1, 20 do
			local att = swinging("Right", t)
			local hitAt = t + A.Right.windup + 0.1
			R.tick(def, hitAt - 0.15, P)
			R.input(def, "ParryLeft", hitAt - 0.1, i, P)
			local out = R.resolveHit(att, def, hitAt, true, P)
			if out.disarmed or out.kind ~= "Parried" then
				break
			end
			blocked += 1
			t = hitAt + 0.75 -- past the parry's recovery, well inside the regen delay
		end
		expect.eq(blocked, parries - 1, "disarmed on strike number " .. parries)
	end)

	-- Named combos (Config.Combos) -----------------------------------------------------------

	-- Throws seq as one chain (each next attack input late in the release
	-- before it); landed[i] = true marks attack i as having connected.
	local function chained(seq, landed)
		local s = swinging(seq[1], T0)
		for i = 2, #seq do
			local cfg = A[s.action]
			local rEnd = s.start + cfg.windup + cfg.release
			if landed and landed[i - 1] then
				s.hitAny = true
			end
			expect.eq(R.input(s, seq[i], rEnd - 0.05, i, P).kind, "Combo", "step " .. i .. " chains")
			R.tick(s, rEnd + 0.001, P)
			expect.truthy(s.combo, "step " .. i .. " scheduled")
			R.tick(s, s.combo.began + 0.001, P)
			expect.eq(s.action, seq[i], "step " .. i .. " action")
		end
		return s
	end

	test("combo list is well formed", function()
		local C = P.Combos
		expect.truthy(typeof(C.NeedHits) == "number" and C.NeedHits >= 0, "NeedHits")
		expect.truthy(#C.List >= 3, "several combos")
		local names = {}
		for _, def in C.List do
			expect.truthy(typeof(def.name) == "string" and not names[def.name], "unique name " .. tostring(def.name))
			names[def.name] = true
			expect.truthy(#def.sequence >= 2, def.name .. " has two or more attacks")
			expect.truthy(C.NeedHits <= #def.sequence - 1, def.name .. " can meet NeedHits")
			for _, action in def.sequence do
				expect.truthy(A[action] and A[action].kind ~= "Parry", def.name .. ": " .. tostring(action) .. " is an attack")
			end
			expect.truthy(def.Damage == nil or def.Damage >= 1, def.name .. " Damage >= 1")
			expect.truthy(def.Speed == nil or (def.Speed > 0 and def.Speed <= 1), def.name .. " Speed in (0, 1]")
			expect.truthy(def.Drain == nil or def.Drain >= 0, def.name .. " Drain >= 0")
			expect.truthy(def.Damage or def.Speed or def.Drain, def.name .. " does something")
		end
	end)

	test("comboMatch finds a sequence at the end of the chain, the longest one", function()
		for _, def in P.Combos.List do
			local seq = def.sequence
			expect.eq(R.comboMatch(seq, P), def, def.name .. " exact")
			local partial = table.clone(seq)
			table.remove(partial)
			local m = R.comboMatch(partial, P)
			expect.truthy(m == nil or #m.sequence < #seq, def.name .. " not matched before its finisher")
		end
		expect.eq(R.comboMatch({}, P), nil, "empty")
		expect.eq(R.comboMatch({ "Right" }, P), nil, "a single attack")
		-- Executioner ends with Cleaver's three attacks: the longer one wins
		expect.eq(R.comboMatch({ "Stab", "Right", "Left", "Overhead" }, P).name, "Executioner", "longest")
		expect.eq(R.comboMatch({ "Under", "Right", "Left", "Overhead" }, P).name, "Cleaver", "suffix")
		expect.eq(R.comboMatch({ "Right", "Left", "Overhead", "Stab" }, P), nil, "sequence not at the end")
	end)

	test("a single attack and an unlisted chain finish nothing", function()
		local s = swinging("Overhead", T0)
		expect.eq((R.finisher(s, P)), nil, "fresh attack")
		expect.eq(R.finisherDamage(s, P), 1, "damage")
		expect.eq(R.finisherDrain(s, P), 0, "drain")
		s = chained({ "Right", "Right", "Right" }, { true, true })
		expect.eq((R.finisher(s, P)), nil, "unlisted chain")
		expect.eq(R.finisherDamage(s, P), 1, "damage")
	end)

	-- Cleaver = Right, Left, Overhead: Damage 1.35, no Speed, no Drain.
	test("a chained sequence makes its last attack the finisher; a landed hit empowers it", function()
		local s = chained({ "Right", "Left", "Overhead" }, { true })
		local def, hot = R.finisher(s, P)
		expect.eq(def and def.name, "Cleaver", "finisher")
		expect.truthy(hot, "empowered by the first hit")
		expect.near(R.finisherDamage(s, P), 1.35, "damage")
		expect.eq(R.finisherDrain(s, P), 0, "Cleaver has no drain")
		s = chained({ "Right", "Left", "Overhead" }, { false, true })
		expect.truthy(select(2, R.finisher(s, P)), "empowered by the second hit")
	end)

	test("with no earlier hit the finisher is named but not empowered", function()
		expect.eq(P.Combos.NeedHits, 1, "NeedHits")
		local s = chained({ "Right", "Left", "Overhead" }, nil)
		local def, hot = R.finisher(s, P)
		expect.eq(def and def.name, "Cleaver", "still the finisher")
		expect.falsy(hot, "not empowered")
		expect.eq(R.finisherDamage(s, P), 1, "no damage bonus")
		-- the finisher's own hit does not count toward itself
		s.hitAny = true
		expect.falsy(select(2, R.finisher(s, P)), "own hit does not empower")
	end)

	-- Skewer = Overhead, Under, Stab with Speed 0.75: the stab's release starts
	-- 0.75 x Combo.Time.Stab after the Under's release ends, hits or no hits.
	test("a finisher's Speed brings it out sooner, with or without hits", function()
		for _, landed in { false, true } do
			local s = chained({ "Overhead", "Under" }, if landed then { true } else nil)
			local rEnd = s.start + A.Under.windup + A.Under.release
			R.input(s, "Stab", rEnd - 0.05, 3, P)
			R.tick(s, rEnd + 0.001, P)
			-- so soon that it begins the moment the Under's release ends
			expect.eq(s.action, "Stab", "stab")
			expect.near(s.start + A.Stab.windup, rEnd + P.Combo.Time.Stab * 0.75, "finisher release start")
		end
		-- an ordinary chained stab keeps the full combo time
		local s = chained({ "Right", "Left" }, nil)
		local rEnd = s.start + A.Left.windup + A.Left.release
		R.input(s, "Stab", rEnd - 0.05, 3, P)
		R.tick(s, rEnd + 0.001, P)
		R.tick(s, s.combo.began + 0.001, P)
		expect.near(s.start + A.Stab.windup, rEnd + P.Combo.Time.Stab, "plain combo release start")
	end)

	-- Undertow = Left, Right, Under with Drain 15: parrying the empowered
	-- finisher costs Drain - Negation + 15; unempowered, the usual cost.
	test("an empowered finisher costs more stamina to parry, and reports its name on a hit", function()
		for _, landed in { true, false } do
			local att = chained({ "Left", "Right", "Under" }, if landed then { true } else nil)
			local t = att.start + A.Under.windup + 0.1
			local def = fresh()
			R.input(def, "ParryLow", t - 0.1, 1, P)
			local out = R.resolveHit(att, def, t, true, P)
			expect.eq(out.kind, "Parried", "parried")
			expect.near(stam(def, t), P.Stamina.Max - drain - (if landed then 15 else 0), "defender stamina")
		end
		local att = chained({ "Left", "Right", "Under" }, { true })
		local out = R.resolveHit(att, fresh(), att.start + A.Under.windup + 0.1, false, P)
		expect.eq(out.kind, "Hit", "hit")
		expect.eq(out.finisher, "Undertow", "named")
		att = chained({ "Left", "Right", "Under" }, nil)
		out = R.resolveHit(att, fresh(), att.start + A.Under.windup + 0.1, false, P)
		expect.eq(out.finisher, nil, "not named when not empowered")
	end)

	-- A morph changes the chain's last attack: out of a finisher, or into one.
	test("morphing swaps the chain's last attack: it can lose or gain the finisher", function()
		local s = chained({ "Right", "Left", "Overhead" }, { true })
		expect.eq(R.input(s, "Stab", s.began + 0.05, s.seq, P).kind, "Morph", "morph out")
		expect.eq((R.finisher(s, P)), nil, "Right, Left, Stab finishes nothing")
		s = chained({ "Overhead", "Under", "Right" }, { true })
		expect.eq((R.finisher(s, P)), nil, "not yet")
		expect.eq(R.input(s, "Stab", s.began + 0.05, s.seq, P).kind, "Morph", "morph in")
		local def, hot = R.finisher(s, P)
		expect.eq(def and def.name, "Skewer", "morphed into Skewer")
		expect.truthy(hot, "empowered")
	end)

	test("the chain starts over with a fresh attack, and a parry clears it", function()
		local s = chained({ "Right", "Left", "Overhead" }, { true })
		R.tick(s, s.start + R.duration("Overhead", P) + 0.01, P)
		expect.eq(s.action, nil, "ended")
		expect.eq((R.finisher(s, P)), nil, "idle")
		R.input(s, "Overhead", s.endedAt + 0.5, 9, P)
		expect.eq((R.finisher(s, P)), nil, "fresh Overhead is no finisher")
		expect.eq(#s.history, 1, "history restarted")
		local d = fresh()
		R.input(d, "ParryLeft", T0, 1, P)
		expect.eq(#d.history, 0, "a parry holds no chain")
	end)

	-- Parry ------------------------------------------------------------------------------------

	local function duel(attAction, defAction, defAt)
		local att = swinging(attAction, T0)
		local def = fresh()
		if defAction then
			R.input(def, defAction, defAt, 1, P)
		end
		return att, def
	end

	-- A covered hit inside the parry window is parried: attacker knocked into
	-- recovery and locked, defender pays Drain - Negation.
	test("parry blocks a covered hit and drains Drain - Negation", function()
		local att, def = duel("Right", "Parry", T0 + 0.3)
		local t = T0 + A.Right.windup + 0.1
		local out = R.resolveHit(att, def, t, true, P)
		expect.eq(out.kind, "Parried")
		expect.truthy(att.stopped, "attacker stopped")
		expect.eq((R.phaseOf(att, t, P)), "Recovery", "attacker in recovery")
		expect.near(att.lockUntil, t + P.ParriedStun, "attack lockout")
		expect.near(stam(def, t), P.Stamina.Max - drain, "defender stamina")
	end)

	-- Parry is directional: not covered means hit, and the parry is flinched away.
	test("uncovered hit goes through a parry and flinches it", function()
		local att, def = duel("Right", "Parry", T0 + 0.3)
		local t = T0 + A.Right.windup + 0.1
		local out = R.resolveHit(att, def, t, false, P)
		expect.eq(out.kind, "Hit")
		expect.truthy(out.flinched, "flinched")
		expect.eq(def.action, nil)
	end)

	-- Directional parrying (Config.Parry.Guards) ---------------------------------------------
	-- Expected pairs are the design, written out here: sides are the defender's,
	-- an attacker's Right strike arrives on the defender's left, a thrust is
	-- beaten aside by either side guard.
	local STOPS = {
		ParryLeft = { Right = true, Stab = true },
		ParryRight = { Left = true, Stab = true },
		ParryHigh = { Overhead = true },
		ParryLow = { Under = true },
	}
	local ATTACKS = { "Right", "Left", "Overhead", "Under", "Stab" }

	test("directional parrying is on and every guard is a parry with the plain parry's timing", function()
		expect.eq(P.Parry.Directional, true, "Directional")
		for guard in STOPS do
			local cfg = A[guard]
			expect.truthy(cfg, guard .. " is an action")
			expect.eq(cfg.kind, "Parry", guard .. " kind")
			for _, key in { "windup", "release", "recovery" } do
				expect.eq(cfg[key], A.Parry[key], guard .. " " .. key)
			end
		end
	end)

	test("parryStops matches the guard table for every guard and attack", function()
		for guard, stops in STOPS do
			for _, attack in ATTACKS do
				expect.eq(R.parryStops(guard, attack, P), stops[attack] == true, guard .. " vs " .. attack)
			end
		end
	end)

	test("every attack has a guard that stops it, and one that does not", function()
		for _, attack in ATTACKS do
			local right = R.guardsFor(attack, P)
			expect.truthy(#right >= 1 and right[1] ~= "Parry", attack .. " has a guard")
			local wrong = 0
			for guard in STOPS do
				if not R.parryStops(guard, attack, P) then
					wrong += 1
				end
			end
			expect.truthy(wrong >= 1, attack .. " can be misread")
			for _, guard in right do
				expect.truthy(STOPS[guard][attack], guard .. " stops " .. attack)
			end
		end
	end)

	test("the plain parry and unknown guards stop everything", function()
		for _, attack in ATTACKS do
			expect.truthy(R.parryStops("Parry", attack, P), "Parry vs " .. attack)
			expect.truthy(R.parryStops(nil, attack, P), "nil vs " .. attack)
		end
	end)

	test("players may not send the plain parry while guards are directional", function()
		expect.falsy(R.inputAllowed("Parry", P), "Parry")
		for guard in STOPS do
			expect.truthy(R.inputAllowed(guard, P), guard)
		end
		expect.truthy(R.inputAllowed("Right", P), "Right")
		expect.truthy(R.inputAllowed("Feint", P), "Feint")
	end)

	-- The right guard parries exactly as the plain parry does.
	test("the right guard parries: attacker stopped, defender drained", function()
		for guard, stops in STOPS do
			for attack in stops do
				local cfg = A[attack]
				local t = T0 + cfg.windup + 0.1
				local att, def = duel(attack, guard, t - 0.1)
				local out = R.resolveHit(att, def, t, true, P)
				expect.eq(out.kind, "Parried", guard .. " vs " .. attack)
				expect.falsy(out.wrongGuard, "not a wrong guard")
				expect.truthy(att.stopped, "attacker stopped")
				local cost = math.max(0, P.Stamina.Drain[cfg.kind] - P.Stamina.ParryNegation)
				expect.near(stam(def, t), P.Stamina.Max - cost, "defender stamina")
			end
		end
	end)

	-- The wrong guard is no parry: the hit lands, is flagged, and flinches the guard away.
	test("the wrong guard is hit, flagged and flinched, in time and aimed or not", function()
		for guard, stops in STOPS do
			for _, attack in ATTACKS do
				if not stops[attack] then
					local t = T0 + A[attack].windup + 0.1
					local att, def = duel(attack, guard, t - 0.1)
					local out = R.resolveHit(att, def, t, true, P)
					expect.eq(out.kind, "Hit", guard .. " vs " .. attack)
					expect.eq(out.wrongGuard, true, guard .. " vs " .. attack .. " flagged")
					expect.truthy(out.flinched, "flinched")
					expect.falsy(att.stopped, "attacker goes on")
					expect.truthy(att.hitAny, "attack connected")
					expect.near(stam(def, t), P.Stamina.Max, "no drain for a failed guard")
				end
			end
		end
	end)

	-- Not flagged when the parry would have failed anyway (not aimed, or too late).
	test("a hit is only called a wrong guard when the parry was otherwise good", function()
		local t = T0 + A.Right.windup + 0.1
		local att, def = duel("Right", "ParryRight", t - 0.1)
		expect.falsy(R.resolveHit(att, def, t, false, P).wrongGuard, "not covered")
		att, def = duel("Right", "ParryRight", T0)
		local late = T0 + A.Parry.windup + A.Parry.release + P.Parry.LateTolerance + 0.05
		expect.falsy(R.resolveHit(att, def, math.max(late, T0 + A.Right.windup + 0.01), true, P).wrongGuard, "window over")
	end)

	-- A riposte keeps the guard it came from: the block still only covers that side.
	test("the guard held through a riposte still decides what is stopped", function()
		local t = T0 + A.Right.windup + 0.1
		local att, def = duel("Right", "ParryLeft", t - 0.1)
		expect.eq(R.resolveHit(att, def, t, true, P).kind, "Parried", "first parry")
		expect.eq(R.input(def, "Overhead", t + 0.01, 2, P).kind, "Start", "riposte starts")
		expect.truthy(def.riposte, "is a riposte")
		expect.eq(def.parryGuard, "ParryLeft", "guard kept")
		local second = swinging("Left", t - A.Left.windup)
		local out = R.resolveHit(second, def, t + 0.03, true, P)
		expect.eq(out.kind, "Hit", "Left is not stopped by the left guard's window")
		local third = swinging("Stab", t - A.Stab.windup)
		local att3, def3 = duel("Right", "ParryLeft", t - 0.1)
		R.resolveHit(att3, def3, t, true, P)
		R.input(def3, "Overhead", t + 0.01, 2, P)
		expect.eq(R.resolveHit(third, def3, t + 0.03, true, P).kind, "Parried", "a stab is still stopped by it")
	end)

	-- Turning directional parrying off restores the all-round parry for guards too.
	test("with Directional off every guard stops every attack", function()
		local was = P.Parry.Directional
		P.Parry.Directional = false
		local ok, err = pcall(function()
			for guard in STOPS do
				for _, attack in ATTACKS do
					expect.truthy(R.parryStops(guard, attack, P), guard .. " vs " .. attack)
				end
			end
			expect.truthy(R.inputAllowed("Parry", P), "plain parry allowed")
			expect.eq(R.guardsFor("Right", P)[1], "Parry", "guardsFor")
		end)
		P.Parry.Directional = was
		if not ok then
			error(err, 0)
		end
	end)

	-- After the window (plus tolerance) the parry no longer blocks.
	test("hit after the parry window lands", function()
		local att, def = duel("Right", "Parry", T0)
		local pc = A.Parry
		local t = T0 + pc.windup + pc.release + P.Parry.LateTolerance + 0.05
		att.start = t - A.Right.windup - 0.1 -- attacker in release at t
		att.began = att.start
		expect.eq(R.resolveHit(att, def, t, true, P).kind, "Hit")
	end)

	-- A parried attacker cannot attack for ParriedStun but may parry after
	-- ParriedParryLock (so a riposte can be defended).
	test("parried attacker: parry allowed after ParriedParryLock, attack after ParriedStun", function()
		local att, def = duel("Right", "Parry", T0 + 0.3)
		local t = T0 + A.Right.windup + 0.1
		R.resolveHit(att, def, t, true, P)
		expect.eq(R.classify(att, "Parry", t + P.ParriedParryLock * 0.5, P), "Ignored", "parry too soon")
		expect.eq(R.classify(att, "Parry", t + P.ParriedParryLock + 0.01, P), "Start", "parry allowed")
		expect.eq(R.classify(att, "Right", t + P.ParriedStun * 0.9, P), "Queued", "attack still locked")
	end)

	-- A second parry soon after a successful one is free.
	test("easy parry right after a successful parry costs nothing", function()
		local att, def = duel("Right", "Parry", T0 + 0.3)
		local t = T0 + A.Right.windup + 0.1
		R.resolveHit(att, def, t, true, P)
		local t2 = t + 0.1
		expect.eq(R.input(def, "Parry", t2, 2, P).kind, "Start", "chain parry")
		local att2 = swinging("Left", t2 - A.Left.windup)
		local before = stam(def, t2 + 0.05)
		expect.eq(R.resolveHit(att2, def, t2 + 0.05, true, P).kind, "Parried")
		expect.near(stam(def, t2 + 0.05), before, "no drain")
	end)

	-- Too little stamina to absorb the block: the block holds but the defender
	-- is disarmed for DisarmTime and cannot act.
	test("parry with too little stamina disarms", function()
		local att, def = duel("Right", "Parry", T0 + 0.3)
		def.stamina, def.staminaAt, def.regenAt = drain - 1, T0, T0 + 10
		local t = T0 + A.Right.windup + 0.1
		local out = R.resolveHit(att, def, t, true, P)
		expect.eq(out.kind, "Parried", "still blocked")
		expect.truthy(out.disarmed, "disarmed")
		expect.eq(def.action, nil)
		expect.eq(R.classify(def, "Parry", t + P.Stamina.DisarmTime * 0.5, P), "Ignored", "no parry while disarmed")
		expect.eq(R.classify(def, "Right", t + P.Stamina.DisarmTime + 0.01, P), "Start", "armed again")
	end)

	-- Parry timing (Mordhau: 325 ms window, ~600-675 ms recovery, ~1000 ms for a failed parry)
	local pc = A.Parry
	local window = pc.windup + pc.release -- the block is up from the press
	local whole = R.duration("Parry", P)
	-- an attacker whose Right is in release at time t
	local function strikingAt(t)
		return swinging("Right", t - A.Right.windup - 0.1)
	end

	test("parry numbers follow Mordhau: 325 ms window, 600-675 ms recovery, ~1.0 s in all", function()
		expect.near(window, 0.325, "block window", 1e-6)
		expect.truthy(pc.recovery >= 0.6 - 1e-9 and pc.recovery <= 0.675 + 1e-9, "recovery " .. pc.recovery)
		expect.near(whole, 1.0, "failed parry total", 0.03)
		expect.truthy(pc.windup <= 0.1, "the raise is quick")
	end)

	-- A parry that blocks nothing holds the fighter for the whole parry: every
	-- attack and a second parry are refused (only buffered) until it ends.
	test("failed parry: no attack and no parry until the full ~1.0 s has passed", function()
		local s = fresh()
		expect.eq(R.input(s, "Parry", T0, 1, P).kind, "Start", "parry")
		for _, dt in { 0.02, window * 0.5, window + 0.01, window + pc.recovery * 0.5, whole - 0.01 } do
			local t = T0 + dt
			local at = string.format(" at %.3f", dt)
			expect.eq(R.classify(s, "Right", t, P), "Queued", "strike" .. at)
			expect.eq(R.classify(s, "Stab", t, P), "Queued", "stab" .. at)
			expect.eq(R.classify(s, "Parry", t, P), "Ignored", "parry" .. at)
			expect.eq(R.classify(s, "Feint", t, P), "Ignored", "feint" .. at)
			expect.eq(s.action, "Parry", "still the parry" .. at)
			expect.near(s.began, T0, "same parry" .. at)
		end
		expect.eq(R.classify(s, "Right", T0 + whole + 0.001, P), "Start", "attack after it ends")
		expect.eq(R.classify(s, "Parry", T0 + whole + 0.001, P), "Start", "parry after it ends")
	end)

	-- Mashing parry neither restarts nor extends the block: the first parry
	-- plays out, its window stays where it was, and a stale press is dropped.
	test("parry spam is refused: one block window, then the recovery", function()
		local s = fresh()
		R.input(s, "Parry", T0, 1, P)
		local seq = 1
		local t = T0 + 0.05
		while t < T0 + whole - 0.02 do -- mashed right up to the end: nothing is queued
			seq += 1
			local r = R.input(s, "Parry", t, seq, P)
			expect.eq(r.kind, "Ignored", string.format("press at %.2f", t - T0))
			expect.eq(s.queued, nil, "nothing queued")
			expect.eq(s.seq, 1, "first parry kept")
			t += 0.05
		end
		expect.near(s.parryUntil, T0 + window, "window not extended")
		expect.truthy(t > T0 + window + P.Parry.LateTolerance, "sanity: past the window")
		local out = R.resolveHit(strikingAt(t), s, t, true, P)
		expect.eq(out.kind, "Hit", "hit in the recovery lands")
		R.tick(s, T0 + whole + 0.01, P)
		expect.eq(s.action, nil, "stale presses dropped")
	end)

	-- Mashing is punished: every refused press keeps parry locked for MashLock
	-- after it, so parry only comes back once the button has been let go.
	test("mashing parry keeps it locked until the button is let go", function()
		local lock = P.Parry.MashLock
		local s = fresh()
		R.input(s, "Parry", T0, 1, P)
		local t, last = T0 + 0.08, T0
		while t < T0 + whole + 1.5 do -- mash well past the end of the parry
			expect.eq(R.classify(s, "Parry", t, P), "Ignored", string.format("mashed press at %.2f", t - T0))
			R.onParryMash(s, t, P)
			expect.eq(R.parryReady(s, t, P), false, "not ready while mashing")
			last = t
			t += 0.08
		end
		expect.eq(s.action, nil, "the one parry ended long ago")
		expect.eq(R.classify(s, "Parry", last + lock - 0.02, P), "Ignored", "still locked just before MashLock runs out")
		expect.eq(R.classify(s, "Parry", last + lock + 0.01, P), "Start", "parry is back after letting go")
		expect.eq(R.parryReady(s, last + lock + 0.01, P), true, "ready again")
		-- attacks are not caught by the parry lock
		expect.eq(R.classify(s, "Right", last + 0.01, P), "Start", "attack still allowed")
	end)

	-- One clean press per parry is never punished.
	test("a single failed parry adds no extra lock; a successful one is never locked", function()
		local s = fresh()
		R.input(s, "Parry", T0, 1, P)
		expect.eq(R.classify(s, "Parry", T0 + whole + 0.001, P), "Start", "free the moment it ends")
		local att, def = duel("Right", "Parry", T0 + 0.3)
		local t = T0 + A.Right.windup + 0.1
		expect.eq(R.resolveHit(att, def, t, true, P).kind, "Parried")
		R.onParryMash(def, t + 0.01, P)
		expect.eq(R.classify(def, "Parry", t + 0.02, P), "Start", "re-parry after a block is not locked")
	end)

	-- The server, with its StartTolerance and InputSlack, refuses the same.
	test("lenient server refuses every claim that would cut a failed parry short", function()
		local v = P.Validation
		local t = T0 + whole - v.StartTolerance - 0.05
		for _, case in { { "Right", "Start" }, { "Parry", "Start" }, { "Left", "Combo" }, { "Stab", "Morph" }, { "Parry", "FeintParry" }, { "Feint", "Feint" } } do
			local s = fresh()
			R.input(s, "Parry", T0, 1, P, "Start", true)
			local r = R.input(s, case[1], t, 2, P, case[2], true)
			expect.truthy(r.kind == "Ignored" or r.kind == "Queued", case[1] .. "/" .. case[2] .. ": " .. r.kind)
			expect.eq(s.action, "Parry", case[1] .. "/" .. case[2] .. " action")
			expect.eq(s.seq, 1, case[1] .. "/" .. case[2] .. " seq")
		end
	end)

	-- The block is up from the press to the end of the window (plus the
	-- server's latency slack), and not after: a hit then lands on a fighter
	-- stuck in the parry recovery (not flinched: the whiff penalty stands).
	test("a parry blocks only inside its window", function()
		for _, dt in { 0.01, pc.windup + 0.01, window - 0.01, window + P.Parry.LateTolerance - 0.01 } do
			local def = fresh()
			R.input(def, "Parry", T0, 1, P)
			local t = T0 + dt
			expect.eq(R.resolveHit(strikingAt(t), def, t, true, P).kind, "Parried", string.format("at %.3f", dt))
		end
		local def = fresh()
		R.input(def, "Parry", T0, 1, P)
		local t = T0 + window + P.Parry.LateTolerance + 0.01
		local out = R.resolveHit(strikingAt(t), def, t, true, P)
		expect.eq(out.kind, "Hit", "after the window")
		expect.falsy(out.flinched, "not flinched")
		expect.eq(def.action, "Parry", "still recovering")
		expect.eq(R.classify(def, "Right", t + 0.01, P), "Queued", "still locked out")
	end)

	-- A parry that blocks carries no penalty: riposte or parry again at once,
	-- even late in what would have been its recovery.
	test("successful parry: immediate riposte or re-parry, no recovery lockout", function()
		local hitAt = T0 + 0.15
		local function parried()
			local def = fresh()
			R.input(def, "Parry", T0, 1, P)
			expect.eq(R.resolveHit(strikingAt(hitAt), def, hitAt, true, P).kind, "Parried", "blocked")
			return def
		end
		local a = parried()
		expect.eq(R.input(a, "Left", hitAt + 0.01, 2, P).kind, "Start", "riposte at once")
		expect.truthy(a.riposte, "riposte")
		local b = parried()
		expect.eq(R.input(b, "Parry", hitAt + 0.01, 2, P).kind, "Start", "parry again at once")
		local c = parried()
		local late = T0 + whole - 0.05 -- in the recovery a whiff would pay
		expect.eq((R.phaseOf(c, late, P)), "Recovery", "sanity")
		expect.eq(R.classify(c, "Right", late, P), "Start", "attack late in the recovery")
		expect.eq(R.classify(c, "Parry", late, P), "Start", "parry late in the recovery")
		-- the block is extended past the window by SuccessExtend
		local d = fresh()
		R.input(d, "Parry", T0, 1, P)
		local edge = T0 + window - 0.01
		R.resolveHit(strikingAt(edge), d, edge, true, P)
		expect.near(d.parryUntil, edge + P.Parry.SuccessExtend, "extended")
	end)

	-- Riposte ------------------------------------------------------------------------------------

	test("attack right after a successful parry is a faster riposte", function()
		local att, def = duel("Right", "Parry", T0 + 0.3)
		local t = T0 + A.Right.windup + 0.1
		R.resolveHit(att, def, t, true, P)
		local r = R.input(def, "Left", t + 0.05, 2, P)
		expect.eq(r.kind, "Start")
		expect.truthy(def.riposte, "riposte")
		expect.near(def.start + A.Left.windup, t + 0.05 + A.Left.windup * P.Riposte.WindupScale, "riposte release")
	end)

	-- The server judges a riposte claim with a round trip of slack.
	test("lenient server still counts a riposte that arrives late in the window", function()
		local att, def = duel("Right", "Parry", T0 + 0.3)
		local t = T0 + A.Right.windup + 0.1
		R.resolveHit(att, def, t, true, P)
		local late = t + P.Riposte.Window + P.Validation.InputSlack
		def.action, def.endedAt = nil, t -- parry already over on the server
		R.input(def, "Left", late, 2, P, "Start", true)
		expect.truthy(def.riposte, "riposte")
	end)

	test("attack after the riposte window is a normal attack", function()
		local att, def = duel("Right", "Parry", T0 + 0.3)
		local t = T0 + A.Right.windup + 0.1
		R.resolveHit(att, def, t, true, P)
		local later = math.max(t + P.Riposte.Window + 0.05, T0 + 0.3 + R.duration("Parry", P) + 0.01)
		R.input(def, "Left", later, 2, P)
		expect.falsy(def.riposte, "riposte")
	end)

	-- The parry keeps blocking through the riposte's windup.
	test("parry stays up during the riposte windup", function()
		local att, def = duel("Right", "Parry", T0 + 0.3)
		local t = T0 + A.Right.windup + 0.1
		R.resolveHit(att, def, t, true, P)
		R.input(def, "Left", t + 0.02, 2, P)
		local att2 = swinging("Overhead", t + 0.06 - A.Overhead.windup)
		expect.eq(R.resolveHit(att2, def, t + 0.06, true, P).kind, "Parried")
		expect.eq(def.action, "Left", "riposte continues")
	end)

	-- Hyperarmor: a hit during a riposte windup does not flinch it.
	test("riposte cannot be flinched", function()
		local att, def = duel("Right", "Parry", T0 + 0.3)
		local t = T0 + A.Right.windup + 0.1
		R.resolveHit(att, def, t, true, P)
		R.input(def, "Left", t + 0.02, 2, P)
		local att2 = swinging("Overhead", t + 0.1 - A.Overhead.windup)
		local out = R.resolveHit(att2, def, t + 0.1, false, P)
		expect.eq(out.kind, "Hit")
		expect.falsy(out.flinched, "flinched")
		expect.eq(def.action, "Left")
	end)

	test("riposte cannot be feinted or morphed", function()
		local att, def = duel("Right", "Parry", T0 + 0.3)
		local t = T0 + A.Right.windup + 0.1
		R.resolveHit(att, def, t, true, P)
		R.input(def, "Left", t + 0.02, 2, P)
		expect.eq(R.classify(def, "Feint", t + 0.05, P), "Ignored", "feint")
		expect.eq(R.classify(def, "Stab", t + 0.05, P), "Ignored", "morph")
	end)

	-- Chamber -----------------------------------------------------------------------------------

	-- Attacking into the incoming attack with the same strike just in time
	-- blocks it; the chamberer's attack continues and pays like a parry.
	test("matching strike started into the attack chambers it", function()
		local hitAt = T0 + A.Right.windup + 0.1
		local att, def = duel("Right", "Right", hitAt - P.Chamber.Window * 0.6)
		local out = R.resolveHit(att, def, hitAt, true, P)
		expect.eq(out.kind, "Chambered")
		expect.truthy(att.stopped, "attacker stopped")
		expect.eq(def.action, "Right", "chamberer goes on")
		expect.near(stam(def, hitAt), P.Stamina.Max - P.Stamina.AttackCost.Strike - P.Stamina.ChamberCost, "own attack + chamber cost")
	end)

	test("stab chambers stab", function()
		local hitAt = T0 + A.Stab.windup + 0.05
		local att, def = duel("Stab", "Stab", hitAt - 0.1)
		expect.eq(R.resolveHit(att, def, hitAt, true, P).kind, "Chambered")
	end)

	test("a different strike does not chamber: hit, and the windup is flinched", function()
		local hitAt = T0 + A.Right.windup + 0.1
		local att, def = duel("Right", "Left", hitAt - 0.1)
		local out = R.resolveHit(att, def, hitAt, true, P)
		expect.eq(out.kind, "Hit")
		expect.truthy(out.flinched, "flinched")
		expect.eq(def.action, nil)
		expect.near(def.lockUntil, hitAt + P.Flinch.Lockout, "flinch lockout")
	end)

	test("stab does not chamber a strike", function()
		local hitAt = T0 + A.Right.windup + 0.1
		local att, def = duel("Right", "Stab", hitAt - 0.1)
		expect.eq(R.resolveHit(att, def, hitAt, true, P).kind, "Hit")
	end)

	test("chamber started too early (outside Chamber.Window) fails", function()
		local hitAt = T0 + A.Right.windup + 0.1
		local att, def = duel("Right", "Right", hitAt - P.Chamber.Window - 0.05)
		def.began = math.max(def.began, att.began) -- still after the attack began
		expect.eq(R.resolveHit(att, def, hitAt, true, P).kind, "Hit")
	end)

	test("an attack begun before the incoming one does not chamber it", function()
		local def = swinging("Right", T0)
		local att = swinging("Right", T0 + 0.05)
		local hitAt = T0 + 0.05 + A.Right.windup + 0.05
		expect.truthy(hitAt - def.began > 0, "sanity")
		def.start = hitAt - 0.2 -- keep the defender in its windup, begun first
		expect.eq(R.resolveHit(att, def, hitAt, true, P).kind == "Chambered", false)
	end)

	test("chamber needs the attack to be covered (in front, aimed)", function()
		local hitAt = T0 + A.Right.windup + 0.1
		local att, def = duel("Right", "Right", hitAt - 0.1)
		expect.eq(R.resolveHit(att, def, hitAt, false, P).kind, "Hit")
	end)

	test("chambers(): rule table", function()
		expect.truthy(R.chambers("Right", "Right", P), "Right/Right")
		expect.truthy(R.chambers("Overhead", "Overhead", P), "Overhead/Overhead")
		expect.falsy(R.chambers("Right", "Left", P), "Right/Left")
		expect.falsy(R.chambers("Overhead", "Under", P), "Overhead/Under")
		expect.truthy(R.chambers("Stab", "Stab", P), "Stab/Stab")
		expect.falsy(R.chambers("Stab", "Right", P), "Stab/Right")
		expect.falsy(R.chambers("Parry", "Parry", P), "Parry/Parry")
	end)

	-- Flinch -----------------------------------------------------------------------------------

	test("hit during the defender's release does not flinch", function()
		local def = swinging("Left", T0)
		local att = swinging("Right", T0)
		local t = T0 + A.Left.windup + 0.05
		local out = R.resolveHit(att, def, t, false, P)
		expect.eq(out.kind, "Hit")
		expect.falsy(out.flinched)
		expect.eq(def.action, "Left")
	end)

	test("flinched fighter may parry at once but not attack during the lockout", function()
		local hitAt = T0 + A.Right.windup + 0.1
		local att, def = duel("Right", "Left", hitAt - 0.1)
		R.resolveHit(att, def, hitAt, true, P)
		expect.eq(R.classify(def, "Parry", hitAt + 0.01, P), "Start", "parry")
		expect.eq(R.classify(def, "Right", hitAt + 0.01, P), "Queued", "attack")
	end)

	test("a stopped (parried) swing cannot hit", function()
		local att = swinging("Right", T0)
		R.onStopped(att, T0 + A.Right.windup + 0.01, P)
		local def = fresh()
		expect.eq(R.resolveHit(att, def, T0 + A.Right.windup + 0.05, false, P).kind, "None")
	end)

	-- Geometry ------------------------------------------------------------------------------------

	test("parryCovers: in front and in view", function()
		local eye = Vector3.new(0, 5, 0)
		local look = Vector3.new(0, 0, -1)
		local attacker = Vector3.new(0, 3.5, -4)
		expect.truthy(R.parryCovers(look, eye, attacker, Vector3.new(1, 5.5, -2.5), P), "blade ahead")
		expect.falsy(R.parryCovers(look, eye, Vector3.new(0, 3.5, 4), Vector3.new(0, 5, 2), P), "attacker behind")
		expect.falsy(R.parryCovers(look, eye, Vector3.new(4, 3.5, 0), Vector3.new(2, 5, 0), P), "attacker at the side")
		local sky = Vector3.new(0, 1, -0.05).Unit
		expect.falsy(R.parryCovers(sky, eye, attacker, Vector3.new(0, 4.5, -2.5), P), "looking at the sky")
	end)

	-- Turn cap --------------------------------------------------------------------------------------

	test("turn cap follows the phase and lifts on a successful parry", function()
		local s = swinging("Right", T0)
		local cap = R.turnCap(s, T0 + 0.1, P)
		expect.truthy(cap, "windup capped")
		expect.eq(cap.X, P.TurnCap.Strike.Windup.X)
		expect.eq(R.turnCap(s, T0 + A.Right.windup + 0.1, P).X, P.TurnCap.Strike.Release.X, "release")
		expect.eq(R.turnCap(s, T0 + A.Right.windup + A.Right.release + 0.1, P), P.TurnCap.Strike.Recovery, "recovery")
		expect.eq(R.turnCap(fresh(), T0, P), nil, "idle")
		local att, def = duel("Right", "Parry", T0 + 0.3)
		local t = T0 + A.Right.windup + 0.1
		expect.truthy(R.turnCap(def, t - 0.01, P), "parry capped")
		R.resolveHit(att, def, t, true, P)
		expect.eq(R.turnCap(def, t + 0.01, P), nil, "uncapped after success")
	end)

	test("maxTurn grows with time and includes the slack", function()
		local cap = P.TurnCap.Strike.Release.X
		local m = R.maxTurn("Strike", 0.5, P)
		expect.truthy(m >= cap * 0.5, "at least the cap")
		expect.near(R.maxTurn("Strike", 0, P), P.Validation.TurnSlackDeg, "slack only")
	end)

	-- Client prediction vs server authority -------------------------------------------------------

	-- The client classifies and applies an input at its time; the server gets
	-- it one-way-latency later (start and follow-up may differ by jitter) and
	-- must accept the same claim with its slack, right up to each window edge.
	test("server accepts client claims under latency jitter", function()
		local function scenario(firstInput, secondInput, secondAt, latency, jitter)
			local client = fresh()
			local server = fresh()
			local c0 = T0
			local claim1 = R.classify(client, firstInput, c0, P)
			R.input(client, firstInput, c0, 1, P, claim1)
			R.input(server, firstInput, c0 + latency, 1, P, claim1, true)
			local c1 = c0 + secondAt
			local claim2 = R.classify(client, secondInput, c1, P)
			local seq2 = if claim2 == "Feint" or claim2 == "Morph" then 1 else 2
			local mine = R.input(client, secondInput, c1, seq2, P, claim2)
			local theirs = R.input(server, secondInput, c1 + latency + jitter, seq2, P, claim2, true)
			return claim2, mine.kind, theirs.kind
		end
		local w = A.Right.windup
		local cases = {
			{ "Right", "Feint", w - P.Feint.Cutoff - 0.01, "Feint" },
			{ "Right", "Parry", w - P.Feint.Cutoff - 0.01, "FeintParry" },
			{ "Right", "Stab", w - P.Morph.Cutoff - 0.01, "Morph" },
			{ "Right", "Left", w + 0.01, "Combo" },
			{ "Right", "Left", w + A.Right.release - 0.01, "Combo" },
			{ "Stab", "Overhead", A.Stab.windup * 0.3, "Morph" },
		}
		local slack = P.Validation.InputSlack
		for _, c in cases do
			for _, latency in { 0.02, 0.08, 0.15 } do
				for _, jitter in { -slack * 0.9, 0, slack * 0.9 } do
					local claim, mine, theirs = scenario(c[1], c[2], c[3], latency, jitter)
					local what = `{c[1]}->{c[2]} at {c[3]} lat {latency} jit {jitter}`
					expect.eq(claim, c[4], what .. " claim")
					expect.eq(mine, c[4], what .. " client")
					expect.eq(theirs, c[4], what .. " server")
				end
			end
		end
	end)

	-- After the server accepts, both sides hold the same action and timeline
	-- (shifted by the latency of the first message, as BladeStart is).
	test("client and server agree on the action after a morph and a combo", function()
		local L = 0.07
		local client, server = fresh(), fresh()
		R.input(client, "Right", T0, 1, P, "Start")
		R.input(server, "Right", T0 + L, 1, P, "Start", true)
		R.input(client, "Stab", T0 + 0.2, 1, P, "Morph")
		R.input(server, "Stab", T0 + 0.2 + L, 1, P, "Morph", true)
		expect.eq(server.action, client.action, "after morph")
		expect.near(server.start - client.start, L, "timeline offset", 1e-6)
		local rEnd = client.start + A.Stab.windup + A.Stab.release
		R.input(client, "Left", rEnd - 0.05, 2, P, "Combo")
		R.input(server, "Left", rEnd - 0.05 + L, 2, P, "Combo", true)
		R.tick(client, rEnd + 1, P)
		R.tick(server, rEnd + 1 + L, P)
		expect.eq(server.seq, client.seq, "combo seq")
		expect.eq(server.action, client.action, "combo action")
		expect.near(server.start - client.start, L, "combo timeline offset", 1e-6)
	end)

	-- Spawn stamina and jumps ------------------------------------------------------------------

	-- A fresh fighter (a spawn) has exactly max stamina, now and later.
	test("a fresh state holds exactly max stamina", function()
		local s = fresh()
		expect.eq(s.stamina, P.Stamina.Max, "stored")
		expect.eq(stam(s, T0), P.Stamina.Max, "at spawn")
		expect.eq(stam(s, T0 + 5), P.Stamina.Max, "later")
	end)

	-- Spawning, falling in and landing go through these states: none costs.
	test("spawn and landing state changes never charge a jump", function()
		local s = fresh()
		local seq = {
			{ "None", "Running" },
			{ "Running", "Freefall" },
			{ "Freefall", "Landed" },
			{ "Landed", "Running" },
			{ "None", "Jumping" },
			{ "Physics", "Jumping" },
			{ "Freefall", "Jumping" },
			{ "GettingUp", "Jumping" },
			{ "FallingDown", "GettingUp" },
		}
		for i, pair in seq do
			local charged = R.onMoveState(s, pair[1], pair[2], T0 + 1 + i * 0.01, P)
			expect.falsy(charged, pair[1] .. "->" .. pair[2])
		end
		expect.eq(s.stamina, P.Stamina.Max, "stored")
		expect.eq(stam(s, T0 + 2), P.Stamina.Max, "after")
	end)

	-- Even a ground-to-Jumping change right at spawn is not a jump the player made.
	test("no jump is charged within JumpGrace of spawning", function()
		local s = fresh()
		expect.falsy(R.onMoveState(s, "Running", "Jumping", T0, P), "at spawn")
		expect.falsy(R.onMoveState(s, "Landed", "Jumping", T0 + P.Stamina.JumpGrace - 0.01, P), "inside grace")
		expect.eq(s.stamina, P.Stamina.Max)
	end)

	-- A real jump costs JumpCost exactly once, through takeoff, flight and landing.
	test("a real jump costs JumpCost once", function()
		local s = fresh()
		local t = T0 + P.Stamina.JumpGrace + 1
		expect.truthy(R.onMoveState(s, "Running", "Jumping", t, P), "takeoff charges")
		R.onMoveState(s, "Jumping", "Freefall", t + 0.1, P)
		R.onMoveState(s, "Freefall", "Jumping", t + 0.2, P)
		R.onMoveState(s, "Freefall", "Landed", t + 0.5, P)
		R.onMoveState(s, "Landed", "Running", t + 0.55, P)
		expect.near(stam(s, t + 0.6), P.Stamina.Max - P.Stamina.JumpCost, "one charge")
		expect.near(s.regenAt, t + P.Stamina.RegenDelay, "regen waits from the takeoff")
		-- jumping again straight off the landing is a second jump
		expect.truthy(R.onMoveState(s, "Landed", "Jumping", t + 0.7, P), "hop charges")
	end)

	-- Movement -----------------------------------------------------------------------------------
	local M = P.Movement

	-- Idle and unhurt: full speed, any direction given or none.
	test("idle fighter moves at full speed", function()
		local s = fresh()
		local scale, lunge = R.moveScale(s, T0, P)
		expect.eq(scale, 1, "no direction")
		expect.eq(lunge, 1, "no lunge")
		expect.eq((R.moveScale(s, T0, P, 1)), 1, "forward")
	end)

	-- Each phase of each kind uses its Config.Movement.Action entry.
	test("attack and parry phases use their Movement.Action scale", function()
		for _, action in { "Right", "Stab", "Parry" } do
			local cfg = A[action]
			local byKind = M.Action[cfg.kind]
			local s = fresh()
			R.input(s, action, T0, 1, P)
			local times = {
				Windup = T0 + cfg.windup * 0.5,
				Release = T0 + cfg.windup + cfg.release * 0.5,
				Recovery = T0 + cfg.windup + cfg.release + cfg.recovery * 0.5,
			}
			for phase, t in times do
				expect.eq((R.phaseOf(s, t, P)), phase, action .. " phase")
				expect.near((R.moveScale(s, t, P)), byKind[phase], action .. " " .. phase)
			end
			local after = T0 + R.duration(action, P) + 0.01
			R.tick(s, after, P)
			expect.eq((R.moveScale(s, after, P)), 1, action .. " after it ends")
		end
	end)

	-- Direction: sideways x Strafe, straight back x Back, ahead x 1.
	test("backpedal and strafe penalties", function()
		local s = fresh()
		expect.near((R.moveScale(s, T0, P, 1)), 1, "ahead")
		expect.near((R.moveScale(s, T0, P, 0)), M.Strafe, "sideways")
		expect.near((R.moveScale(s, T0, P, -1)), M.Back, "backwards")
		local diag = R.moveScale(s, T0, P, -0.5)
		expect.truthy(diag < M.Strafe and diag > M.Back, "back-diagonal lies between")
	end)

	-- Being parried slows for Movement.Parried.Time, then the phase scale returns.
	test("being parried slows for Parried.Time", function()
		local att, def = duel("Right", "Parry", T0 + 0.3)
		local t = T0 + A.Right.windup + 0.1
		expect.eq(R.resolveHit(att, def, t, true, P).kind, "Parried")
		expect.near((R.moveScale(att, t + 0.01, P)), M.Parried.Scale, "slowed")
		local later = t + M.Parried.Time + 0.01
		local phase = R.phaseOf(att, later, P)
		local want = if phase == "Idle" then 1 else M.Action.Strike[phase]
		expect.near((R.moveScale(att, later, P)), want, "slow over")
		expect.near((R.moveScale(def, t + 0.01, P)), M.Action.Parry.Release, "parrier not slowed by the block")
	end)

	-- Taking a hit slows for Movement.Hit.Time, flinched or not.
	test("taking a hit slows for Hit.Time", function()
		local att, def = duel("Right", nil, 0)
		local t = T0 + A.Right.windup + 0.1
		expect.eq(R.resolveHit(att, def, t, true, P).kind, "Hit")
		expect.near((R.moveScale(def, t + 0.01, P)), M.Hit.Scale, "slowed")
		expect.near((R.moveScale(def, t + M.Hit.Time + 0.01, P)), 1, "slow over")
		-- a flinched winding-up defender is slowed the same
		local att2, def2 = duel("Right", "Left", T0 + 0.3)
		local out = R.resolveHit(att2, def2, t, false, P)
		expect.truthy(out.flinched, "flinched")
		expect.near((R.moveScale(def2, t + 0.01, P)), math.min(M.Hit.Scale, 1), "flinch slowed")
	end)

	-- Disarmed: Movement.Disarmed for Stamina.DisarmTime.
	test("disarm slows for DisarmTime", function()
		local s = fresh()
		R.onDisarmed(s, T0, P)
		expect.near((R.moveScale(s, T0 + P.Stamina.DisarmTime - 0.01, P)), M.Disarmed.Scale, "slowed")
		expect.near((R.moveScale(s, T0 + P.Stamina.DisarmTime + 0.01, P)), 1, "over")
	end)

	-- Overlapping slows: the strongest holds until the last one ends.
	test("overlapping slows keep the strongest until the last ends", function()
		local s = fresh()
		R.onDisarmed(s, T0, P)
		R.onHurt(s, T0 + 0.1, P)
		expect.near((R.moveScale(s, T0 + 0.2, P)), math.min(M.Disarmed.Scale, M.Hit.Scale), "strongest")
		expect.near(s.slowUntil, math.max(T0 + P.Stamina.DisarmTime, T0 + 0.1 + M.Hit.Time), "last end")
	end)

	-- Lunge: a forward pulse at the start of release, only when moving forward.
	test("release lunge only when moving forward, peaking at Lunge.Scale", function()
		local s = swinging("Right", T0)
		local mid = T0 + A.Right.windup + M.Lunge.Time * 0.5
		local _, lunge = R.moveScale(s, mid, P, 1)
		expect.near(lunge, M.Lunge.Scale, "peak mid-pulse")
		expect.eq(select(2, R.moveScale(s, mid, P, 0)), 1, "sideways: none")
		expect.eq(select(2, R.moveScale(s, mid, P)), 1, "no direction: none")
		expect.eq(select(2, R.moveScale(s, T0 + A.Right.windup * 0.5, P, 1)), 1, "windup: none")
		expect.eq(select(2, R.moveScale(s, T0 + A.Right.windup + M.Lunge.Time + 0.01, P, 1)), 1, "after the pulse")
		local p = fresh()
		R.input(p, "Parry", T0, 1, P)
		expect.eq(select(2, R.moveScale(p, T0 + A.Parry.windup + 0.01, P, 1)), 1, "parry: none")
	end)

	-- A parried swing does not lunge.
	test("a parried swing has no lunge", function()
		local att, def = duel("Right", "Parry", T0 + 0.3)
		local t = T0 + A.Right.windup + 0.01
		R.resolveHit(att, def, t, true, P)
		expect.eq(select(2, R.moveScale(att, t + 0.02, P, 1)), 1)
	end)

	-- Smoothing eases toward the target (1 - e^-1 of the way after Smooth), never overshoots.
	test("moveStep eases toward the target over Movement.Smooth", function()
		local s = swinging("Right", T0)
		local t = T0 + A.Right.windup * 0.5
		local target = M.Action.Strike.Windup
		local mult, eased = R.moveStep(1, s, t, M.Smooth, P)
		expect.near(eased, target + (1 - target) * math.exp(-1), "one time constant", 1e-9)
		expect.near(mult, eased, "no lunge in windup")
		local e = 1
		for _ = 1, 120 do
			_, e = R.moveStep(e, s, t, 1 / 60, P)
			expect.truthy(e >= target - 1e-9, "no overshoot")
		end
		expect.near(e, target, "converges", 1e-3)
	end)

	-- Armour --------------------------------------------------------------------------------------
	local AR = P.Armor

	-- Every set exists, with a multiplier per attack kind and a move scale.
	test("Config.Armor has Leather, Hunter and Plate with Strike / Stab damage and MoveScale", function()
		for _, set in { "Leather", "Hunter", "Plate" } do
			local cfg = AR[set]
			expect.truthy(cfg, set)
			for _, kind in { "Strike", "Stab" } do
				local m = cfg.Damage[kind]
				expect.truthy(typeof(m) == "number" and m > 0 and m <= 1, set .. " " .. kind .. " in (0, 1]")
			end
			expect.truthy(typeof(cfg.MoveScale) == "number" and cfg.MoveScale > 0 and cfg.MoveScale <= 1, set .. " MoveScale in (0, 1]")
		end
	end)

	-- The damage multiplier is the set's entry for the attack's kind.
	test("armorDamage is the set's multiplier for the attack kind", function()
		for set, cfg in AR do
			for _, kind in { "Strike", "Stab" } do
				expect.eq(R.armorDamage(set, kind, P), cfg.Damage[kind], set .. " " .. kind)
			end
		end
	end)

	-- No armour, an empty name, an unknown set or an unlisted kind take full damage.
	test("no armour, unknown set or unlisted kind: damage x1", function()
		expect.eq(R.armorDamage(nil, "Strike", P), 1, "nil")
		expect.eq(R.armorDamage("", "Stab", P), 1, "empty")
		expect.eq(R.armorDamage("Mithril", "Strike", P), 1, "unknown set")
		expect.eq(R.armorDamage(42, "Strike", P), 1, "not a string")
		expect.eq(R.armorDamage("Plate", "Parry", P), 1, "kind the set does not list")
		local noArmour = table.clone(P)
		noArmour.Armor = nil
		expect.eq(R.armorDamage("Plate", "Strike", noArmour), 1, "no Config.Armor")
		expect.eq(R.armorMoveScale("Plate", noArmour), 1, "no Config.Armor: full speed")
	end)

	-- Config.ArmorOrder lists every set once, lightest first, Hunter beside Leather.
	test("Config.ArmorOrder lists every Config.Armor set once: Leather, Hunter, Plate", function()
		local seen, n = {}, 0
		for _, set in P.ArmorOrder do
			expect.truthy(AR[set], set .. " is a Config.Armor set")
			expect.truthy(not seen[set], set .. " listed once")
			seen[set] = true
		end
		for set in AR do
			n += 1
			expect.truthy(seen[set], set .. " is in Config.ArmorOrder")
		end
		expect.eq(#P.ArmorOrder, n, "one entry per set")
		expect.eq(table.concat(P.ArmorOrder, ","), "Leather,Hunter,Plate", "order")
	end)

	-- Hunter is leather of another cut: the same protection and speed as Leather.
	test("Hunter takes Leather's damage and moves at Leather's speed", function()
		for _, kind in { "Strike", "Stab" } do
			expect.eq(AR.Hunter.Damage[kind], AR.Leather.Damage[kind], "Config " .. kind)
			expect.eq(R.armorDamage("Hunter", kind, P), R.armorDamage("Leather", kind, P), kind)
			for _, name in P.WeaponOrder do
				local W = P.forWeapon(name)
				expect.eq(R.armorDamage("Hunter", kind, W), R.armorDamage("Leather", kind, W), name .. " " .. kind)
			end
		end
		expect.eq(AR.Hunter.MoveScale, AR.Leather.MoveScale, "Config MoveScale")
		expect.eq(R.armorMoveScale("Hunter", P), R.armorMoveScale("Leather", P), "armorMoveScale")
		local s = fresh()
		for _, f in { 1, 0, -1 } do
			expect.near((R.moveScale(s, T0, P, f, "Hunter")), (R.moveScale(s, T0, P, f, "Leather")), "idle, forward " .. f)
		end
		local sw = swinging("Right", T0)
		local t = T0 + A.Right.windup * 0.5
		expect.near((R.moveScale(sw, t, P, 1, "Hunter")), (R.moveScale(sw, t, P, 1, "Leather")), "windup")
		local e1, e2 = 0.5, 0.5
		for _ = 1, 60 do
			_, e1 = R.moveStep(e1, s, T0, 1 / 60, P, nil, "Hunter")
			_, e2 = R.moveStep(e2, s, T0, 1 / 60, P, nil, "Leather")
		end
		expect.near(e1, e2, "moveStep")
	end)

	-- Plate is the heavier protection: it resists more than leather against both kinds.
	test("Plate resists more than Leather for both kinds", function()
		for _, kind in { "Strike", "Stab" } do
			expect.truthy(R.armorDamage("Plate", kind, P) < R.armorDamage("Leather", kind, P), kind)
			expect.truthy(R.armorDamage("Leather", kind, P) < 1, "leather still resists " .. kind)
		end
	end)

	-- Plate stops a cut better than a thrust (the point finds the gaps).
	test("Plate stops strikes better than stabs", function()
		expect.truthy(R.armorDamage("Plate", "Strike", P) < R.armorDamage("Plate", "Stab", P))
	end)

	-- Leather costs no speed, in any phase or direction.
	test("Leather has no move penalty", function()
		expect.eq(R.armorMoveScale("Leather", P), 1, "MoveScale")
		local s = fresh()
		for _, f in { 1, 0, -1 } do
			expect.near((R.moveScale(s, T0, P, f, "Leather")), (R.moveScale(s, T0, P, f)), "idle, forward " .. f)
		end
		local sw = swinging("Right", T0)
		local t = T0 + A.Right.windup * 0.5
		expect.near((R.moveScale(sw, t, P, 1, "Leather")), (R.moveScale(sw, t, P, 1)), "windup")
	end)

	-- Plate slows walking by its MoveScale, idle and on top of every other rule.
	test("Plate slows by MoveScale on top of phase, slow and direction", function()
		local k = AR.Plate.MoveScale
		expect.truthy(k < 1, "plate is slower")
		expect.eq(R.armorMoveScale("Plate", P), k, "armorMoveScale")
		local s = fresh()
		expect.near((R.moveScale(s, T0, P, nil, "Plate")), k, "idle")
		expect.near((R.moveScale(s, T0, P, -1, "Plate")), k * M.Back, "backpedal")
		local sw = swinging("Right", T0)
		local t = T0 + A.Right.windup * 0.5
		expect.near((R.moveScale(sw, t, P, nil, "Plate")), k * M.Action.Strike.Windup, "windup")
		local d = fresh()
		R.onDisarmed(d, T0, P)
		expect.near((R.moveScale(d, T0 + 0.1, P, nil, "Plate")), k * M.Disarmed.Scale, "disarmed")
	end)

	-- Armour scales the walk, not the shape of the lunge pulse.
	test("armour leaves the release lunge pulse alone", function()
		local s = swinging("Right", T0)
		local mid = T0 + A.Right.windup + M.Lunge.Time * 0.5
		local _, bare = R.moveScale(s, mid, P, 1)
		local _, plate = R.moveScale(s, mid, P, 1, "Plate")
		expect.near(plate, bare, "same lunge")
	end)

	-- moveStep passes the armour through: an idle plate wearer eases down to MoveScale.
	test("moveStep eases a plate wearer to Plate.MoveScale", function()
		local s = fresh()
		local e = 1
		for _ = 1, 240 do
			_, e = R.moveStep(e, s, T0, 1 / 60, P, nil, "Plate")
		end
		expect.near(e, AR.Plate.MoveScale, "converges", 1e-3)
		local _, bare = R.moveStep(1, s, T0, 1 / 60, P)
		expect.eq(bare, 1, "no armour stays at full speed")
	end)

	-- Misc ----------------------------------------------------------------------------------------

	test("delay (hit-stop) shifts the swing later", function()
		local s = swinging("Right", T0)
		R.delay(s, 0.05)
		expect.near(s.start, T0 + 0.05)
	end)

	test("same inputs give the same state (deterministic)", function()
		local function play()
			local s = fresh()
			R.input(s, "Right", T0, 1, P)
			R.input(s, "Stab", T0 + 0.2, 1, P)
			local t = T0 + 0.9
			R.input(s, "Left", t, 2, P)
			for i = 1, 120 do
				R.tick(s, T0 + i / 60, P)
			end
			return s
		end
		local a, b = play(), play()
		for k, v in a do
			if typeof(v) ~= "table" then
				expect.eq(b[k], v, k)
			end
		end
	end)

	local report = table.concat(lines, "\n") .. string.format("\n[SUMMARY] %d passed, %d failed", passed, failed)
	return { passed = passed, failed = failed, report = report }
end

return Tests
