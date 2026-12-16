--!nonstrict
-- Tests for ReplicatedStorage.Blades.Prediction: a client's copy of its own
-- fighter and the server's copy must tell the same story, or the server
-- throws the client's hits out as "no matching swing".
-- Runs in Edit mode on fresh clones of Config, CombatRules and Prediction.
--   local T = require(game.ServerStorage.BladesTests.Prediction:Clone())
--   local res = T.run()   -- { passed, failed, report }
--
-- The fight test runs a client and a server against each other for minutes
-- of random play (presses of every kind, hits, hit-stop, parries, flinches)
-- over a delayed link. The server side repeats what BladesServer's Action
-- and Hit handlers do with the rules (they are not a module).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Tests = {}

local function load()
	local src = ReplicatedStorage:WaitForChild("Blades")
	local holder = Instance.new("Folder")
	holder.Name = "_PredictionTest"
	for _, name in { "Config", "CombatRules", "Prediction" } do
		local m = src:FindFirstChild(name)
		assert(m and m:IsA("ModuleScript"), "missing ReplicatedStorage.Blades." .. name)
		m:Clone().Parent = holder
	end
	local ok, mods = pcall(function()
		return { Config = require(holder.Config), R = require(holder.CombatRules), Pred = require(holder.Prediction) }
	end)
	holder:Destroy()
	if not ok then
		error(mods, 0)
	end
	return mods
end

local INPUTS = { "Left", "Right", "Overhead", "Under", "Stab", "Stab", "Feint", "ParryLeft", "ParryRight", "ParryHigh", "ParryLow" }

-- One fight. lag = one-way trip in seconds. Returns counts.
local function fight(M, seed: number, lag: number, weapon: string, seconds: number)
	local Config, Rules, Prediction = M.Config, M.R, M.Pred
	local P = Config.forWeapon(weapon)
	local V = Config.Validation
	local rng = Random.new(seed)
	local t = 100
	local C, S = Rules.new(t, P), Rules.new(t, P)
	local predict = Prediction.new()
	local toServer, toClient = {}, {}
	local hitStopUntil = 0
	local hitDone = {}
	local started = {} -- seq -> true: attacks the client really began
	local out = { sent = 0, accepted = 0, noMatch = 0, window = 0, ghosts = 0, adopted = 0, swings = 0, first = nil }
	local lastServerKey = ""
	local dt = 1 / 60

	local function send(m)
		m.at = t + lag
		table.insert(toServer, m)
	end
	local function tell(m)
		m.at = t + lag
		table.insert(toClient, m)
	end

	for _ = 1, math.floor(seconds / dt) do
		t += dt
		-- server: what has arrived
		while toServer[1] and toServer[1].at <= t do
			local m = table.remove(toServer, 1)
			if m.kind == "Action" then
				local r = Rules.input(S, m.input, t, m.seq, P, m.claim, true)
				if r.kind == "Ignored" then
					Rules.dropPending(S)
					tell({ kind = "Denied", seq = m.seq, action = S.action or "", start = S.start, sseq = S.seq })
				end
			else
				Rules.tick(S, t, P)
				local cfg = S.action and P.Actions[S.action]
				if not cfg or S.seq ~= m.seq or cfg.kind == "Parry" then
					out.noMatch += 1
					out.first = out.first or string.format("seed %d lag %.2f at %.2f: hit of seq %d (%s), server has %s seq %d", seed, lag, t - 100, m.seq, m.action, tostring(S.action), S.seq)
				elseif not S.stopped then
					local el = t - S.start
					if el < cfg.windup - V.EarlyTolerance or el > cfg.windup + cfg.release + V.LateTolerance then
						out.window += 1
					else
						out.accepted += 1
						if rng:NextNumber() < 0.25 then
							Rules.onStopped(S, t, P)
							tell({ kind = "Parried" })
						else
							S.hitAny = true
							Rules.delay(S, P.HitStop * 0.96)
						end
					end
				end
			end
		end
		Rules.tick(S, t, P)
		-- server: things done to the player
		if rng:NextNumber() < 0.004 then
			local cfg = S.action and P.Actions[S.action]
			if cfg and cfg.kind == "Parry" and t >= S.parryFrom and t <= S.parryUntil then
				Rules.onParrySuccess(S, t, P)
				tell({ kind = "Blocked" })
			else
				Rules.onHurt(S, t, P)
				local phase = Rules.phaseOf(S, t, P)
				if cfg and not S.riposte and (phase == "Windup" or (cfg.kind == "Parry" and phase == "Release")) then
					Rules.onFlinched(S, t, P)
					tell({ kind = "Flinched" })
				end
			end
		end
		-- a ghost: the server in an attack the client never began
		local scfg = S.action and P.Actions[S.action]
		if scfg and scfg.kind ~= "Parry" then
			local key = S.seq .. S.action
			if key ~= lastServerKey then
				lastServerKey = key
				out.swings += 1
				if not started[S.seq] then
					out.ghosts += 1
					out.first = out.first or string.format("seed %d lag %.2f at %.2f: server began %s seq %d, never begun by the client", seed, lag, t - 100, S.action, S.seq)
				end
			end
		end
		tell({ kind = "State", action = S.action or "", start = S.start, sseq = S.seq })

		-- client: what has arrived
		local pub
		while toClient[1] and toClient[1].at <= t do
			local m = table.remove(toClient, 1)
			if m.kind == "Denied" then
				Prediction.denied(predict, C, m.seq, m.action, m.start, m.sseq, t, P)
			elseif m.kind == "Parried" then
				if C.action then
					Rules.onStopped(C, t, P)
				end
			elseif m.kind == "Blocked" then
				Prediction.onParrySuccess(predict, C, t, P)
			elseif m.kind == "Flinched" then
				Rules.onFlinched(C, t, P)
			else
				pub = m
			end
		end
		-- client frame (BladesClient.stepFighter, press)
		if t < hitStopUntil then
			Rules.delay(C, dt * 0.96)
		end
		Rules.tick(C, t, P)
		local began = Prediction.step(predict, C)
		if began then
			send({ kind = "Action", seq = began.seq, input = began.input, claim = began.claim })
		end
		if pub and Prediction.reconcile(predict, C, pub.action, pub.start, pub.sseq, t, V.DriftGrace, P) then
			out.adopted += 1
		end
		if rng:NextNumber() < 0.035 then
			Rules.tick(C, t, P)
			local _, message = Prediction.press(predict, C, INPUTS[rng:NextInteger(1, #INPUTS)], t, P)
			if message then
				send({ kind = "Action", seq = message.seq, input = message.input, claim = message.claim })
			end
		end
		local cfg = C.action and P.Actions[C.action]
		if cfg and cfg.kind ~= "Parry" then
			started[C.seq] = true
			local el = t - C.start
			if not C.stopped and el > cfg.windup and el < cfg.windup + cfg.release and not hitDone[C.seq .. C.action] and rng:NextNumber() < 0.12 then
				hitDone[C.seq .. C.action] = true
				C.hitAny = true
				hitStopUntil = t + P.HitStop
				out.sent += 1
				send({ kind = "Hit", seq = C.seq, action = C.action })
			end
		end
	end
	return out
end

function Tests.run()
	local passed, failed, lines = 0, 0, {}
	local function check(name, ok, detail)
		if ok then
			passed += 1
		else
			failed += 1
		end
		table.insert(lines, string.format("%s %s%s", ok and "PASS" or "FAIL", name, detail and (" : " .. detail) or ""))
	end
	local ok, M = pcall(load)
	if not ok then
		return { passed = 0, failed = 1, report = "FAIL load : " .. tostring(M) }
	end
	local Config, Rules, Prediction = M.Config, M.R, M.Pred
	local P = Config.forWeapon("Longsword")
	local A = P.Actions

	-- a buffered attack is held back until it starts ---------------------------
	do
		local f, p = Rules.new(0, P), Prediction.new()
		local r, m = Prediction.press(p, f, "Stab", 10, P)
		check("an attack from rest starts and is sent at once", r and r.kind == "Start" and m ~= nil and m.claim == "Start" and m.seq == 1)
		local late = 10 + Rules.duration("Stab", P) - 0.2
		local r2, m2 = Prediction.press(p, f, "Right", late, P)
		check("an attack pressed late in a recovery is buffered and not sent", r2 and r2.kind == "Queued" and m2 == nil)
		Rules.tick(f, late + 0.1, P)
		check("nothing is sent while it waits", Prediction.step(p, f) == nil and p.held ~= nil)
		Rules.tick(f, late + 0.21, P)
		local m3 = Prediction.step(p, f)
		check("it is sent as a Start the moment it begins", m3 ~= nil and m3.input == "Right" and m3.claim == "Start" and m3.seq == 2 and f.action == "Right")
		check("and only once", Prediction.step(p, f) == nil)
	end
	do
		-- pressed too early: goes stale here, and the server never hears of it
		local f, p = Rules.new(0, P), Prediction.new()
		Prediction.press(p, f, "Stab", 10, P)
		local early = 10 + A.Stab.windup + A.Stab.release + P.Combo.LateInput + 0.02
		local r, m = Prediction.press(p, f, "Right", early, P)
		check("an attack pressed too early in a recovery is buffered", r and r.kind == "Queued" and m == nil)
		Rules.tick(f, 10 + Rules.duration("Stab", P) + 0.05, P)
		check("when it goes stale nothing was ever sent", Prediction.step(p, f) == nil and p.held == nil and f.action == nil)
	end
	do
		-- a combo is sent at the press (the server times it the same way)
		local f, p = Rules.new(0, P), Prediction.new()
		Prediction.press(p, f, "Right", 10, P)
		local r, m = Prediction.press(p, f, "Left", 10 + A.Right.windup + 0.1, P)
		check("a combo press is sent at once", r and r.kind == "Combo" and m ~= nil and m.claim == "Combo")
	end
	do
		-- riposte: the attack was pressed before the client knew its parry held
		local f, p = Rules.new(0, P), Prediction.new()
		Prediction.press(p, f, "ParryLeft", 10, P)
		local r, m = Prediction.press(p, f, "Stab", 10.1, P)
		check("an attack pressed during a parry waits", r and r.kind == "Queued" and m == nil)
		Prediction.onParrySuccess(p, f, 10.15, P)
		local m2 = Prediction.step(p, f)
		check("the parry held: it becomes the riposte and is sent", f.action == "Stab" and f.riposte == true and m2 ~= nil and m2.claim == "Start")
	end

	-- the server swaps a waiting combo for a press that crossed its release ----
	do
		local s = Rules.new(0, P)
		Rules.input(s, "Right", 10, 1, P, "Start", true)
		local releaseEnd = 10 + A.Right.windup + A.Right.release
		Rules.input(s, "Left", releaseEnd - 0.05, 2, P, "Combo", true)
		Rules.tick(s, releaseEnd + 0.01, P)
		check("(setup) the first combo is scheduled", s.combo ~= nil and s.combo.action == "Left")
		local r = Rules.input(s, "Stab", releaseEnd + 0.03, 3, P, "Combo", true)
		check("a second combo press just after the release replaces it", r.kind == "Combo" and s.combo ~= nil and s.combo.action == "Stab" and s.combo.seq == 3)
		local s2 = Rules.new(0, P)
		Rules.input(s2, "Right", 10, 1, P, "Start", true)
		Rules.input(s2, "Left", releaseEnd - 0.05, 2, P, "Combo", true)
		Rules.tick(s2, releaseEnd + 0.01, P)
		local r2 = Rules.input(s2, "Stab", releaseEnd + 0.03, 3, P, "Combo")
		check("but not for the client itself (no slack)", r2.kind == "Ignored" and s2.combo.action == "Left")
	end

	-- adopt / denied / reconcile ---------------------------------------------------
	do
		local f, p = Rules.new(0, P), Prediction.new()
		Prediction.press(p, f, "Right", 10, P)
		check("a denial of an older press is not taken", Prediction.denied(p, f, 0, "", 0, 0, 10.1, P) == false and f.action == "Right")
		check("a denial of the latest press takes the server's view", Prediction.denied(p, f, 1, "", 9, 0, 10.1, P) == true and f.action == nil)
		check("a later press gets a fresh number", select(2, Prediction.press(p, f, "Left", 10.2, P)).seq == 2)
	end
	do
		local f, p = Rules.new(0, P), Prediction.new()
		local G = Config.Validation.DriftGrace
		Prediction.press(p, f, "Right", 10, P) -- the server never got it
		check("a split is tolerated for a moment", Prediction.reconcile(p, f, "", 5, 0, 10.05, G, P) == false and f.action == "Right")
		check("and still just inside the grace", Prediction.reconcile(p, f, "", 5, 0, 10.05 + G - 0.02, G, P) == false)
		check("past the grace the server's view is taken", Prediction.reconcile(p, f, "", 5, 0, 10.05 + G, G, P) == true and f.action == nil)
		-- the server swinging something we are not
		check("a server swing we lack: tolerated first", Prediction.reconcile(p, f, "Stab", 11, 7, 11.1, G, P) == false)
		check("then taken, with its number and start", Prediction.reconcile(p, f, "Stab", 11, 7, 11.1 + G, G, P) == true and f.action == "Stab" and f.seq == 7 and f.start == 11 and p.seq == 7)
		check("agreement clears the count", Prediction.reconcile(p, f, "Stab", 11, 7, 11.2 + G, G, P) == false and p.driftSince == nil)
	end

	-- whole fights -------------------------------------------------------------------
	for _, lag in { 0, 0.03, 0.09 } do
		local sum = { sent = 0, accepted = 0, noMatch = 0, window = 0, ghosts = 0, adopted = 0, swings = 0 }
		local first
		for seed = 1, 9 do
			local r = fight(M, seed, lag, ({ "Longsword", "Greatsword", "Battleaxe" })[seed % 3 + 1], 200)
			for k in sum do
				sum[k] += r[k]
			end
			first = first or r.first
		end
		local detail = string.format(
			"%d hits sent, %d accepted, %d no matching swing, %d outside window, %d of %d server swings were ghosts, %d adoptions%s",
			sum.sent, sum.accepted, sum.noMatch, sum.window, sum.ghosts, sum.swings, sum.adopted, first and ("; first: " .. first) or ""
		)
		-- (a hit the server stopped with a parry is neither accepted nor refused)
		local limit = if lag <= 0.03 then 0.005 else 0.02
		check(string.format("%.0f ms each way: at most %.1f%% of hits lose their swing", lag * 1000, limit * 100), sum.sent > 500 and sum.noMatch <= sum.sent * limit, detail)
		check(string.format("%.0f ms each way: the server starts no swing the client did not", lag * 1000), sum.ghosts <= sum.swings * limit, detail)
	end

	return { passed = passed, failed = failed, report = table.concat(lines, "\n") }
end

return Tests
