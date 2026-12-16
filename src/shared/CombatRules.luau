--!strict
-- Pure combat rules, shared by client prediction and server authority.
-- No Instances, services or clocks: every function is given the time it
-- acts at and the Config table (P), so the client predicting its own
-- fighter and the server deciding for everyone reach the same answer, and
-- tests can drive it step by step.
--
-- Timeline: every action plays on SwingMath's nominal timeline
-- (Config.Actions windup / release / recovery). Faster variants (riposte,
-- combo, morph) keep that timeline and move the action's start earlier
-- instead, so `now - start` is always nominal time and everything that reads
-- BladeStart (third person, whoosh, hit windows) stays in step.
--
-- Inputs: a strike name (Right / Left / Overhead / Under), "Stab", "Parry"
-- or "Feint". What an input means depends on the state:
--   idle                    -> start it (an attack soon after a successful
--                              parry is a riposte)
--   attack windup           -> Feint cancels; Parry feints into a parry;
--                              the other attack type morphs
--   attack release          -> an attack is queued as a combo
--   busy otherwise          -> buffered for Config.InputBuffer
-- Hits are settled by resolveHit: parry, chamber, or a hit that flinches a
-- winding-up defender.

local Rules = {}

export type Queued = { input: string, seq: number, at: number, combo: boolean }
export type Combo = { action: string, seq: number, start: number, began: number }

export type State = {
	action: string?, -- current action, nil when idle
	seq: number, -- client sequence number of the current action
	start: number, -- virtual start: nominal time is now - start
	began: number, -- real time the current action (or its morph) began
	endedAt: number, -- when the last action ended or was cancelled
	riposte: boolean, -- current attack is a riposte
	chain: number, -- 0 for a fresh attack, +1 per combo
	history: { string }, -- the attacks of the current chain, oldest first (named combos)
	landed: { boolean }, -- per history entry: that attack connected
	hitAny: boolean, -- current swing connected
	stopped: boolean, -- current swing was parried or chambered
	released: boolean, -- release-end bookkeeping done for the current swing
	missStreak: number, -- misses in a row within one combo
	lockUntil: number, -- no attack before this
	parryLockUntil: number, -- no parry before this
	parryFrom: number, -- the block window: hits in [parryFrom, parryUntil]
	parryUntil: number, -- are parried (kept through a riposte)
	parryGuard: string?, -- the parry action that owns the block window (what it stops)
	parryEasy: boolean, -- the current parry costs no stamina
	parrySuccessAt: number, -- last successful parry (riposte, easy parry)
	queued: Queued?,
	combo: Combo?, -- scheduled combo, starts at combo.began
	disarmedUntil: number,
	stamina: number, -- value at staminaAt; regenerates from regenAt
	staminaAt: number,
	regenAt: number,
	bornAt: number, -- when this state was made (the character spawned)
	slowScale: number, -- timed movement slow (hit, parried, disarmed)...
	slowUntil: number, -- ...held until this
}

export type Result = { kind: string, action: string?, reason: string? }
-- wrongGuard: a parry was up and aimed, but its guard does not stop this attack
-- finisher: the hit was an empowered combo finisher (the combo's name)
export type Outcome = { kind: string, flinched: boolean, disarmed: boolean, drain: number, wrongGuard: boolean?, finisher: string? }

local NEVER = -1e9

function Rules.new(now: number, P: any): State
	return {
		action = nil,
		seq = 0,
		start = now,
		began = now,
		endedAt = NEVER,
		riposte = false,
		chain = 0,
		history = {},
		landed = {},
		hitAny = false,
		stopped = false,
		released = false,
		missStreak = 0,
		lockUntil = NEVER,
		parryLockUntil = NEVER,
		parryFrom = NEVER,
		parryUntil = NEVER,
		parryGuard = nil,
		parryEasy = false,
		parrySuccessAt = NEVER,
		queued = nil,
		combo = nil,
		disarmedUntil = NEVER,
		stamina = P.Stamina.Max,
		staminaAt = now,
		regenAt = NEVER,
		bornAt = now,
		slowScale = 1,
		slowUntil = NEVER,
	}
end

function Rules.kindOf(action: string?, P: any): string?
	local cfg = action and P.Actions[action]
	return cfg and cfg.kind or nil
end

function Rules.duration(action: string, P: any): number
	local cfg = P.Actions[action]
	return cfg.windup + cfg.release + cfg.recovery
end

-- Phase of the current action and nominal time into it.
-- "Idle", "Windup", "Release" or "Recovery".
function Rules.phaseOf(s: State, now: number, P: any): (string, number)
	local cfg = s.action and P.Actions[s.action]
	if not cfg then
		return "Idle", 0
	end
	local el = now - s.start
	if el < cfg.windup then
		return "Windup", el
	elseif el < cfg.windup + cfg.release then
		return "Release", el
	elseif el < cfg.windup + cfg.release + cfg.recovery then
		return "Recovery", el
	end
	return "Idle", el
end

-- Stamina ----------------------------------------------------------------------

function Rules.staminaAt(s: State, now: number, P: any): number
	local from = math.max(s.regenAt, s.staminaAt)
	if now <= from then
		return s.stamina
	end
	return math.min(P.Stamina.Max, s.stamina + (now - from) * P.Stamina.RegenRate)
end

function Rules.spend(s: State, now: number, amount: number, P: any)
	if amount <= 0 then
		return
	end
	s.stamina = math.max(0, Rules.staminaAt(s, now, P) - amount)
	s.staminaAt = now
	s.regenAt = now + P.Stamina.RegenDelay
end

local function afford(s: State, now: number, amount: number, P: any): boolean
	return Rules.staminaAt(s, now, P) >= amount
end

-- Humanoid states a real jump starts from.
local GROUNDED = { Running = true, RunningNoPhysics = true, Landed = true, Climbing = true, Swimming = true, Seated = true }

-- A Humanoid state change (Enum.HumanoidStateType item names). Charges
-- Stamina.JumpCost for a real jump only: Jumping entered from the ground, and
-- not within Stamina.JumpGrace of spawning, so spawning, falling, landing and
-- getting up never cost anything. Returns whether it charged.
function Rules.onMoveState(s: State, old: string, new: string, now: number, P: any): boolean
	if new ~= "Jumping" or not GROUNDED[old] or now < s.bornAt + (P.Stamina.JumpGrace or 0) then
		return false
	end
	Rules.spend(s, now, P.Stamina.JumpCost, P)
	return true
end

-- State changes ------------------------------------------------------------------

local function cancel(s: State, now: number)
	s.action = nil
	s.start = now
	s.endedAt = now
	s.riposte = false
	s.queued = nil
	s.combo = nil
	s.parryUntil = math.min(s.parryUntil, now)
end

local function begin(s: State, action: string, now: number, seq: number, P: any, slack: number?)
	local cfg = P.Actions[action]
	local windup = cfg.windup
	-- slack: the server learns of the parry before the client does, so a
	-- client's riposte reaches it a round trip later in the window
	local riposte = cfg.kind ~= "Parry" and now - s.parrySuccessAt <= P.Riposte.Window + 2 * (slack or 0)
	if riposte then
		windup *= P.Riposte.WindupScale
		s.parrySuccessAt = NEVER -- one riposte per parry
	elseif cfg.kind ~= "Parry" then
		s.parryUntil = math.min(s.parryUntil, now) -- attacking ends a block
	end
	s.action = action
	s.seq = seq
	s.start = now - (cfg.windup - windup)
	s.began = now
	s.riposte = riposte
	s.chain = 0
	s.history = if cfg.kind == "Parry" then {} else { action }
	s.landed = {}
	s.hitAny = false
	s.stopped = false
	s.released = false
	s.missStreak = 0
	s.queued = nil
	s.combo = nil
	-- throwing an attack costs stamina whether or not it lands; a riposte is free
	local cost = P.Stamina.AttackCost
	if cfg.kind ~= "Parry" and cost and not riposte then
		Rules.spend(s, now, cost[cfg.kind] or 0, P)
	end
	if cfg.kind == "Parry" then
		s.parryFrom = now
		s.parryUntil = now + cfg.windup + cfg.release
		s.parryGuard = action
		s.parryEasy = now - s.parrySuccessAt <= P.Stamina.EasyParryWindow
	end
end

-- A timed movement slow; the strongest active one holds until the last ends.
local function hamper(s: State, now: number, scale: number, untilT: number)
	if now < s.slowUntil then
		s.slowScale = math.min(s.slowScale, scale)
		s.slowUntil = math.max(s.slowUntil, untilT)
	else
		s.slowScale, s.slowUntil = scale, untilT
	end
end

local function disarm(s: State, now: number, P: any)
	s.stamina = 0
	s.staminaAt = now
	s.regenAt = now + P.Stamina.RegenDelay
	s.disarmedUntil = now + P.Stamina.DisarmTime
	if P.Movement then
		hamper(s, now, P.Movement.Disarmed.Scale, s.disarmedUntil)
	end
	cancel(s, now)
	s.lockUntil = math.max(s.lockUntil, s.disarmedUntil)
	s.parryLockUntil = math.max(s.parryLockUntil, s.disarmedUntil)
end

-- The current parry blocked something: it may now be cut short by a riposte
-- or another parry.
local function parryCancellable(s: State, P: any): boolean
	return Rules.kindOf(s.action, P) == "Parry" and s.parrySuccessAt >= s.began
end

-- When the current action stops holding the fighter.
local function freeAt(s: State, P: any): number
	if not s.action then
		return s.endedAt
	end
	return s.start + Rules.duration(s.action :: string, P)
end

-- Whether an action of this kind may begin now (tolerance: server leniency).
local function canBegin(s: State, kind: string, now: number, P: any, tolerance: number): boolean
	local t = now + tolerance
	if t < s.disarmedUntil then
		return false
	end
	if kind == "Parry" then
		if t < s.parryLockUntil then
			return false
		end
		if parryCancellable(s, P) then
			return true
		end
		if s.stopped and s.action then
			return true -- parried / chambered: a parry is allowed in the recovery
		end
	else
		if t < s.lockUntil then
			return false
		end
		if parryCancellable(s, P) then
			return true -- riposte
		end
	end
	return t >= freeAt(s, P)
end

-- Named combos (Config.Combos) ----------------------------------------------------

-- The longest listed sequence that this chain of attacks ends with, or nil.
function Rules.comboMatch(history: { string }, P: any): any
	local list = P.Combos and P.Combos.List
	local best = nil
	if list then
		local h = #history
		for _, def in list do
			local seq = def.sequence
			local n = #seq
			if n >= 2 and n <= h and (not best or n > #best.sequence) then
				local same = true
				for i = 1, n do
					if history[h - n + i] ~= seq[i] then
						same = false
						break
					end
				end
				if same then
					best = def
				end
			end
		end
	end
	return best
end

-- The combo the current attack finishes, and whether it is empowered: enough
-- of the sequence's earlier attacks landed (Combos.NeedHits). nil, false
-- when the attack finishes nothing.
function Rules.finisher(s: State, P: any): (any, boolean)
	if Rules.kindOf(s.action, P) == nil or Rules.kindOf(s.action, P) == "Parry" then
		return nil, false
	end
	local def = Rules.comboMatch(s.history, P)
	if not def then
		return nil, false
	end
	local h, hits = #s.history, 0
	for i = h - #def.sequence + 1, h - 1 do
		if s.landed[i] then
			hits += 1
		end
	end
	return def, hits >= (P.Combos.NeedHits or 0)
end

-- Damage multiplier of the current attack from its combo (1 unless it is an
-- empowered finisher).
function Rules.finisherDamage(s: State, P: any): number
	local def, hot = Rules.finisher(s, P)
	return if def and hot and def.Damage then def.Damage else 1
end

-- Extra stamina it costs to parry or chamber the current attack (0 unless it
-- is an empowered finisher).
function Rules.finisherDrain(s: State, P: any): number
	local def, hot = Rules.finisher(s, P)
	return if def and hot and def.Drain then def.Drain else 0
end

-- Release end to the next release start when `nextAction` is chained now: a
-- finisher's Speed shortens it. Depends on the sequence only, never on hits.
local function comboTime(s: State, nextAction: string, P: any): number
	local history = table.clone(s.history)
	table.insert(history, nextAction)
	local def = Rules.comboMatch(history, P)
	return P.Combo.Time[P.Actions[nextAction].kind] * (if def and def.Speed then def.Speed else 1)
end

-- Inputs -----------------------------------------------------------------------

local function ignored(reason: string): Result
	return { kind = "Ignored", reason = reason }
end

-- Window checks shared by classify (strict) and input (maybe lenient).
local function feintable(s: State, now: number, P: any, slack: number): boolean
	local cfg = s.action and P.Actions[s.action]
	if not cfg or cfg.kind == "Parry" or s.riposte or s.stopped then
		return false
	end
	local el = now - s.start
	return el < cfg.windup + slack and el - slack < cfg.windup - P.Feint.Cutoff
end

local function morphable(s: State, input: string, now: number, P: any, slack: number): boolean
	local cfg = s.action and P.Actions[s.action]
	local icfg = P.Actions[input]
	if not cfg or not icfg or cfg.kind == "Parry" or icfg.kind == "Parry" or icfg.kind == cfg.kind then
		return false
	end
	if s.riposte or s.stopped then
		return false
	end
	local el = now - s.start
	return el - slack < cfg.windup - P.Morph.Cutoff
end

local function comboable(s: State, now: number, P: any, slack: number): boolean
	local cfg = s.action and P.Actions[s.action]
	if not cfg or cfg.kind == "Parry" or s.stopped or s.combo then
		return false
	end
	local el = now - s.start
	return el + slack >= cfg.windup and el - slack < cfg.windup + cfg.release + P.Combo.LateInput
end

-- What an input would do in this state, judged strictly (no slack):
-- "Feint", "FeintParry", "Morph", "Combo", "Start", "Queued" or "Ignored".
-- The client sends this along with the input, and the server checks that
-- claim leniently instead of guessing again from a slightly later clock.
function Rules.classify(s: State, input: string, now: number, P: any): string
	Rules.tick(s, now, P)
	if now < s.disarmedUntil then
		return "Ignored"
	end
	if input == "Feint" then
		return if feintable(s, now, P, 0) then "Feint" else "Ignored"
	end
	local icfg = P.Actions[input]
	if not icfg then
		return "Ignored"
	end
	if icfg.kind == "Parry" then
		if feintable(s, now, P, 0) then
			return "FeintParry"
		end
		if canBegin(s, "Parry", now, P, 0) then
			return "Start"
		end
		-- a parry is a timed commitment: unless Config says otherwise it cannot
		-- be queued, so mashing the button never chains one parry into the next
		return if P.Parry.Buffered then "Queued" else "Ignored"
	end
	local phase = Rules.phaseOf(s, now, P)
	local kind = Rules.kindOf(s.action, P)
	if kind and kind ~= "Parry" and phase == "Windup" then
		return if morphable(s, input, now, P, 0) then "Morph" else "Ignored"
	end
	if comboable(s, now, P, 0) then
		return "Combo"
	end
	return if canBegin(s, icfg.kind, now, P, 0) then "Start" else "Queued"
end

-- Applies one input. claim = what the sender's own classify said (the
-- server passes the client's claim); without one it is classified here.
-- lenient = judging an input that left the client a moment ago: windows get
-- Config.Validation slack.
function Rules.input(s: State, input: string, now: number, seq: number, P: any, claim: string?, lenient: boolean?): Result
	Rules.tick(s, now, P)
	local slack = if lenient then P.Validation.InputSlack else 0
	local tolerance = if lenient then P.Validation.StartTolerance else 0
	local kind = claim or Rules.classify(s, input, now, P)
	if kind == "Ignored" then
		return ignored("not allowed now")
	end
	if now + tolerance < s.disarmedUntil then
		return ignored("disarmed")
	end
	local icfg = P.Actions[input]
	if input ~= "Feint" and not icfg then
		return ignored("unknown input")
	end

	if kind == "Feint" or kind == "FeintParry" then
		if (kind == "Feint") ~= (input == "Feint") or (kind == "FeintParry" and icfg.kind ~= "Parry") then
			return ignored("bad claim")
		end
		if not feintable(s, now, P, slack) then
			-- the attack it cancels may still be waiting to start here
			local q = s.queued
			if q and not q.combo and Rules.kindOf(q.input, P) ~= "Parry" then
				s.queued = nil
				if kind == "Feint" then
					s.lockUntil = math.max(s.lockUntil, now + P.Feint.Lockout)
					return { kind = "Feint" }
				end
				if canBegin(s, "Parry", now, P, tolerance) then
					begin(s, input, now, seq, P)
				elseif P.Parry.Buffered then
					s.queued = { input = input, seq = seq, at = now, combo = false }
				end
				return { kind = "FeintParry", action = input }
			end
			return ignored("too late to feint")
		end
		if not afford(s, now, P.Stamina.FeintCost, P) then
			return ignored("stamina")
		end
		Rules.spend(s, now, P.Stamina.FeintCost, P)
		cancel(s, now)
		if kind == "Feint" then
			s.lockUntil = math.max(s.lockUntil, now + P.Feint.Lockout)
			return { kind = "Feint" }
		end
		begin(s, input, now, seq, P)
		return { kind = "FeintParry", action = input }
	end

	if kind == "Morph" then
		if not morphable(s, input, now, P, slack) then
			return ignored("too late to morph")
		end
		if not afford(s, now, P.Stamina.MorphCost, P) then
			return ignored("stamina")
		end
		Rules.spend(s, now, P.Stamina.MorphCost, P)
		local cfg = P.Actions[s.action :: string]
		local keep = math.clamp((now - s.start) / cfg.windup, 0, 1) * P.Morph.Keep
		s.action = input
		s.start = now - keep * icfg.windup
		s.began = now
		s.history[math.max(#s.history, 1)] = input -- the chain now holds the morphed attack
		return { kind = "Morph", action = input }
	end

	if kind == "Combo" then
		if icfg.kind == "Parry" then
			return ignored("no combo now")
		end
		if not comboable(s, now, P, slack) then
			-- the sender's clock runs a little behind (the trip, hit-stop): its
			-- release was still open, so there the press replaced the combo it
			-- had waiting. Here that combo is already scheduled: swap it.
			local c = s.combo
			local cfg = s.action and P.Actions[s.action]
			if lenient and c and cfg and cfg.kind ~= "Parry" and not s.stopped and now < c.began then
				local releaseEnd = s.start + cfg.windup + cfg.release
				if now - releaseEnd <= slack + (P.HitStop or 0) then
					local start = releaseEnd + comboTime(s, input, P) - icfg.windup
					s.combo = { action = input, seq = seq, start = start, began = math.max(now, start) }
					return { kind = "Combo", action = input }
				end
			end
			return ignored("no combo now")
		end
		if s.released then
			-- the release has already been settled: chain straight away
			local cfg = P.Actions[s.action :: string]
			local releaseEnd = s.start + cfg.windup + cfg.release
			local start = releaseEnd + comboTime(s, input, P) - icfg.windup
			s.combo = { action = input, seq = seq, start = start, began = math.max(now, start) }
			Rules.tick(s, now, P)
		else
			s.queued = { input = input, seq = seq, at = now, combo = true }
		end
		return { kind = "Combo", action = input }
	end

	if kind ~= "Start" and kind ~= "Queued" then
		return ignored("bad claim")
	end
	if canBegin(s, icfg.kind, now, P, tolerance) then
		begin(s, input, now, seq, P, slack)
		return { kind = "Start", action = input }
	end
	if icfg.kind == "Parry" and not P.Parry.Buffered then
		return ignored("parry locked")
	end
	s.queued = { input = input, seq = seq, at = now, combo = false }
	return { kind = "Queued", action = input }
end

-- Advances time: settles the end of a release (miss cost, combo), starts a
-- scheduled combo, ends a finished action and starts a buffered input.
-- Returns event names ("Missed", "Combo", "Ended", "Buffered").
function Rules.tick(s: State, now: number, P: any): { string }
	local events = {}
	for _ = 1, 6 do -- each pass may change the action; bounded
		local cfg = s.action and P.Actions[s.action]
		if cfg then
			local releaseEnd = s.start + cfg.windup + cfg.release
			if cfg.kind ~= "Parry" and not s.released and not s.stopped and now >= releaseEnd then
				s.released = true
				if s.hitAny then
					s.missStreak = 0
				else
					s.missStreak += 1
					local cost = P.Stamina.MissCost[cfg.kind] or 0
					if s.missStreak >= 2 then
						cost *= P.Stamina.MissStreakMult
					end
					Rules.spend(s, releaseEnd, cost, P)
					table.insert(events, "Missed")
				end
				local q = s.queued
				if q and q.combo then
					local ncfg = P.Actions[q.input]
					local start = releaseEnd + comboTime(s, q.input, P) - ncfg.windup
					s.combo = { action = q.input, seq = q.seq, start = start, began = math.max(releaseEnd, start) }
					s.queued = nil
				end
			end
			local c = s.combo
			if c and now >= c.began then
				local chain, streak = s.chain + 1, s.missStreak
				local history, landed = s.history, s.landed
				landed[#history] = s.hitAny
				begin(s, c.action, c.began, c.seq, P)
				s.start = c.start
				s.riposte = false
				s.chain = chain
				s.missStreak = streak
				table.insert(history, c.action)
				while #history > 8 do
					table.remove(history, 1)
					table.remove(landed, 1)
				end
				s.history, s.landed = history, landed
				table.insert(events, "Combo")
				continue
			end
			local finish = s.start + cfg.windup + cfg.release + cfg.recovery
			if now >= finish then
				s.action = nil
				s.endedAt = finish
				s.riposte = false
				s.combo = nil
				table.insert(events, "Ended")
				continue
			end
			break
		end
		-- idle: start a buffered input once allowed, if it is still fresh
		local q = s.queued
		if not q then
			break
		end
		local kind = Rules.kindOf(q.input, P) or "Strike"
		local lock = if kind == "Parry" then s.parryLockUntil else s.lockUntil
		local at = math.max(s.endedAt, lock, s.disarmedUntil, q.at)
		if at - q.at > P.InputBuffer then
			s.queued = nil
			break
		end
		if now < at then
			break
		end
		s.queued = nil
		begin(s, q.input, at, q.seq, P)
		table.insert(events, "Buffered")
	end
	return events
end

-- Shifts the current action later (hit-stop freezes the swing for a moment).
function Rules.delay(s: State, amount: number)
	if s.action and amount > 0 then
		s.start += amount
		local c = s.combo
		if c then
			c.start += amount
			c.began += amount
		end
	end
end

-- Forgets whatever is waiting to start (a buffered input, a scheduled combo).
-- The server does this when it turns an input down, as the client does on
-- hearing so (Rules.adopt), so neither starts something the other dropped.
function Rules.dropPending(s: State)
	s.queued = nil
	s.combo = nil
end

-- Takes another copy's view of this fighter's action (the client falling
-- back to the server's): `action` ("" for none) begun at `start` as `seq`.
-- Anything waiting to start is dropped.
function Rules.adopt(s: State, action: string, start: number, seq: number, now: number, P: any)
	local cfg = P.Actions[action]
	s.queued, s.combo, s.riposte, s.stopped = nil, nil, false, false
	if not cfg or now - start >= Rules.duration(action, P) then
		if s.action then
			s.action = nil
			s.endedAt = now
		end
	else
		s.action, s.start, s.seq, s.began = action, start, seq, now
		s.released = now - start >= cfg.windup + cfg.release
		if cfg.kind ~= "Parry" then
			s.parryUntil = math.min(s.parryUntil, now)
		end
	end
end

-- The attacker's swing was parried or chambered: straight into recovery.
function Rules.onStopped(s: State, now: number, P: any)
	local cfg = s.action and P.Actions[s.action]
	if cfg then
		local recovery = cfg.windup + cfg.release
		if now - s.start < recovery then
			s.start = now - recovery
		end
	end
	s.stopped = true
	s.released = true
	s.queued = nil
	s.combo = nil
	s.lockUntil = math.max(s.lockUntil, now + P.ParriedStun)
	s.parryLockUntil = math.max(s.parryLockUntil, now + P.ParriedParryLock)
	local M = P.Movement
	if M then
		hamper(s, now, M.Parried.Scale, now + M.Parried.Time)
	end
end

-- Taking a hit slows the fighter for a moment (flinched or not).
function Rules.onHurt(s: State, now: number, P: any)
	local M = P.Movement
	if M then
		hamper(s, now, M.Hit.Scale, now + M.Hit.Time)
	end
end

-- Taking a hit while winding up (or holding a parry that did not cover it).
function Rules.onFlinched(s: State, now: number, P: any)
	cancel(s, now)
	s.lockUntil = math.max(s.lockUntil, now + P.Flinch.Lockout)
end

-- A parry press that was refused. Mashing is punished: while a failed parry
-- (or a parry lock) holds the fighter, every further press keeps parry locked
-- for Parry.MashLock after that press, so the button has to be let go.
function Rules.onParryMash(s: State, now: number, P: any)
	local lock = P.Parry.MashLock
	if not lock or lock <= 0 or now < s.disarmedUntil or parryCancellable(s, P) then
		return
	end
	if Rules.kindOf(s.action, P) == "Parry" or now < s.parryLockUntil then
		s.parryLockUntil = math.max(s.parryLockUntil, now + lock)
	end
end

-- Whether a parry press would do something right now (for the HUD).
function Rules.parryReady(s: State, now: number, P: any): boolean
	return now >= s.disarmedUntil and (feintable(s, now, P, 0) or canBegin(s, "Parry", now, P, 0))
end

-- This fighter's parry blocked something (client mirror of resolveHit).
function Rules.onParrySuccess(s: State, now: number, P: any)
	s.parrySuccessAt = now
	s.parryUntil = math.max(s.parryUntil, now + P.Parry.SuccessExtend)
end

function Rules.onDisarmed(s: State, now: number, P: any)
	disarm(s, now, P)
end

-- Hits ----------------------------------------------------------------------------

-- Same stab, or the same strike: two fighters facing each other swinging the
-- same named strike are mirror images, so their blades meet head on.
function Rules.chambers(incoming: string, own: string, P: any): boolean
	local a, b = Rules.kindOf(incoming, P), Rules.kindOf(own, P)
	if a == "Stab" and b == "Stab" then
		return true
	end
	return a == "Strike" and b == "Strike" and incoming == own
end

-- Directional parrying (Config.Parry.Guards): whether the guard `guard` (a
-- parry action) stops the attack `attack`. The plain "Parry", an unknown
-- guard, or Directional off: it stops everything.
function Rules.parryStops(guard: string?, attack: string?, P: any): boolean
	local guards = P.Parry.Directional and P.Parry.Guards
	local stops = guards and guard and guards[guard]
	if not stops then
		return true
	end
	return attack ~= nil and stops[attack] == true
end

-- The guards that stop `attack`, in name order (the plain "Parry" when
-- parrying is not directional or no guard lists the attack).
function Rules.guardsFor(attack: string, P: any): { string }
	local out = {}
	if P.Parry.Directional and P.Parry.Guards then
		for guard, stops in P.Parry.Guards do
			if stops[attack] and P.Actions[guard] then
				table.insert(out, guard)
			end
		end
		table.sort(out)
	end
	if #out == 0 then
		out[1] = "Parry"
	end
	return out
end

-- Whether a player may send this input: with directional parrying on, the
-- undirected "Parry" is not theirs to use.
function Rules.inputAllowed(input: string, P: any): boolean
	if input == "Parry" and P.Parry.Directional and P.Parry.Guards and next(P.Parry.Guards) ~= nil then
		return false
	end
	return true
end

-- Whether a defender looking along defLook from defEye can parry a blade at
-- threatPoint swung by an attacker standing at attackerPos: the attacker must
-- be in front, and the blade within the parry cone around the view.
function Rules.parryCovers(defLook: Vector3, defEye: Vector3, attackerPos: Vector3, threatPoint: Vector3, P: any): boolean
	local flatLook = defLook * Vector3.new(1, 0, 1)
	local flatTo = (attackerPos - defEye) * Vector3.new(1, 0, 1)
	if flatLook.Magnitude > 1e-3 and flatTo.Magnitude > 0.05 then
		if flatLook.Unit:Dot(flatTo.Unit) < P.ParryFacingDot then
			return false
		end
	end
	local to = threatPoint - defEye
	if to.Magnitude < 1e-3 or defLook.Magnitude < 1e-3 then
		return true
	end
	return defLook.Unit:Dot(to.Unit) >= math.cos(math.rad(P.Parry.ConeDeg))
end

-- Settles the attacker's blade reaching the defender. covered = parryCovers
-- for this hit. Mutates both states. P is the attacker's parameters, PD the
-- defender's (their weapons may differ; PD defaults to P): what a parry
-- costs is the attacker's Drain less the defender's ParryNegation.
function Rules.resolveHit(att: State, def: State, now: number, covered: boolean, P: any, PD: any?): Outcome
	local D = PD or P
	local acfg = att.action and P.Actions[att.action]
	if not acfg or acfg.kind == "Parry" or att.stopped then
		return { kind = "None", flinched = false, disarmed = false, drain = 0 }
	end
	local drain = math.max(0, (P.Stamina.Drain[acfg.kind] or 0) - D.Stamina.ParryNegation)
	local extra = Rules.finisherDrain(att, P) -- an empowered finisher is heavier to stop
	local armed = now >= def.disarmedUntil

	local function block(kind: string, cost: number): Outcome
		local out = { kind = kind, flinched = false, disarmed = false, drain = cost }
		if cost > 0 and Rules.staminaAt(def, now, D) - cost <= 0 then
			disarm(def, now, D) -- the block holds, but the weapon is lost
			out.disarmed = true
		else
			Rules.spend(def, now, cost, D)
		end
		Rules.onStopped(att, now, P)
		return out
	end

	-- parry: the block window is open (also through a riposte), covers it, and
	-- the guard held is one that stops this attack
	local blocking = covered and armed and now >= def.parryFrom and now <= def.parryUntil + D.Parry.LateTolerance
	local wrongGuard = blocking and not Rules.parryStops(def.parryGuard, att.action, D)
	if blocking and not wrongGuard then
		local out = block("Parried", (if def.parryEasy then 0 else drain) + extra)
		if not out.disarmed then
			Rules.onParrySuccess(def, now, D)
		end
		return out
	end

	-- chamber: attacking into the attack with the matching one, just in time
	local dcfg = def.action and D.Actions[def.action]
	if
		covered
		and armed
		and dcfg
		and dcfg.kind ~= "Parry"
		and not def.riposte
		and not def.stopped
		and def.began >= att.began
		and now - def.began <= D.Chamber.Window
		and Rules.chambers(att.action :: string, def.action :: string, P)
	then
		return block("Chambered", (D.Stamina.ChamberCost or drain) + extra)
	end

	-- hit: interrupts a windup (not a riposte's) or an unfinished parry
	if att.released and not att.hitAny and att.missStreak > 0 then
		-- the release was settled as a miss a moment before this hit arrived:
		-- give the miss cost back
		local cost = P.Stamina.MissCost[acfg.kind] or 0
		if att.missStreak >= 2 then
			cost *= P.Stamina.MissStreakMult
		end
		att.stamina = math.min(P.Stamina.Max, Rules.staminaAt(att, now, P) + cost)
		att.staminaAt = now
		att.missStreak = 0
	end
	att.hitAny = true
	-- landing a hit pays back (without touching the regen delay)
	local gain = P.Stamina.HitGain or 0
	if gain > 0 then
		att.stamina = math.min(P.Stamina.Max, Rules.staminaAt(att, now, P) + gain)
		att.staminaAt = now
	end
	Rules.onHurt(def, now, D)
	local flinched = false
	if dcfg and not def.riposte then
		local phase = Rules.phaseOf(def, now, D)
		if phase == "Windup" or (dcfg.kind == "Parry" and phase == "Release") then
			Rules.onFlinched(def, now, D)
			flinched = true
		end
	end
	local fdef, hot = Rules.finisher(att, P)
	return {
		kind = "Hit",
		flinched = flinched,
		disarmed = false,
		drain = 0,
		wrongGuard = wrongGuard or nil,
		finisher = if fdef and hot then fdef.name else nil,
	}
end

-- Camera turn limit for the current phase, deg/s { X, Y }, or nil.
function Rules.turnCap(s: State, now: number, P: any): { X: number, Y: number }?
	local cfg = s.action and P.Actions[s.action]
	if not cfg or s.stopped then
		return nil
	end
	if cfg.kind == "Parry" and s.parrySuccessAt >= s.began then
		return nil
	end
	local caps = P.TurnCap[cfg.kind]
	local phase = Rules.phaseOf(s, now, P)
	return caps and caps[phase] or nil
end

-- Most yaw (degrees) a fighter can have turned in `seconds` of attacking.
function Rules.maxTurn(kind: string, seconds: number, P: any): number
	local caps = P.TurnCap[kind]
	local rate = 0
	if caps then
		for _, cap in caps do
			rate = math.max(rate, cap.X)
		end
	end
	if rate == 0 then
		return math.huge
	end
	return rate * math.max(0, seconds) * P.Validation.TurnFactor + P.Validation.TurnSlackDeg
end

-- Armour ------------------------------------------------------------------------------
-- Config.Armor sets. `armor` is the wearer's Armor attribute: a set's name;
-- nil, "" or a name Config.Armor does not have means no armour.

local function armorSet(armor: any, P: any): any
	local sets = P.Armor
	if type(armor) ~= "string" or type(sets) ~= "table" then
		return nil
	end
	return sets[armor]
end

-- Multiplier of the damage the wearer takes from an attack of `kind`
-- ("Strike" / "Stab"); 1 without armour or for a kind the set does not list.
-- P is the attacker's: its weapon's ArmorPierce is the share of the armour's
-- protection that is ignored (0 none, 1 all of it).
function Rules.armorDamage(armor: any, kind: string, P: any): number
	local set = armorSet(armor, P)
	local m = set and set.Damage and set.Damage[kind]
	if type(m) ~= "number" then
		return 1
	end
	local pierce = if type(P.ArmorPierce) == "number" then math.clamp(P.ArmorPierce, 0, 1) else 0
	return 1 - (1 - m) * (1 - pierce)
end

-- Multiplier of the wearer's walk speed (moveScale applies it); 1 without armour.
function Rules.armorMoveScale(armor: any, P: any): number
	local set = armorSet(armor, P)
	local m = set and set.MoveScale
	return if type(m) == "number" then m else 1
end

-- Movement ---------------------------------------------------------------------------
-- Config.Movement multipliers of walk speed. forward = cosine between the
-- direction moved and the direction faced (1 ahead, 0 sideways, -1 back);
-- nil skips the direction penalty and the lunge. armor = the wearer's Armor
-- attribute; its MoveScale multiplies everything else.

-- Walk speed multiplier and release lunge at `now`. Returns (scale, lunge):
-- ease toward `scale` (Rules.moveStep does), then multiply by `lunge`, which
-- is already smooth in time (a half-sine pulse, 1 outside it).
function Rules.moveScale(s: State, now: number, P: any, forward: number?, armor: any?): (number, number)
	local M = P.Movement
	local worn = Rules.armorMoveScale(armor, P)
	if not M then
		return worn, 1
	end
	local scale = 1
	local cfg = s.action and P.Actions[s.action]
	local phase, el = Rules.phaseOf(s, now, P)
	if cfg then
		local byKind = M.Action[cfg.kind]
		scale = byKind and byKind[phase] or 1
	end
	local slowed = now < s.slowUntil
	if slowed then
		scale = math.min(scale, s.slowScale)
	end
	scale *= worn
	if not forward or forward ~= forward then
		return scale, 1
	end
	local f = math.clamp(forward, -1, 1)
	if f >= 0 then
		scale *= M.Strafe + (1 - M.Strafe) * f
	else
		scale *= M.Strafe + (M.Back - M.Strafe) * -f
	end
	-- lunge: an attack entering release while moving forward (Mordhau)
	local L = M.Lunge
	local lunge = 1
	if cfg and cfg.kind ~= "Parry" and phase == "Release" and not s.stopped and not slowed and f >= L.MinForward then
		local x = (el - cfg.windup) / L.Time
		if x >= 0 and x < 1 then
			lunge = 1 + (L.Scale - 1) * math.sin(math.pi * x)
		end
	end
	return scale, lunge
end

-- Eases a smoothed scale toward target over Config.Movement.Smooth seconds.
function Rules.approach(current: number, target: number, dt: number, P: any): number
	local tau = P.Movement and P.Movement.Smooth or 0
	if tau <= 0 then
		return target
	elseif dt <= 0 then
		return current
	end
	return target + (current - target) * math.exp(-dt / tau)
end

-- One frame of movement: smooth = last frame's eased scale (start at 1).
-- Returns (multiplier for this frame's walk speed, new smooth).
function Rules.moveStep(smooth: number, s: State, now: number, dt: number, P: any, forward: number?, armor: any?): (number, number)
	local target, lunge = Rules.moveScale(s, now, P, forward, armor)
	local eased = Rules.approach(smooth, target, dt, P)
	return eased * lunge, eased
end

return Rules
