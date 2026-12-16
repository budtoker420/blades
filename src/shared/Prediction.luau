--!strict
-- Keeps a client's copy of its own fighter (CombatRules state, run ahead of
-- the server so input feels instant) and the server's copy telling the same
-- story. Pure: no instances, no clock of its own, so tests/Prediction.luau
-- can run a client and a server against each other.
--
-- Three things used to let the two drift apart, after which the server sat
-- in a swing the client never made and threw the client's real hits out as
-- "no matching swing":
--   * a buffered attack (pressed during a recovery or lockout) was sent at
--     the press, and each side then decided by its own clock whether it was
--     still fresh enough to start. It is now sent when it starts here.
--   * a turned-down input made the client drop what it had waiting while the
--     server kept its own (the server now drops it too: Rules.dropPending).
--   * nothing ever brought them back together. reconcile() does: when the
--     server's published action and ours differ for longer than a trip can
--     explain, ours gives way.

local Rules = require(script.Parent.CombatRules)

local Prediction = {}

export type Message = { seq: number, input: string, claim: string }
export type State = {
	seq: number, -- last sequence number handed out
	held: { seq: number, input: string }?, -- buffered attack, not yet sent
	driftSince: number?, -- since when the server's action and ours differ
}

function Prediction.new(): State
	return { seq = 0, held = nil, driftSince = nil }
end

-- A buffered attack that has now started is due to be sent (as a "Start");
-- one that was replaced, cancelled or went stale is forgotten.
function Prediction.step(self: State, fighter: any): Message?
	local h = self.held
	if not h then
		return nil
	end
	if fighter.action == h.input and fighter.seq == h.seq then
		self.held = nil
		return { seq = h.seq, input = h.input, claim = "Start" }
	end
	local q = fighter.queued
	if not q or q.seq ~= h.seq then
		self.held = nil
	end
	return nil
end

-- Feeds one input to the local rules. Returns what it became (nil when it
-- did nothing) and the message to send the server now, if any.
function Prediction.press(self: State, fighter: any, input: string, now: number, P: any): (Rules.Result?, Message?)
	local claim = Rules.classify(fighter, input, now, P)
	if claim == "Ignored" then
		if Rules.kindOf(input, P) == "Parry" then
			Rules.onParryMash(fighter, now, P) -- mashing keeps parry locked
		end
		return nil, nil
	end
	local useSeq = fighter.seq -- a feint or morph belongs to the current swing
	if claim ~= "Feint" and claim ~= "Morph" then
		self.seq = math.max(self.seq, fighter.seq) + 1
		useSeq = self.seq
	end
	local result = Rules.input(fighter, input, now, useSeq, P, claim)
	if result.kind == "Ignored" then
		return nil, nil
	end
	if result.kind == "Queued" then
		-- waits here; the server hears of it when (and if) it starts
		self.held = { seq = useSeq, input = input }
		return result, nil
	end
	return result, { seq = useSeq, input = input, claim = claim }
end

-- Our parry blocked something: an attack pressed before we knew is the
-- riposte, now. (The message goes out with the next step().)
function Prediction.onParrySuccess(self: State, fighter: any, now: number, P: any)
	Rules.onParrySuccess(fighter, now, P)
	local q = fighter.queued
	if q and not q.combo and Rules.kindOf(q.input, P) ~= "Parry" and Rules.kindOf(fighter.action, P) == "Parry" then
		Rules.input(fighter, q.input, now, q.seq, P, "Start")
	end
end

-- The server turned an input down and says what it has instead. Taken,
-- unless something newer has been pressed since. Returns whether it was.
function Prediction.denied(self: State, fighter: any, deniedSeq: any, action: any, start: any, serverSeq: any, now: number, P: any): boolean
	if deniedSeq ~= self.seq or typeof(action) ~= "string" or typeof(start) ~= "number" or typeof(serverSeq) ~= "number" then
		return false
	end
	Rules.adopt(fighter, action, start, serverSeq, now, P)
	self.seq = math.max(self.seq, serverSeq)
	self.held = nil
	self.driftSince = nil
	return true
end

-- Compares our action with the one the server publishes (BladeAction,
-- BladeStart, BladeSeq). A difference is normal for a moment (we run ahead
-- by the trip); one that lasts `grace` is a real split and the server's
-- view is taken. Returns whether it was.
function Prediction.reconcile(self: State, fighter: any, action: string, start: number, seq: number, now: number, grace: number, P: any): boolean
	local mine = fighter.action or ""
	if mine == action and (mine == "" or fighter.seq == seq) then
		self.driftSince = nil
		return false
	end
	local since = self.driftSince or now
	self.driftSince = since
	if now - since < grace then
		return false
	end
	Rules.adopt(fighter, action, start, seq, now, P)
	self.seq = math.max(self.seq, seq)
	self.held = nil
	self.driftSince = nil
	return true
end

return Prediction
