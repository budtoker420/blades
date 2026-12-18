--!nonstrict
-- Unit tests for ReplicatedStorage.Blades.Footwork (how a duel bot attacks
-- with its feet). Runs in Edit mode; requires fresh clones of Config,
-- CombatRules, BotBrain, SwingMath, Weapons and Footwork so an edited module
-- is always the one tested.
--   local T = require(game.ServerStorage.BladesTests.Footwork:Clone())
--   local res = T.run()   -- { passed, failed, report }
--   print(res.report)
-- Random choices are driven by a scripted stand-in for Random (or a seeded
-- Random where a mix is counted), so every case is deterministic.
--
-- The swings are real geometry, as tests/BotBrain measures them: the blade
-- (SwingMath's pose in the swinger's view, its hitting line base to tip and
-- `edge` off the axis) against an R6 body (boxes) turned the way its owner
-- faces, every quarter frame of the release. The bots move as BladesServer
-- moves them, 60 frames a second: Footwork.step, BotBrain.steer, the
-- movement rules (CombatRules.moveStep: phase shares, strafe, lunge), the
-- eased walk, turning at the rules' cap toward the opponent.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Tests = {}

local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_FootworkTest"
	for _, name in { "Config", "CombatRules", "BotBrain", "SwingMath", "Weapons", "Footwork" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = holder
	end
	local ok, mods = pcall(function()
		return {
			P = require(holder.Config),
			R = require(holder.CombatRules),
			B = require(holder.BotBrain),
			SM = require(holder.SwingMath),
			W = require(holder.Weapons),
			F = require(holder.Footwork),
		}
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
function expect.truthy(v, what)
	if not v then
		error((what or "value") .. ": expected truthy, got " .. fmt(v), 2)
	end
end

-- A stand-in for Random that returns scripted values (then repeats the last).
local function scripted(numbers)
	local i = 0
	return {
		NextNumber = function()
			i += 1
			return numbers[math.min(i, #numbers)] or 0.5
		end,
		NextInteger = function(_, lo, _hi)
			return lo
		end,
	}
end

function Tests.run()
	local mods = load()
	local P, R, B, SM, W, F = mods.P, mods.R, mods.B, mods.SM, mods.W, mods.F
	local lines, passed, failed = {}, 0, 0

	local function test(name, fn)
		local ok, err = pcall(fn)
		if ok then
			passed += 1
			table.insert(lines, "[PASS] " .. name .. (if typeof(err) == "string" then " | " .. err else ""))
		else
			failed += 1
			table.insert(lines, "[FAIL] " .. name .. " | " .. tostring(err))
		end
	end

	W.refresh()
	local FLAT = Vector3.new(1, 0, 1)
	local ATTACKS = { "Right", "Left", "Overhead", "Under", "Stab" }
	local function extraOf(weapon)
		return B.extraMeasure(W.geometry(weapon))
	end
	local function lookOf(yaw)
		return Vector3.new(-math.sin(yaw), 0, -math.cos(yaw))
	end

	-- Geometry ------------------------------------------------------------------------
	local BODY = { -- root frame: centre, half size
		{ Vector3.new(0, 0, 0), Vector3.new(1, 1, 0.5) }, -- torso
		{ Vector3.new(0, 1.5, 0), Vector3.new(1, 0.5, 0.5) }, -- head
		{ Vector3.new(-1.5, 0, 0), Vector3.new(0.5, 1, 0.5) }, -- arms
		{ Vector3.new(1.5, 0, 0), Vector3.new(0.5, 1, 0.5) },
		{ Vector3.new(-0.5, -2, 0), Vector3.new(0.5, 1, 0.5) }, -- legs
		{ Vector3.new(0.5, -2, 0), Vector3.new(0.5, 1, 0.5) },
	}
	local function crosses(a, b, centre, half)
		local t0, t1 = 0, 1
		local d = b - a
		for _, axis in { "X", "Y", "Z" } do
			local lo, hi = centre[axis] - half[axis], centre[axis] + half[axis]
			local o, v = a[axis], d[axis]
			if math.abs(v) < 1e-9 then
				if o < lo or o > hi then
					return false
				end
			else
				local u0, u1 = (lo - o) / v, (hi - o) / v
				if u0 > u1 then
					u0, u1 = u1, u0
				end
				t0, t1 = math.max(t0, u0), math.min(t1, u1)
				if t0 > t1 then
					return false
				end
			end
		end
		return true
	end
	-- whether the blade `t` seconds into `action`, swung from a root at
	-- `pos` turned `yaw` (radians, level look), touches a body whose root is
	-- at `opp` turned `oppYaw`
	local function touches(action, t, weapon, g, pos, yaw, opp, oppYaw)
		local pose = SM.eyeFromRoot(CFrame.new(pos) * CFrame.Angles(0, yaw, 0), 0) * SM.poseAt(action, t, weapon)
		local body = CFrame.new(opp) * CFrame.Angles(0, oppYaw, 0)
		local a = body:PointToObjectSpace(pose * Vector3.new(0, g.edge, -g.base))
		local b = body:PointToObjectSpace(pose * Vector3.new(0, g.edge, -g.tip))
		for _, box in BODY do
			if crosses(a, b, box[1], box[2]) then
				return true
			end
		end
		return false
	end

	-- The duel sim -------------------------------------------------------------------
	-- One bot attacking an opponent who stands at the origin. o:
	--   weapon, action        what it swings
	--   pos, vel              where it starts, and its walk then (default at rest)
	--   entry, depth, side    the entry it approaches with (forced), a Long's start, its side
	--   skill                 (default 1)
	--   range, window         the range it holds and the distance its intent attacks from
	--   oppYaw                the way the opponent faces (default: at the bot)
	--   oppReact              the opponent turns toward where it saw the bot this long ago...
	--   oppCap                ...at most this fast (deg/s); nil oppReact: it never turns
	--   oppAction             an attack of the opponent's own, started at t = 0 (they stay put)
	--   plain                 no Footwork at all: today's swing
	--   manip                 a manipulation is running (Footwork told so)
	--   turnRate              its own turn rate (default 300)
	-- Returns a record: started (s), contact (s into the release, nil: none),
	-- base at contact (root to root less the measure), off (degrees off their
	-- facing at the start and at contact), the largest bearing rate and aim
	-- error while swinging, the circles it asked for, the fastest it moved
	-- over what the rules allow, and the theirs (their own blade's contact).
	local function sim(o)
		local weapon = o.weapon or "Longsword"
		local PW = P.forWeapon(weapon)
		local M = PW.Movement
		local walk = M.WalkSpeed
		local extra = extraOf(weapon)
		local g = W.geometry(weapon)
		local frame = 1 / 60
		local range = o.range or (4.45 + extra)
		local window = o.window or (range + 0.6)
		local skill = o.skill or 1
		local turnRate = o.turnRate or 300
		local st = F.new(0)
		st.chosen, st.entry, st.depth = true, o.entry or "Straight", o.depth
		if o.side then
			st.side = o.side
		end
		local s = R.new(0, PW)
		local os_ = R.new(0, PW)
		if o.oppAction then
			R.input(os_, o.oppAction, 0, 1, PW)
		end
		local pos, opp = o.pos, Vector3.zero
		local vel = o.vel or Vector3.zero
		local smooth = 1
		local yaw = B.yawToward(pos, opp)
		local oppYaw = o.oppYaw or B.yawToward(opp, pos)
		local seen = {} -- the bearing of the bot from the opponent, per frame
		local rec = { circles = {}, maxRate = 0, maxAim = 0, over = 0, overCircle = 0 }
		local cfg = PW.Actions[o.action]
		local started = nil
		local last = nil
		local function ctx(t)
			local phase = if s.action then (R.phaseOf(s, t, PW)) else nil
			local cap = R.turnCap(s, t, PW)
			local ocap = R.turnCap(os_, t, PW)
			return {
				t = t,
				pos = pos,
				opp = opp,
				oppLook = lookOf(oppYaw),
				range = range,
				window = window,
				extra = extra,
				walk = walk,
				turnRate = turnRate,
				P = PW,
				seq = s.seq,
				action = s.action,
				phase = phase,
				stopped = s.stopped,
				cap = cap and cap.X or nil,
				manip = o.manip,
				due = (o.dueAt or 0) - t,
				oppAction = os_.action,
				oppPhase = if os_.action then (R.phaseOf(os_, t, PW)) else nil,
				oppSeq = os_.seq,
				oppCap = ocap and ocap.X or nil,
				center = Vector3.zero,
				radius = 100,
				skill = skill,
			}
		end
		local rng = scripted({ 0.5 })
		for k = 0, math.floor(4 / frame) do
			local t = k * frame
			local fw = if o.plain then { hold = false } else F.step(st, ctx(t), rng)
			if o.flip and fw.circle then
				fw.circle = -fw.circle
			end
			local dist = ((opp - pos) * FLAT).Magnitude
			if not started and t >= (o.dueAt or 0) and not fw.hold and o.action and dist <= (fw.startFrom or window) + 1e-6 then
				R.input(s, o.action, t, 1, PW)
				started = t
				rec.started = t
				rec.startDist = dist
				rec.offStart = F.offFacing(pos, opp, lookOf(oppYaw))
				if not o.plain then
					fw = F.step(st, ctx(t), rng)
				end
				rec.entry = fw.entry
				rec.manip = fw.manip
			end
			local phase = if s.action then (R.phaseOf(s, t, PW)) else nil
			local swinging = started and (phase == "Windup" or phase == "Release")
			if started and not swinging then
				break
			end
			if o.oppAction and not o.action then
				local ocfg = PW.Actions[o.oppAction]
				if rec.theirs or t > ocfg.windup + ocfg.release then
					break
				end
			end
			-- steer as fightStep does
			local hold = fw.range or (if swinging then range - 0.3 else range)
			local circle = fw.circle or 0
			if fw.circle then
				table.insert(rec.circles, fw.circle)
				local allowed = F.strafeSpeed(PW, walk, s.action, phase)
				rec.overCircle = math.max(rec.overCircle, math.abs(fw.circle) - allowed)
			end
			local v = B.steer({ pos = pos, opp = opp, center = Vector3.zero, radius = 100, range = hold, speed = walk, pace = fw.pace or 1, circle = circle })
			local forward = if v.Magnitude > 0.1 then lookOf(yaw):Dot(v.Unit) else nil
			local mult, eased = R.moveStep(smooth, s, t, frame, PW, forward, nil)
			smooth = eased
			local capV = walk * eased
			if v.Magnitude > capV then
				v = if capV > 1e-6 then v.Unit * capV else Vector3.zero
			end
			rec.over = math.max(rec.over, v.Magnitude - capV)
			vel = B.accelerate(vel, v, frame, B.MoveAccelTime)
			local lunge = if eased > 1e-6 then mult / eased else 1
			local from = pos
			pos = B.stepPosition(pos, vel * lunge, frame, Vector3.zero, 100, { opp }, B.MinSeparation)
			local moved = ((pos - from) * FLAT).Magnitude / frame
			-- the rules' walk cap holds every frame (above it only by the lunge pulse)
			rec.over = math.max(rec.over, moved - walk * lunge)
			-- turn toward the opponent, at the cap while attacking
			local capT = R.turnCap(s, t, PW)
			local bearing = B.yawToward(pos, opp)
			if swinging and last then
				local rate = math.abs((bearing - last + math.pi) % (2 * math.pi) - math.pi) / frame
				rec.maxRate = math.max(rec.maxRate, math.deg(rate))
			end
			last = bearing
			yaw = B.turnStep(yaw, bearing, B.turnRate(turnRate, capT), frame)
			if swinging then
				rec.maxAim = math.max(rec.maxAim, math.deg(math.abs((bearing - yaw + math.pi) % (2 * math.pi) - math.pi)))
			end
			-- the opponent turns toward where it saw the bot oppReact ago
			table.insert(seen, B.yawToward(opp, pos))
			if o.oppReact then
				local back = math.max(1, #seen - math.floor(o.oppReact / frame + 0.5))
				oppYaw = B.turnStep(oppYaw, seen[back], o.oppCap or 190, frame)
			end
			-- the bot's blade
			if swinging and phase == "Release" and not rec.contact then
				for sub = 0, 3 do
					local el = t - started + sub * frame / 4
					if el >= cfg.windup and touches(o.action, el, weapon, g, pos, yaw, opp, oppYaw) then
						rec.contact = el - cfg.windup
						rec.base = ((opp - pos) * FLAT).Magnitude - extra
						rec.off = F.offFacing(pos, opp, lookOf(oppYaw))
						break
					end
				end
			end
			-- the opponent's blade (they swing at where they face)
			if o.oppAction and not rec.theirs then
				local ocfg = PW.Actions[o.oppAction]
				local oph = R.phaseOf(os_, t, PW)
				if oph == "Release" then
					for sub = 0, 3 do
						local el = t + sub * frame / 4
						if el >= ocfg.windup and touches(o.oppAction, el, weapon, g, opp, oppYaw, pos, yaw) then
							rec.theirs = el - ocfg.windup
							break
						end
					end
				end
			end
		end
		return rec
	end

	-- Choosing ---------------------------------------------------------------------------

	-- The context a bot chooses in (a Stalk's attack distance with a longsword).
	local function chooseCtx(skill)
		local extra = extraOf("Longsword")
		return {
			t = 0,
			pos = Vector3.new(0, 0, 5),
			opp = Vector3.zero,
			oppLook = Vector3.new(0, 0, 1),
			range = 4.45 + extra,
			window = 4.45 + extra + 0.6,
			extra = extra,
			walk = P.Movement.WalkSpeed,
			turnRate = 300,
			P = P,
			due = 5,
			center = Vector3.zero,
			radius = 12,
			skill = skill,
		}
	end

	-- Every entry is chosen; the mix moves with skill and is never one thing.
	-- Easy goes Straight most of the time, Master spreads over all three and
	-- never goes the same way three times running. Counted over 3000 choices
	-- per level with a seeded Random.
	test("choose: the mix varies with skill, a low skill bot mostly goes Straight", function()
		local notes = {}
		local shares = {}
		for _, skill in { 0.1, 0.4, 0.7, 0.85, 1 } do
			local st = F.new(0)
			local rng = Random.new(7)
			local count = { Straight = 0, Angle = 0, Long = 0 }
			local run, worst = 0, 0
			local prev = nil
			local c = chooseCtx(skill)
			for _ = 1, 3000 do
				local e = F.choose(st, c, rng)
				count[e] += 1
				run = if e == prev then run + 1 else 1
				worst = math.max(worst, run)
				prev = e
			end
			for _, e in F.Entries do
				expect.truthy(count[e] > 0, string.format("skill %.2f chooses %s", skill, e))
			end
			local straight = count.Straight / 3000
			shares[skill] = straight
			expect.truthy(math.max(count.Straight, count.Angle, count.Long) < 3000 * 0.95, "never one thing")
			if skill >= 1 then
				expect.truthy(worst <= 2, "Master never goes the same way three times running (" .. worst .. ")")
				expect.truthy(math.max(count.Straight, count.Angle, count.Long) < 3000 * 0.5, "Master spreads its entries")
			end
			table.insert(notes, string.format("%.2f: S%.0f%% A%.0f%% L%.0f%%", skill, 100 * straight, 100 * count.Angle / 3000, 100 * count.Long / 3000))
		end
		expect.truthy(shares[0.1] >= 0.65, "Easy goes Straight most of the time")
		expect.truthy(shares[0.1] > shares[0.4] and shares[0.4] > shares[0.7] and shares[0.7] > shares[1], "less Straight with skill")
		-- a lean moves weight between Angle and Long
		local a, b = F.weights(0.7, -1), F.weights(0.7, 1)
		expect.truthy(a.Angle > b.Angle and a.Long < b.Long, "the lean moves Angle to Long")
		return table.concat(notes, "; ")
	end)

	-- A Long entry needs room: with no attack distance (a Bait or a Reset) it is
	-- never chosen; its start is past the attack distance by LongMin to the
	-- skill's LongMax.
	test("choose: a Long entry's start lies past its attack distance, within LongMin..LongMax", function()
		local c = chooseCtx(1)
		for _, u in { 0, 0.5, 0.999 } do
			local st = F.new(0)
			-- the depth roll, then a roll past Straight and Angle
			F.choose(st, c, scripted({ u, 0.999 }))
			expect.eq(st.entry, "Long", "picked")
			local past = st.depth - c.window
			expect.truthy(past >= F.LongMin - 1e-9 and past <= F.LongMax + 1e-9, string.format("%.2f past", past))
		end
		local bait = chooseCtx(1)
		bait.window = -90
		local st = F.new(0)
		for _ = 1, 50 do
			expect.truthy(F.choose(st, bait, Random.new(3)) ~= "Long", "no Long without an attack distance")
		end
	end)

	-- Long ------------------------------------------------------------------------------

	-- The model the start is worked out with (Footwork.closeIn) is the
	-- server's own movement: played through steer, moveStep and the eased
	-- walk frame by frame, a standing start from longStart is within 0.05 of
	-- LongLand when the blade is due, for every weapon and attack.
	test("longStart: its walk-in model matches the server's movement", function()
		local worst = 0
		for _, weapon in P.WeaponOrder do
			local PW = P.forWeapon(weapon)
			local extra = extraOf(weapon)
			local start = F.longStart(PW, PW.Movement.WalkSpeed, extra)
			for _, action in ATTACKS do
				local cfg = PW.Actions[action]
				local at = B.hitEta(action, cfg.windup, PW)
				local modeled = F.closeIn(PW, action, PW.Movement.WalkSpeed, start, F.longHold(extra), at)
				-- the distance at hitEta walked the server's way
				local PWs = PW
				local s = R.new(0, PWs)
				R.input(s, action, 0, 1, PWs)
				local pos, vel, smooth, yaw = Vector3.new(0, 0, start), Vector3.zero, 1, 0
				local frame = 1 / 60
				local t = 0
				while t < at - 1e-9 do
					local dt = math.min(frame, at - t)
					local v = B.steer({ pos = pos, opp = Vector3.zero, center = Vector3.zero, radius = 100, range = F.longHold(extra), speed = PWs.Movement.WalkSpeed, pace = 1, circle = 0 })
					local forward = if v.Magnitude > 0.1 then lookOf(yaw):Dot(v.Unit) else nil
					local mult, eased = R.moveStep(smooth, s, t, dt, PWs, forward, nil)
					smooth = eased
					local capV = PWs.Movement.WalkSpeed * eased
					if v.Magnitude > capV then
						v = v.Unit * capV
					end
					vel = B.accelerate(vel, v, dt, B.MoveAccelTime)
					pos = B.stepPosition(pos, vel * (mult / eased), dt, Vector3.zero, 100, { Vector3.zero }, B.MinSeparation)
					t += dt
				end
				local real = pos.Magnitude
				worst = math.max(worst, math.abs(real - modeled))
			end
		end
		expect.truthy(worst <= 0.05, string.format("model off by %.3f", worst))
		return string.format("largest difference %.3f studs", worst)
	end)

	-- A Long entry's swing lands, for every weapon and every attack it may
	-- pick: from standing at the furthest start (longStart) and at the
	-- furthest a Master bot uses (its attack distance + LongMax), and walking
	-- in at full speed when it passes its start. It starts further out than
	-- any plain swing does today (a Press's attack distance at the far end of
	-- the bots' range).
	test("long: the swing lands from its start distance with every weapon and attack", function()
		local notes = {}
		for _, weapon in P.WeaponOrder do
			local PW = P.forWeapon(weapon)
			local walk = PW.Movement.WalkSpeed
			local extra = extraOf(weapon)
			local furthest = F.longStart(PW, walk, extra)
			local range = B.FarRange + extra
			local press = range + B.Intents.Press.reach -- the furthest a plain swing starts today
			local stalk = range + B.Intents.Stalk.reach
			local used = math.min(furthest, stalk + F.LongMax)
			expect.truthy(furthest >= press + 1, string.format("%s: longStart %.2f past a Press's %.2f", weapon, furthest, press))
			local lo, hi = math.huge, -math.huge
			for _, action in ATTACKS do
				for _, case in { { furthest, 0 }, { used, 0 }, { furthest, walk } } do
					local depth, speed = case[1], case[2]
					local start = Vector3.new(0, 0, depth + (if speed > 0 then 1.5 else 0))
					local r = sim({
						weapon = weapon,
						action = action,
						pos = start,
						vel = Vector3.new(0, 0, -speed),
						entry = "Long",
						depth = depth,
						range = range,
						window = stalk,
					})
					local what = string.format("%s %s from %.2f%s", weapon, action, depth, if speed > 0 then " walking in" else "")
					expect.truthy(r.started, what .. ": started")
					expect.eq(r.entry, "Long", what .. ": a Long swing")
					expect.eq(r.manip, false, what .. ": no manipulation")
					expect.truthy(r.contact, string.format("%s: lands (started at %.2f)", what, r.startDist))
					expect.truthy(r.over <= 1e-6, what .. ": never faster than the rules allow")
					lo, hi = math.min(lo, r.base), math.max(hi, r.base)
				end
			end
			table.insert(notes, string.format("%s start <= %.2f (Master uses <= %.2f, Press %.2f), lands at base %.2f..%.2f", weapon, furthest, used, press, lo, hi))
		end
		return table.concat(notes, "; ")
	end)

	-- Angle ---------------------------------------------------------------------------------

	-- From its range straight on the opponent's facing line, against an
	-- opponent who turns toward where it saw the bot OppReact ago at a
	-- player's turn cap (Strike, 190 deg/s): the cut gets it AngleGoal off
	-- their facing within AngleTime, it attacks, and its blade lands still
	-- ANGLE_N off (its windup circles slower than the cut). Every weapon, a
	-- Right, a Left and an Overhead, both sides. Measured: 18.1 to 18.4 as it
	-- starts, 13.0 (greatsword) to 16.9 (messer) as it lands.
	local ANGLE_N = 12
	test("angle: arrives off the opponent's facing and lands", function()
		local notes = {}
		local cap = P.TurnCap.Strike.Windup.X
		for _, weapon in P.WeaponOrder do
			local range = 4.45 + extraOf(weapon)
			local atStart, atLand = math.huge, math.huge
			for _, side in { 1, -1 } do
				for _, action in { "Right", "Left", "Overhead" } do
					local r = sim({
						weapon = weapon,
						action = action,
						pos = Vector3.new(0, 0, range),
						entry = "Angle",
						side = side,
						range = range,
						oppReact = F.OppReact,
						oppCap = cap,
					})
					local what = string.format("%s %s side %d", weapon, action, side)
					expect.truthy(r.started and r.started <= F.AngleTime + 1e-6, what .. ": attacks within AngleTime")
					expect.truthy(math.abs(r.offStart) >= F.AngleGoal, string.format("%s: %.1f off at the start", what, r.offStart))
					expect.truthy(r.contact, what .. ": lands")
					expect.truthy(r.off * side >= ANGLE_N, string.format("%s: %.1f off when it lands", what, r.off))
					expect.truthy(r.over <= 1e-6 and r.overCircle <= 1e-6, what .. ": within the rules' walk")
					atStart, atLand = math.min(atStart, math.abs(r.offStart)), math.min(atLand, r.off * side)
				end
			end
			table.insert(notes, string.format("%s >= %.1f deg as it starts, >= %.1f as it lands", weapon, atStart, atLand))
		end
		return table.concat(notes, "; ")
	end)

	-- Per frame: what each moment asks for -----------------------------------------------------
	-- Outside its approach nothing changes; in it, a Straight entry changes
	-- nothing, an Angle one cuts and holds its attack, a Long one stands off at
	-- its start and lets it attack from there with no manipulation. Their
	-- release: nothing (its guard's footwork); their recovery: round to the
	-- side they face away from. An attack started re-rolls the entry, and a
	-- Long entry counts as one only from past its attack distance.
	test("step: what each moment asks for", function()
		local c = chooseCtx(1)
		local st = F.new(0)
		st.chosen, st.entry = true, "Straight"
		local out = F.step(st, c, scripted({ 0.5 }))
		expect.truthy(out.range == nil and out.circle == nil and out.startFrom == nil and not out.hold, "not due: nothing")
		c.due = 0.3
		out = F.step(st, c, scripted({ 0.5 }))
		expect.truthy(out.range == nil and out.circle == nil and out.startFrom == nil and not out.hold, "Straight: nothing")
		st = F.new(0)
		st.chosen, st.entry = true, "Angle"
		out = F.step(st, c, scripted({ 0.5 }))
		expect.truthy(out.circle and math.abs(out.circle) > 5 and out.hold, "Angle: cuts and holds")
		st = F.new(0)
		st.chosen, st.entry, st.depth = true, "Long", c.window + 2
		out = F.step(st, c, scripted({ 0.5 }))
		expect.truthy(math.abs(out.range - (c.window + 2 - B.RangeSlack)) < 1e-9 and out.startFrom == c.window + 2 and out.manip == false, "Long: stands off")
		-- their release, their recovery (turned 40 degrees: they face away to the bot's -)
		local their = table.clone(c)
		their.oppAction, their.oppPhase, their.oppSeq = "Right", "Release", 4
		expect.eq(F.step(st, their, scripted({ 0.5 })).circle, nil, "their release: nothing")
		their.oppPhase = "Recovery"
		their.due = 5
		their.oppLook = (CFrame.Angles(0, math.rad(40), 0) * Vector3.new(0, 0, 1))
		local off = F.offFacing(their.pos, their.opp, their.oppLook)
		out = F.step(st, their, scripted({ 0.5 }))
		expect.truthy(out.circle and math.sign(out.circle) == math.sign(off), string.format("their recovery: round the way they face away (%.0f)", off))
		-- an attack started from past its window is a Long swing; the entry is rolled again
		local swing = table.clone(c)
		swing.pos = Vector3.new(0, 0, c.window + 1.5)
		swing.action, swing.phase, swing.seq, swing.cap = "Right", "Windup", 9, 190
		st = F.new(0)
		st.chosen, st.entry, st.depth = true, "Long", c.window + 1.5
		out = F.step(st, swing, scripted({ 0.5, 0 }))
		expect.eq(out.entry, "Long", "a Long swing")
		expect.truthy(out.manip == false and out.circle == 0 and out.pace == 1, "straight in, no manipulation")
		expect.truthy(math.abs(out.range - F.longHold(c.extra)) < 1e-9, "holds the Long range")
		expect.eq(st.entry, "Straight", "the next entry is rolled")
		-- ...from within it, a plain one (with side pressure)
		swing.pos = Vector3.new(0, 0, c.window - 0.5)
		swing.seq = 10
		st = F.new(0)
		st.chosen, st.entry, st.depth = true, "Long", c.window + 1.5
		out = F.step(st, swing, scripted({ 0.5, 0 }))
		expect.eq(out.entry, "Straight", "not a Long swing from within its window")
		expect.truthy(out.manip and out.circle and math.abs(out.circle) > 1, "pressure, manipulation allowed")
	end)

	-- Side pressure -----------------------------------------------------------------------------

	-- The way steer's +circle goes is the way offFacing grows.
	test("pressure: a positive circle raises the angle off their facing", function()
		local pos = Vector3.new(0, 0, 5)
		local before = F.offFacing(pos, Vector3.zero, Vector3.new(0, 0, 1))
		local v = B.steer({ pos = pos, opp = Vector3.zero, center = Vector3.zero, radius = 100, range = 5, speed = 16, circle = 2 })
		local after = F.offFacing(pos + v * 0.05, Vector3.zero, Vector3.new(0, 0, 1))
		expect.truthy(after > before + 0.5, string.format("%.2f -> %.2f", before, after))
	end)

	-- A Straight swing at an opponent turned 30 degrees away (who does not
	-- turn, the hardest case for its own aim, or who tracks it late): it
	-- circles further round the way they are turned, the bearing turns no
	-- faster than TurnShare of its cap (with a little for the radial hold),
	-- it keeps facing them within a few degrees, and its blade still lands,
	-- for every weapon and strike.
	test("pressure: its own swing circles to the side they face away from and still lands", function()
		local notes = {}
		local capX = P.TurnCap.Strike.Release.X
		local worstRate, worstAim = 0, 0
		for _, weapon in P.WeaponOrder do
			local range = 4.45 + extraOf(weapon)
			for _, away in { 30, -30 } do
				for _, action in ATTACKS do
					for _, react in { false, true } do
						local oppYaw = B.yawToward(Vector3.zero, Vector3.new(0, 0, range)) - math.rad(away)
						local r = sim({
							weapon = weapon,
							action = action,
							pos = Vector3.new(0, 0, range),
							range = range,
							entry = "Straight",
							side = 1,
							oppYaw = oppYaw,
							oppReact = if react then F.OppReact else nil,
							oppCap = P.TurnCap.Strike.Windup.X,
						})
						local what = string.format("%s %s, turned %d%s", weapon, action, away, if react then ", tracking" else "")
						expect.truthy(#r.circles > 0, what .. ": circles")
						local sign = math.sign(r.offStart)
						expect.eq(sign, math.sign(away), what .. ": they are turned that way")
						for _, c in r.circles do
							expect.truthy(math.sign(c) == sign, what .. ": circles the way they face away from")
						end
						expect.truthy(r.contact, what .. ": lands")
						if not react then
							expect.truthy(math.abs(r.off) > math.abs(r.offStart) + 5, string.format("%s: further round (%.1f -> %.1f)", what, r.offStart, r.off))
						end
						expect.truthy(r.maxRate <= F.TurnShare * capX * 1.1, string.format("%s: bearing %.0f deg/s", what, r.maxRate))
						expect.truthy(r.maxAim <= 3, string.format("%s: aim within %.1f deg", what, r.maxAim))
						expect.truthy(r.over <= 1e-6 and r.overCircle <= 1e-6, what .. ": within the rules' walk")
						worstRate, worstAim = math.max(worstRate, r.maxRate), math.max(worstAim, r.maxAim)
					end
				end
			end
		end
		table.insert(notes, string.format("bearing <= %.0f deg/s (cap %d), aim off <= %.2f deg", worstRate, capX, worstAim))
		return table.concat(notes, "; ")
	end)

	-- The speeds: at most PressureShare of the sideways walk the phase allows
	-- and the turn bound; a clumsy bot circles PressureFloor of that.
	test("pressure: its speed is bounded by the strafe and the turn cap, scaled by skill", function()
		local c = chooseCtx(1)
		local PW = P
		local walk = PW.Movement.WalkSpeed
		local notes = {}
		for _, phase in { "Windup", "Release" } do
			for _, d in { 3.6, 5.1, 6.4 } do
				local v = F.pressureSpeed(c, 190, "Right", phase, d)
				local strafe = F.strafeSpeed(PW, walk, "Right", phase)
				expect.truthy(v <= F.PressureShare * strafe + 1e-9, "within the strafe")
				expect.truthy(math.deg(v / d) <= F.TurnShare * 190 + 1e-6, "within the turn bound")
				table.insert(notes, string.format("%s@%.1f %.2f", phase, d, v))
			end
		end
		local low = table.clone(c)
		low.skill = 0
		expect.truthy(math.abs(F.pressureSpeed(low, 190, "Right", "Windup", 5) - F.PressureFloor * F.pressureSpeed(c, 190, "Right", "Windup", 5)) < 1e-9, "skill 0: the floor")
		return table.concat(notes, ", ") .. " studs/s"
	end)

	-- While an accel or a drag of its own runs, no circle (ManipControl's
	-- turn plans for a bearing that holds still); a Long swing does not
	-- circle and rolls no manipulation.
	test("pressure: none while it manipulates", function()
		local range = 4.45 + extraOf("Longsword")
		local r = sim({ action = "Right", pos = Vector3.new(0, 0, range), range = range, entry = "Straight", manip = true })
		expect.eq(#r.circles, 0, "no circle with a manipulation")
		expect.truthy(r.contact, "and it lands")
	end)

	-- During their windup it circles the way their blade travels, so their
	-- swing chases it: against an opponent who swings a Right or a Left at
	-- where it saw the bot OppReact ago (turning at their cap), their blade
	-- arrives later than if it circled the other way, or not at all.
	test("pressure: during their windup it goes with their blade, which then arrives later", function()
		local notes = {}
		for _, weapon in P.WeaponOrder do
			local range = 4.45 + extraOf(weapon)
			for _, action in { "Right", "Left" } do
				local with = sim({ weapon = weapon, oppAction = action, pos = Vector3.new(0, 0, range), range = range, oppReact = F.OppReact, oppCap = P.TurnCap.Strike.Windup.X })
				expect.truthy(#with.circles > 0, "circles")
				local dir = math.sign(with.circles[1])
				expect.eq(dir, F.Travel[action], weapon .. " " .. action .. ": with the blade")
				-- the same, made to circle the other way, and standing still
				local against = sim({ weapon = weapon, oppAction = action, pos = Vector3.new(0, 0, range), range = range, oppReact = F.OppReact, oppCap = P.TurnCap.Strike.Windup.X, flip = true })
				local still = sim({ weapon = weapon, oppAction = action, pos = Vector3.new(0, 0, range), range = range, oppReact = F.OppReact, oppCap = P.TurnCap.Strike.Windup.X, plain = true })
				local function show(x)
					return if x then string.format("%.3f", x) else "miss"
				end
				table.insert(notes, string.format("%s %s with %s / still %s / against %s", weapon, action, show(with.theirs), show(still.theirs), show(against.theirs)))
				local w = with.theirs or math.huge
				expect.truthy(w > (against.theirs or math.huge) - 1e-9 or not against.theirs and not with.theirs, weapon .. " " .. action .. ": later than going against it")
				expect.truthy(w >= (still.theirs or math.huge) - 1e-9 or not with.theirs, weapon .. " " .. action .. ": no sooner than standing")
			end
		end
		return table.concat(notes, "; ")
	end)

	-- Near the arena edge it does not circle outward.
	test("pressure: near the arena edge it turns back inward", function()
		local c = chooseCtx(1)
		c.center = Vector3.zero
		c.radius = 12
		c.opp = Vector3.new(0, 0, 6)
		c.pos = Vector3.new(0, 0, 11) -- 1 stud from the edge, beside it
		c.oppLook = Vector3.new(0, 0, 1)
		-- a tangent along X is not outward here: either side is kept
		expect.eq(F.pickSide(c, 1), 1, "along the edge")
		-- the opponent off to one side: one way round heads out of the arena
		c.opp = Vector3.new(3, 0, 7)
		c.pos = Vector3.new(0, 0, 10.5)
		c.oppLook = ((c.pos - c.opp) * FLAT).Unit -- facing it: no side by their facing
		for _, own in { 1, -1 } do
			local s = F.pickSide(c, own)
			local dir = ((c.opp - c.pos) * FLAT).Unit
			local tangent = Vector3.new(-dir.Z, 0, dir.X) * s
			expect.truthy(tangent:Dot(c.pos.Unit) <= 0.3, "not outward (own " .. own .. ")")
		end
		expect.eq(F.pickSide(c, 1), -1, "turned back")
	end)

	local report = table.concat(lines, "\n") .. string.format("\n%d passed, %d failed", passed, failed)
	return { passed = passed, failed = failed, report = report }
end

return Tests
