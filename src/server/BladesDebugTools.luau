--!strict
-- Pure logic behind the debug menu's server tools (BladesDebugServer, the
-- Tool remote): argument checks, where Bring puts a dummy, what a dummy Reset
-- sets, and the changes the tools make to a fighter's CombatRules state
-- (infinite stamina, drain, forced states, a fresh state). Nothing here
-- touches an Instance or a service; the rules module is passed in, so tests
-- can call every function on cloned modules without a running game.

local Tools = {}

-- Bring: studs in front of the player, clamped; a bad value gets the default
Tools.BRING_MIN = 2
Tools.BRING_MAX = 30
Tools.BRING_DEFAULT = 6

-- seconds a forced state waits for the moment it belongs to (Stun: the next
-- attack's release, Flinch: the next attack's windup) before it is dropped
Tools.ARM_TIME = 10

-- the per-fighter cheats and the attribute that shows each on the model
Tools.FLAGS = { God = "DebugGod", InfStamina = "DebugInfStamina" }

-- forced states and the Feedback kind each is announced with (the one the
-- real event sends, so the clients react as they would to it)
Tools.FORCED = { Stun = "Parried", Flinch = "Flinched", Disarm = "Disarmed" }
-- the forced states that wait for a swing; the rest happen at once
Tools.WAITS = { Stun = true, Flinch = true }
Tools.ARMED_ATTRIBUTE = "DebugArmed" -- comma-separated forced states still waiting

-- R6 limbs Kill may take off first (BladesDismember's names)
Tools.CUTS = { "Head", "Right Arm", "Left Arm", "Right Leg", "Left Leg" }

-- what a dummy Reset sets, in order (nil clears the attribute)
local RESET: { { name: string, value: any } } = {
	{ name = "AutoAttack", value = false },
	{ name = "AutoDefend", value = false },
	{ name = "FaceTarget", value = false },
	{ name = "DebugRepeat", value = nil },
	{ name = "DebugGod", value = nil },
	{ name = "DebugInfStamina", value = nil },
	{ name = "DebugArmed", value = nil },
}
Tools.RESET = RESET

local function finite(v: any): boolean
	return typeof(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- Bring distance from whatever the client sent.
function Tools.bringDistance(v: any): number
	if not finite(v) then
		return Tools.BRING_DEFAULT
	end
	return math.clamp(v, Tools.BRING_MIN, Tools.BRING_MAX)
end

-- A switch value: true / false, nil for anything else (refused).
function Tools.flag(v: any): boolean?
	if v == true or v == false then
		return v
	end
	return nil
end

-- A limb Kill may sever, or nil (none, or not a limb).
function Tools.cut(v: any): string?
	if typeof(v) == "string" and table.find(Tools.CUTS, v) then
		return v
	end
	return nil
end

-- A forced state's name, or nil.
function Tools.forced(v: any): string?
	if typeof(v) == "string" and Tools.FORCED[v] then
		return v
	end
	return nil
end

-- Root CFrame for a dummy brought `distance` studs in front of a player whose
-- root is at `from`, facing them. groundY: the ground under that spot (nil:
-- the player's own height is used); rootHeight: root centre above the feet.
function Tools.bringSpot(from: CFrame, distance: number, groundY: number?, rootHeight: number): CFrame
	local flat = from.LookVector * Vector3.new(1, 0, 1)
	if flat.Magnitude < 1e-3 then
		flat = from.UpVector * Vector3.new(1, 0, 1) -- looking straight up or down
	end
	if flat.Magnitude < 1e-3 then
		flat = Vector3.new(0, 0, -1)
	end
	local p = from.Position + flat.Unit * distance
	local y = if groundY and finite(groundY) then groundY + rootHeight else from.Position.Y
	local spot = Vector3.new(p.X, y, p.Z)
	return CFrame.lookAt(spot, Vector3.new(from.Position.X, y, from.Position.Z))
end

-- Why a dummy may not be moved, killed or reset (a duel or a battle drives
-- it), or nil. attrs: its BattleTeam and BotOpponent attributes; duel: the
-- bot AI's Status ({ running, a, b }) or nil when not known.
function Tools.busy(name: string, attrs: { [string]: any }, duel: any): string?
	if attrs.BattleTeam ~= nil then
		return "in a battle"
	end
	local opp = attrs.BotOpponent
	if typeof(opp) == "string" and opp ~= "" then
		return "in a duel"
	end
	if type(duel) == "table" and duel.running == true and (duel.a == name or duel.b == name) then
		return "in a duel"
	end
	return nil
end

-- Infinite stamina: tops the state up to full. Returns whether it changed.
function Tools.refill(s: any, now: number, P: any, Rules: any): boolean
	local max = P.Stamina.Max
	if Rules.staminaAt(s, now, P) >= max then
		return false
	end
	s.stamina = max
	s.staminaAt = now
	return true
end

-- No stamina left, regenerating after the usual delay (as a spend would).
function Tools.drain(s: any, now: number, P: any)
	s.stamina = 0
	s.staminaAt = now
	s.regenAt = now + P.Stamina.RegenDelay
end

-- Whether a waiting forced state belongs to this moment: Stun when an attack
-- is in its release (where a parry stops it), Flinch while one winds up
-- (where a hit interrupts it), Disarm at once.
function Tools.due(kind: string, s: any, now: number, P: any, Rules: any): boolean
	if not Tools.WAITS[kind] then
		return true
	end
	local k = Rules.kindOf(s.action, P)
	if not k or k == "Parry" or s.stopped then
		return false
	end
	local phase = Rules.phaseOf(s, now, P)
	return if kind == "Stun" then phase == "Release" else phase == "Windup"
end

-- Applies a forced state with the rules' own functions, as the real event
-- would: Stun as being parried (into recovery, ParriedStun lockout), Flinch
-- as a hit while winding up, Disarm as a parry with too little stamina.
-- Returns whether it was applied.
function Tools.force(kind: string, s: any, now: number, P: any, Rules: any): boolean
	if kind == "Stun" then
		local k = Rules.kindOf(s.action, P)
		if not k or k == "Parry" or s.stopped then
			return false
		end
		Rules.onStopped(s, now, P)
		return true
	elseif kind == "Flinch" then
		Rules.onHurt(s, now, P)
		Rules.onFlinched(s, now, P)
		return true
	elseif kind == "Disarm" then
		Rules.onDisarmed(s, now, P)
		return true
	end
	return false
end

-- Replaces the state's contents with a fresh one (idle, full stamina), in
-- place, so whoever holds the table sees the new state.
function Tools.renew(s: any, now: number, P: any, Rules: any)
	local fresh = Rules.new(now, P)
	table.clear(s)
	for k, v in fresh do
		s[k] = v
	end
end

-- The DebugArmed attribute's value for a fighter's pending forced states
-- (kind -> expiry): the waiting ones in name order, nil when none.
function Tools.armedText(ops: { [string]: number }?): string?
	if not ops then
		return nil
	end
	local list = {}
	for kind in ops do
		if Tools.WAITS[kind] then
			table.insert(list, kind)
		end
	end
	if #list == 0 then
		return nil
	end
	table.sort(list)
	return table.concat(list, ",")
end

return Tools
