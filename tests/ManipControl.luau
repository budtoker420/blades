--!nonstrict
-- Tests for ReplicatedStorage.Blades.ManipControl: how a bot turns a swing it
-- drags or accels. Runs in Edit mode on fresh clones of Config, CombatRules,
-- BotBrain, SwingMath, Weapons, Sweep and ManipControl:
--   local T = require(game.ServerStorage.BladesTests.ManipControl:Clone())
--   local res = T.run()   -- { passed, failed, report }
-- A swing is played as BladesServer plays a bot's, 60 frames a second: yaw
-- by turnStep at its turn rate under the cap, pitch eased at the cap's pitch
-- rate and published (LookPitch) once it has moved 0.02 rad, ManipControl
-- asked each frame from where the bot really is. Where the blade first
-- touches is then found every 2 ms with ManipControl's own target (an R6
-- fighter at rest), standing where the opponent really is (no margin).
-- Some seconds: many swings, each played forward every frame.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Tests = {}

local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_ManipControlTest"
	for _, name in { "Config", "CombatRules", "BotBrain", "SwingMath", "Weapons", "Sweep", "ManipControl" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = holder
	end
	local ok, mods = pcall(function()
		return {
			P = require(holder.Config),
			R = require(holder.CombatRules),
			B = require(holder.BotBrain),
			W = require(holder.Weapons),
			M = require(holder.ManipControl),
		}
	end)
	holder:Destroy()
	assert(ok, mods)
	return mods
end

local expect = {}
function expect.eq(a, b, what)
	if a ~= b then
		error(string.format("%sexpected %s, got %s", what and (what .. ": ") or "", tostring(b), tostring(a)), 2)
	end
end
function expect.truthy(v, what)
	if not v then
		error(what or "expected a truthy value", 2)
	end
end

function Tests.run()
	local mods = load()
	local P, R, B, W, M = mods.P, mods.R, mods.B, mods.W, mods.M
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

	local STRIKES = { "Right", "Left", "Overhead", "Under" }
	local frame = 1 / 60
	local function measureOf(weapon)
		return B.extraMeasure(W.geometry(weapon))
	end
	local function levelTurn(name)
		return P.Dummy.Levels[name].ManipTurn or P.Dummy.ManipTurn
	end

	-- seconds into the release the blade first touches the target, the
	-- swinger turned yawAt(t) / pitchAt(t) degrees and the target distAt(t)
	-- studs off; nil: it never does
	local function contact(weapon, action, distAt, yawAt, pitchAt)
		local cfg = P.forWeapon(weapon).Actions[action]
		for i = 0, math.floor(cfg.release * 1000) - 1, 2 do
			local t = cfg.windup + i / 1000
			if M.touches(action, weapon, cfg, t, distAt(t), 0, yawAt and yawAt(t) or 0, pitchAt and pitchAt(t) or 0) then
				return i / 1000
			end
		end
		return nil
	end
	local function plainAt(weapon, action, d)
		return contact(weapon, action, function()
			return d
		end)
	end

	-- A bot's accel or drag. opts: turnRate (deg/s, default 340), margin
	-- (default Dummy.ManipMargin), recede (studs the opponent steps back
	-- over the swing's windup and release, evenly). Returns the first
	-- touch, and the furthest it turned (degrees along the blade's travel).
	local function botSwing(weapon, action, kind, base, turn, opts)
		opts = opts or {}
		local PW = P.forWeapon(weapon)
		local cfg = PW.Actions[action]
		local s = R.new(0, PW)
		expect.eq(R.input(s, action, 0, 1, PW).kind, "Start", "attack starts")
		local d0 = base + measureOf(weapon)
		local span = cfg.windup + cfg.release
		local function distAt(t)
			return d0 + (opts.recede or 0) * math.clamp(t / span, 0, 1)
		end
		local st = M.new()
		local travel = M.TRAVEL[action]
		local yaw, pitch, sent = 0, 0, 0
		local yaws, pitches = {}, {}
		local peak = 0
		local last = math.ceil(span / frame)
		local swingCap = PW.TurnCap.Strike.Release
		for k = 0, last do
			local t = k * frame
			local ty, tp = M.step(st, {
				kind = kind,
				action = action,
				weapon = weapon,
				cfg = cfg,
				el = t,
				yaw = math.deg(yaw),
				pitch = math.deg(sent),
				distance = distAt(t),
				rise = 0,
				turn = turn,
				rate = { Yaw = B.turnRate(opts.turnRate or 340, swingCap), Pitch = swingCap.Y },
				margin = if opts.margin then opts.margin else P.Dummy.ManipMargin,
				target = opts.target,
			})
			local cap = R.turnCap(s, t, PW)
			yaw = B.turnStep(yaw, math.rad(ty), B.turnRate(opts.turnRate or 340, cap), frame)
			local most = math.rad(if cap then cap.Y else 240) * frame
			pitch += math.clamp(math.rad(tp) - pitch, -most, most)
			if math.abs(pitch - sent) > 0.02 or (pitch == 0 and sent ~= 0) then
				sent = pitch
			end
			yaws[k], pitches[k] = math.deg(yaw), math.deg(sent)
			local along = travel[1] * yaws[k] + travel[2] * pitches[k]
			if math.abs(along) > math.abs(peak) then
				peak = along
			end
		end
		local function at(list)
			return function(t)
				return list[math.min(math.floor(t / frame), last)]
			end
		end
		if opts.target then
			-- against the same boxes, where they stand
			for i = 0, math.floor(cfg.release * 1000) - 1, 2 do
				local t = cfg.windup + i / 1000
				if M.touchesBoxes(action, weapon, cfg, t, opts.target, at(yaws)(t), at(pitches)(t)) then
					return i / 1000, peak
				end
			end
			return nil, peak
		end
		return contact(weapon, action, distAt, at(yaws), at(pitches)), peak
	end

	-- an R6 fighter at rest `d` studs ahead as target boxes (targetFrom's
	-- form), and `extra` boxes beside it: { centre, half } in the same frame
	local function bodyBoxes(d, extra)
		local boxes = {}
		for _, box in M.BODY do
			table.insert(boxes, { cf = CFrame.new(Vector3.new(0, 0, -d) + box[1]), half = box[2] })
		end
		for _, box in extra or {} do
			table.insert(boxes, { cf = CFrame.new(box[1]), half = box[2] })
		end
		return boxes
	end

	-- Every weapon and strike, from nearer than a manipulating bot steps in
	-- to the far end of the fighting range, with the plain turn and Master's:
	-- an accel always lands and never later than a plain strike, a drag
	-- always lands and never sooner. (From the far end the margin leaves an
	-- Overhead or an Under little or nothing: the blade would pass a target
	-- a step further off.)
	test("an accel lands sooner and a drag later, never a miss, every weapon and strike", function()
		for _, weapon in P.WeaponOrder do
			for _, action in STRIKES do
				for _, base in { 3.6, 4.0, 4.9 } do
					local plain = plainAt(weapon, action, base + measureOf(weapon))
					for _, level in { "Normal", "Master" } do
						local what = string.format("%s %s %s at %.2f", level, weapon, action, base)
						local accel = botSwing(weapon, action, "Accel", base, levelTurn(level))
						local drag = botSwing(weapon, action, "Drag", base, levelTurn(level))
						expect.truthy(accel and accel <= plain + 0.002, what .. ": the accel lands, no later")
						expect.truthy(drag and drag >= plain - 0.002, what .. ": the drag lands, no sooner")
					end
				end
				task.wait()
			end
		end
	end)

	-- Master from NearRange, where a manipulating bot stands when its blade
	-- lands (BotBrain.manipRange): about what a player gets (a combat log of
	-- one: drags of 0.131 to 0.176 s, an accel of 0.113). Measured: sideways
	-- drags 0.17 to 0.186 s, accels 0.104 to 0.136; Overhead drags 0.128 to
	-- 0.132, accels 0.064 to 0.087; Under drags 0.088 to 0.134.
	test("Master from NearRange: drags and accels as long as a player's", function()
		local base = B.NearRange
		for _, weapon in P.WeaponOrder do
			local d = base + measureOf(weapon)
			local turn = levelTurn("Master")
			for _, action in STRIKES do
				local what = weapon .. " " .. action
				local plain = plainAt(weapon, action, d)
				local drag = botSwing(weapon, action, "Drag", base, turn)
				local accel = botSwing(weapon, action, "Accel", base, turn)
				local sideways = action == "Right" or action == "Left"
				local wantDrag = if sideways then 0.15 elseif action == "Overhead" then 0.115 else 0.075
				expect.truthy(drag - plain >= wantDrag, string.format("%s: drag %+.3f s, at least %.2f", what, drag - plain, wantDrag))
				if sideways then
					expect.truthy(accel - plain <= -0.095, string.format("%s: accel %+.3f s, at least 0.095 sooner", what, accel - plain))
				elseif action == "Overhead" then
					expect.truthy(accel - plain <= -0.055, string.format("%s: accel %+.3f s, at least 0.055 sooner", what, accel - plain))
				end
			end
			task.wait()
		end
	end)

	-- The levels in order: the further a level may turn, the longer its drag
	-- (to within a frame: the sweep back starts on one).
	test("a level that turns further drags further", function()
		for _, weapon in P.WeaponOrder do
			local last = -math.huge
			for _, level in { "Normal", "Hard", "Brutal", "Master" } do
				local drag = botSwing(weapon, "Right", "Drag", B.NearRange, levelTurn(level))
				expect.truthy(drag and drag >= last - frame, string.format("%s %s: %.3f, not shorter than the level below", weapon, level, drag or -1))
				last = drag
			end
			local plain = plainAt(weapon, "Right", B.NearRange + measureOf(weapon))
			expect.truthy(last - plain >= 0.1, weapon .. ": Master's is a long one")
			task.wait()
		end
	end)

	-- The turn follows the opponent: one stepping back through the swing
	-- (as far as the margin allows for) still meets a drag or an accel.
	test("an opponent stepping back through the swing still meets the blade", function()
		for _, weapon in P.WeaponOrder do
			for _, action in STRIKES do
				for _, kind in { "Drag", "Accel" } do
					local at = botSwing(weapon, action, kind, B.NearRange, levelTurn("Master"), { recede = P.Dummy.ManipMargin })
					expect.truthy(at, string.format("%s %s %s: lands on a receding target", weapon, action, kind))
				end
			end
			task.wait()
		end
	end)

	-- A drag goes away against the blade and comes back once; an accel goes
	-- with it. Nothing for a thrust, nothing past the release.
	test("which way it turns, and only for a strike in its swing", function()
		local turn = levelTurn("Master")
		local _, peak = botSwing("Longsword", "Right", "Drag", B.NearRange, turn)
		expect.truthy(peak < -60, string.format("a drag turns well away from the blade (%d)", peak))
		_, peak = botSwing("Longsword", "Right", "Accel", B.NearRange, turn)
		expect.truthy(peak > 20, string.format("an accel turns with it (%d)", peak))
		_, peak = botSwing("Longsword", "Overhead", "Drag", B.NearRange, turn)
		expect.truthy(peak < -30, string.format("an Overhead drag looks up (%d)", peak))
		local cfg = P.Actions.Right
		local q = { kind = "Drag", action = "Stab", cfg = P.Actions.Stab, el = 0.3, yaw = 0, pitch = 0, distance = 5, turn = turn, rate = { Yaw = 190, Pitch = 134 } }
		local y, p = M.step(M.new(), q)
		expect.truthy(y == 0 and p == 0, "a stab is not turned")
		q.action, q.cfg, q.el, q.yaw = "Right", cfg, cfg.windup + cfg.release + 0.01, -50
		y, p = M.step(M.new(), q)
		expect.truthy(y == 0 and p == 0, "past the release it faces the target again")
		-- once sweeping back, a drag stays sweeping back
		local st = M.new()
		q.el, q.yaw, q.distance = cfg.windup + cfg.release * 0.9, -90, 5
		y = M.step(st, q)
		expect.eq(y, 0, "too late to hold: back")
		expect.truthy(st.back, "latched")
		q.el, q.yaw = 0.1, -10
		expect.eq((M.step(st, q)), 0, "and stays back")
	end)

	-- The target as the server's rays see it: an R6 fighter given as boxes
	-- is the fighter at rest, to the millisecond; one holding a blade out
	-- where a drag faces while it holds (raised to swing) meets the held
	-- blade sooner, and the bot, seeing it, still lands, no sooner than a
	-- plain strike at the same target.
	test("a real target: its parts as they stand", function()
		local turn = levelTurn("Master")
		for _, weapon in P.WeaponOrder do
			local d = B.NearRange + measureOf(weapon)
			local rest = botSwing(weapon, "Right", "Drag", B.NearRange, turn)
			local boxed = botSwing(weapon, "Right", "Drag", B.NearRange, turn, { target = bodyBoxes(d) })
			expect.truthy(rest and boxed and math.abs(rest - boxed) < 0.001, string.format("%s: boxes as the body at rest (%.3f, %.3f)", weapon, rest or -1, boxed or -1))
			-- a blade 3 studs long held out to the swinger's right, where a Right
			-- swing's blade comes from and a held drag faces
			local wide = bodyBoxes(d, { { Vector3.new(2.5, 0.5, -d + 0.8), Vector3.new(1.5, 0.15, 0.15) } })
			local plain
			local cfg = P.forWeapon(weapon).Actions.Right
			for i = 0, math.floor(cfg.release * 1000) - 1, 2 do
				if M.touchesBoxes("Right", weapon, cfg, cfg.windup + i / 1000, wide, 0, 0) then
					plain = i / 1000
					break
				end
			end
			local drag = botSwing(weapon, "Right", "Drag", B.NearRange, turn, { target = wide })
			expect.truthy(plain and drag, weapon .. ": lands on the wider target")
			expect.truthy(drag >= plain - 0.002, string.format("%s: no sooner than a plain strike (%.3f against %.3f)", weapon, drag, plain))
			task.wait()
		end
	end)

	-- The drag is a hold and one sweep back, timed each frame: within a few
	-- ms of the latest first touch any capped turn of up to 90 degrees can
	-- give (every path, searched), with no margin.
	test("a drag with no margin comes near the best any turn can do", function()
		local weapon, action = "Longsword", "Right"
		local PW = P.forWeapon(weapon)
		local cfg = PW.Actions[action]
		local rate = PW.TurnCap.Strike.Release.X
		for _, base in { 4.0, 4.45 } do
			local d = base + measureOf(weapon)
			-- latest first touch over every path on a 2-degree grid
			local step = 2 / rate
			local open = {}
			for k = -90, 90, 2 do
				open[k] = true -- the windup reaches any of them at the cap
			end
			local latest
			for i = 0, math.floor(cfg.release / step) do
				local t = cfg.windup + i * step
				local nextOpen, touched = {}, false
				for k = -90, 90, 2 do
					if open[k] or (i > 0 and (open[k - 2] or open[k + 2])) then
						if M.touches(action, weapon, cfg, t, d, 0, k, 0) then
							touched = true
						else
							nextOpen[k] = true
						end
					end
				end
				if touched then
					latest = i * step
				end
				open = nextOpen
				if i % 10 == 0 then
					task.wait()
				end
			end
			local drag = botSwing(weapon, action, "Drag", base, { Yaw = 90, Pitch = 60 }, { margin = 0 })
			expect.truthy(drag >= latest - 0.015, string.format("at %.2f: %.3f against the best %.3f", base, drag, latest))
		end
	end)

	return { passed = passed, failed = failed, report = table.concat(lines, "\n") }
end

return Tests
