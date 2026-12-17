--!nonstrict
-- Tests for ServerScriptService.BladesDebugTools, the pure logic behind the
-- debug menu's server tools (argument checks, Bring placement, Reset, and the
-- stamina / forced-state changes made through CombatRules). Runs in Edit
-- mode on fresh clones of the modules.
--   local T = require(game.ServerStorage.BladesTests.DebugTools:Clone())
--   local res = T.run()   -- { passed, failed, report }
-- Expected values come from Config and the contract in the module's header.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Tests = {}

local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_DebugToolsTest"
	for _, name in { "Config", "CombatRules" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = holder
	end
	local tools = ServerScriptService:FindFirstChild("BladesDebugTools")
	assert(tools and tools:IsA("ModuleScript"), "missing ServerScriptService.BladesDebugTools")
	tools:Clone().Parent = holder
	local ok, mods = pcall(function()
		return { P = require(holder.Config), R = require(holder.CombatRules), D = require(holder.BladesDebugTools) }
	end)
	holder:Destroy()
	if not ok then
		error(mods, 0)
	end
	return mods
end

local expect = {}
function expect.eq(a, b, what)
	if a ~= b then
		error(string.format("%sexpected %s, got %s", what and (what .. ": ") or "", tostring(b), tostring(a)), 2)
	end
end
function expect.near(a, b, what, tol)
	tol = tol or 1e-6
	if typeof(a) ~= "number" or math.abs(a - b) > tol then
		error(string.format("%sexpected %s (+-%g), got %s", what and (what .. ": ") or "", tostring(b), tol, tostring(a)), 2)
	end
end
function expect.truthy(v, what)
	if not v then
		error((what or "value") .. ": expected truthy, got " .. tostring(v), 2)
	end
end

function Tests.run()
	local mods = load()
	local P, R, D = mods.P, mods.R, mods.D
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

	-- an attack every weapon has, begun at T0 on a fresh state
	local T0 = 100
	local ATTACK = if P.Actions.Right and P.Actions.Right.kind ~= "Parry" then "Right" else "Stab"
	local cfg = P.Actions[ATTACK]
	local function swinging()
		local s = R.new(T0, P)
		local res = R.input(s, ATTACK, T0, 1, P)
		assert(s.action == ATTACK, "the test attack did not start: " .. tostring(res and res.kind) .. " " .. tostring(res and res.reason))
		return s
	end
	local inWindup = T0 + cfg.windup * 0.5
	local inRelease = T0 + cfg.windup + cfg.release * 0.5

	test("bringDistance clamps to 2..30 and defaults bad values", function()
		expect.eq(D.bringDistance(10), 10, "in range")
		expect.eq(D.bringDistance(1), D.BRING_MIN, "below")
		expect.eq(D.bringDistance(50), D.BRING_MAX, "above")
		expect.eq(D.bringDistance(-5), D.BRING_MIN, "negative")
		expect.eq(D.bringDistance(nil), D.BRING_DEFAULT, "nil")
		expect.eq(D.bringDistance("8"), D.BRING_DEFAULT, "string")
		expect.eq(D.bringDistance(0 / 0), D.BRING_DEFAULT, "nan")
		expect.eq(D.bringDistance(math.huge), D.BRING_DEFAULT, "inf")
		expect.eq(D.BRING_MIN, 2, "min")
		expect.eq(D.BRING_MAX, 30, "max")
	end)

	test("flag, cut and forced accept only their own values", function()
		expect.eq(D.flag(true), true, "true")
		expect.eq(D.flag(false), false, "false")
		expect.eq(D.flag(nil), nil, "nil")
		expect.eq(D.flag("true"), nil, "string")
		expect.eq(D.flag(1), nil, "number")
		expect.eq(D.cut("Head"), "Head", "head")
		expect.eq(D.cut("Left Leg"), "Left Leg", "leg")
		expect.eq(D.cut("Torso"), nil, "torso is not a limb")
		expect.eq(D.cut(""), nil, "none")
		expect.eq(D.cut(3), nil, "number")
		for _, kind in { "Stun", "Flinch", "Disarm" } do
			expect.eq(D.forced(kind), kind, kind)
		end
		expect.eq(D.forced("Parry"), nil, "not a forced state")
		expect.eq(D.forced(nil), nil, "nil")
	end)

	test("bringSpot: in front of the player, facing them", function()
		local from = CFrame.lookAt(Vector3.new(10, 3, 20), Vector3.new(10, 3, 0)) -- looking down -Z
		local spot = D.bringSpot(from, 6, nil, 3)
		expect.near(spot.Position.X, 10, "x")
		expect.near(spot.Position.Y, 3, "y: the player's height without ground")
		expect.near(spot.Position.Z, 14, "z")
		expect.near(spot.LookVector.Z, 1, "faces back along +Z", 1e-4)
		expect.near(spot.LookVector.Y, 0, "level", 1e-4)
		local grounded = D.bringSpot(from, 6, 7.5, 3)
		expect.near(grounded.Position.Y, 10.5, "ground + root height")
	end)

	test("bringSpot: a pitched view still brings it level at the full distance", function()
		local eye = Vector3.new(0, 5, 0)
		local pitched = CFrame.lookAt(eye, eye + Vector3.new(1, -3, 0))
		local spot = D.bringSpot(pitched, 8, nil, 3)
		expect.near(((spot.Position - eye) * Vector3.new(1, 0, 1)).Magnitude, 8, "flat distance")
		expect.near(spot.Position.X, 8, "toward the look")
		local down = CFrame.lookAt(eye, eye - Vector3.new(0, 10, 0))
		local below = D.bringSpot(down, 5, nil, 3)
		expect.near(((below.Position - eye) * Vector3.new(1, 0, 1)).Magnitude, 5, "straight down still finds a direction")
		expect.near(below.LookVector.Y, 0, "level", 1e-4)
	end)

	test("busy: battles and duels refuse, otherwise free", function()
		expect.eq(D.busy("Dummy2", {}, nil), nil, "free")
		expect.eq(D.busy("Dummy2", { BattleTeam = "Red" }, nil), "in a battle", "battle")
		expect.eq(D.busy("Dummy2", { BotOpponent = "Dummy3" }, nil), "in a duel", "bot duel")
		expect.eq(D.busy("Dummy2", { BotOpponent = "" }, nil), nil, "empty opponent")
		expect.eq(D.busy("Dummy2", {}, { running = true, a = "Dummy2", b = "SomePlayer" }), "in a duel", "duelling a player")
		expect.eq(D.busy("Dummy4", {}, { running = true, a = "Dummy2", b = "Dummy3" }), nil, "someone else's duel")
		expect.eq(D.busy("Dummy2", {}, { running = false, a = "Dummy2" }), nil, "stopped duel")
		expect.eq(D.busy("Dummy2", {}, "bot AI not loaded"), nil, "no status")
	end)

	test("refill tops stamina up once, then leaves it", function()
		local s = R.new(T0, P)
		R.spend(s, T0, P.Stamina.Max * 0.6, P)
		expect.truthy(R.staminaAt(s, T0 + 0.01, P) < P.Stamina.Max, "spent")
		expect.eq(D.refill(s, T0 + 0.01, P, R), true, "refilled")
		expect.near(R.staminaAt(s, T0 + 0.01, P), P.Stamina.Max, "full")
		expect.eq(D.refill(s, T0 + 0.02, P, R), false, "already full")
	end)

	test("drain empties stamina and waits the regen delay", function()
		local s = R.new(T0, P)
		D.drain(s, T0, P)
		expect.eq(R.staminaAt(s, T0, P), 0, "empty")
		expect.eq(R.staminaAt(s, T0 + P.Stamina.RegenDelay * 0.5, P), 0, "no regen before the delay")
		expect.truthy(R.staminaAt(s, T0 + P.Stamina.RegenDelay + 1, P) > 0, "regenerates after it")
	end)

	test("due: Stun in the release, Flinch in the windup, Disarm any time", function()
		local s = swinging()
		expect.eq(D.due("Flinch", s, inWindup, P, R), true, "flinch in windup")
		expect.eq(D.due("Stun", s, inWindup, P, R), false, "no stun in windup")
		expect.eq(D.due("Stun", s, inRelease, P, R), true, "stun in release")
		expect.eq(D.due("Flinch", s, inRelease, P, R), false, "no flinch in release")
		local idle = R.new(T0, P)
		expect.eq(D.due("Stun", idle, T0, P, R), false, "idle: no stun")
		expect.eq(D.due("Flinch", idle, T0, P, R), false, "idle: no flinch")
		expect.eq(D.due("Disarm", idle, T0, P, R), true, "disarm at once")
		expect.eq(D.due("Drain", idle, T0, P, R), true, "drain at once")
		expect.eq(D.due("Fresh", idle, T0, P, R), true, "fresh at once")
	end)

	test("force Stun: parried, into recovery, locked out for ParriedStun", function()
		local s = swinging()
		expect.eq(D.force("Stun", s, inRelease, P, R), true, "applied")
		expect.eq(s.stopped, true, "stopped")
		expect.truthy(s.lockUntil >= inRelease + P.ParriedStun - 1e-6, "locked out")
		expect.eq(R.phaseOf(s, inRelease, P), "Recovery", "recovery")
		expect.eq(D.force("Stun", s, inRelease, P, R), false, "not twice")
		expect.eq(D.force("Stun", R.new(T0, P), T0, P, R), false, "not when idle")
	end)

	test("force Flinch: the swing is cut and the lockout holds", function()
		local s = swinging()
		expect.eq(D.force("Flinch", s, inWindup, P, R), true, "applied")
		expect.eq(s.action, nil, "swing cancelled")
		expect.truthy(s.lockUntil >= inWindup + P.Flinch.Lockout - 1e-6, "locked out")
		local again = R.input(s, ATTACK, inWindup + 0.01, 2, P)
		expect.eq(s.action, nil, "no new attack inside the lockout (" .. tostring(again and again.kind) .. ")")
	end)

	test("force Disarm: no stamina, disarmed for DisarmTime", function()
		local s = swinging()
		expect.eq(D.force("Disarm", s, inWindup, P, R), true, "applied")
		expect.near(s.disarmedUntil, inWindup + P.Stamina.DisarmTime, "disarmed until")
		expect.eq(R.staminaAt(s, inWindup, P), 0, "no stamina")
		expect.eq(s.action, nil, "swing dropped")
		expect.eq(D.force("Nothing", s, inWindup, P, R), false, "unknown kind")
	end)

	test("renew gives a fresh state in the same table", function()
		local s = swinging()
		D.force("Disarm", s, inWindup, P, R)
		s.queued = { input = "Left", seq = 9, at = inWindup, combo = false }
		local same = s
		D.renew(s, inWindup + 1, P, R)
		expect.eq(s, same, "same table")
		expect.eq(s.action, nil, "idle")
		expect.eq(s.queued, nil, "nothing queued")
		expect.eq(s.seq, 0, "seq")
		expect.near(R.staminaAt(s, inWindup + 1, P), P.Stamina.Max, "full stamina")
		expect.truthy(s.disarmedUntil < inWindup, "armed again")
	end)

	test("armedText lists only the waiting states, sorted", function()
		expect.eq(D.armedText(nil), nil, "none")
		expect.eq(D.armedText({}), nil, "empty")
		expect.eq(D.armedText({ Disarm = 1, Drain = 2, Fresh = 3 }), nil, "only instant ones")
		expect.eq(D.armedText({ Stun = 1, Flinch = 2, Drain = 3 }), "Flinch,Stun", "both")
		expect.eq(D.armedText({ Stun = 1 }), "Stun", "one")
	end)

	test("Reset switches the behaviours off and clears every debug flag", function()
		local set = {}
		for _, entry in D.RESET do
			set[entry.name] = { value = entry.value }
		end
		for _, name in { "AutoAttack", "AutoDefend", "FaceTarget" } do
			expect.truthy(set[name], name .. " listed")
			expect.eq(set[name].value, false, name .. " off")
		end
		for _, name in { "DebugRepeat", D.ARMED_ATTRIBUTE } do
			expect.truthy(set[name], name .. " listed")
			expect.eq(set[name].value, nil, name .. " cleared")
		end
		for flag, attribute in D.FLAGS do
			expect.truthy(set[attribute], flag .. " listed")
			expect.eq(set[attribute].value, nil, flag .. " cleared")
		end
	end)

	test("every forced state has the Feedback kind of its real event", function()
		expect.eq(D.FORCED.Stun, "Parried", "stun")
		expect.eq(D.FORCED.Flinch, "Flinched", "flinch")
		expect.eq(D.FORCED.Disarm, "Disarmed", "disarm")
		expect.truthy(D.ARM_TIME > 0, "arm time")
	end)

	return { passed = passed, failed = failed, report = table.concat(lines, "\n") }
end

return Tests
