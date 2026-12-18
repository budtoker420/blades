--!nonstrict
-- The debug menu's drag / accel measure, pure part
-- (StarterPlayerScripts.DebugManip). A blade is carried by the view: turn
-- into a swing and it arrives early (an accel), turn away and it arrives
-- late (a drag). For any fighter, player or bot, this measures both halves
-- of that for the combat log (BladesDebug feeds it and writes the line):
--   when   how far into its release the swing made contact, against where a
--          plain swing's blade arrives: the shift in ms, negative = early.
--          Within Manip.Plain of it the swing is "plain", before it an
--          ACCEL, after it a DRAG (a thrust has nothing to turn into:
--          "early" / "late").
--   turn   how far the fighter turned since the swing began, in degrees
--          along the way its blade travels (+ = with the blade, - = against
--          it): the furthest it got (peak) and where it was at contact.
-- The plain arrival is where an unturned blade first reaches the target from
-- where the two stood at contact (Manip.plainShare, the swing's own geometry):
-- a thrust reaches a near target early in its release and a far one late.
-- When that cannot be told, the bots' fighting-distance share
-- (BotBrain.hitEta) stands in. Tested in tests/DebugManip.luau.
-- A parried swing is cut short by the server: its start is rewritten so that
-- it stands at the end of its release. That reads as a new swing of the same
-- action, born the moment the old one made contact, so the tracker keeps the
-- swing before and tracker:contact() hands that one back (Manip.Rewrite).
--   local tracker = Manip.new()
--   tracker:sample(key, swingId, action, yawDeg, pitchDeg, now)   every frame of an attack
--   tracker:contact(key, now) -> { id, action, turn }?   the swing that just made contact
--   tracker:turn(key, swingId?) -> { peak, now, yaw, pitch }?  (peak / now nil for a thrust)
--   Manip.releaseShare(phase, progress, cfg) -> number?       0 = release opens, 1 = it closes
--   Manip.plainShare(action, weapon, distance, rise?) -> number?  where a plain blade first reaches
--   Manip.measure(action, share, release, plainAt, turn?) -> measure
--   Manip.text(name, measure) -> string
--   Manip.planText(name, record) -> string   the BOTPLAN line: what a bot
--     planned for a swing it dragged or accelerated (DebugBus.botManip's
--     record, forwarded by BladesDebugServer)

local Blades = game:GetService("ReplicatedStorage"):WaitForChild("Blades")
local SwingMath = require(Blades:WaitForChild("SwingMath"))
local Weapons = require(Blades:WaitForChild("Weapons"))

local Manip = {}
Manip.__index = Manip

Manip.Plain = 0.035 -- seconds either side of the plain arrival that still count as plain
Manip.Rewrite = 0.3 -- seconds: a "new" swing of the same action this young at contact is the old one, stopped

-- which way each strike's blade travels: { yaw, pitch }, +yaw = to the
-- fighter's left, +pitch = up (BotBrain's own table, which it keeps private)
Manip.TRAVEL = { Right = { 1, 0 }, Left = { -1, 0 }, Overhead = { 0, -1 }, Under = { 0, 1 } }

function Manip.new()
	return setmetatable({ swings = setmetatable({}, { __mode = "k" }) }, Manip)
end

-- One frame of a fighter's attack. key: the fighter (anything; held weakly);
-- swingId: what tells its swings apart (the server's BladeStart); yawDeg:
-- its heading, +left; pitchDeg: its look pitch, +up; now: a clock, seconds.
function Manip:sample(key: any, swingId: any, action: string, yawDeg: number, pitchDeg: number, now: number?)
	local at = now or 0
	local s = self.swings[key]
	if not s or s.id ~= swingId or s.action ~= action then
		local before = s
		if before then
			before.before = nil -- one swing back is enough
		end
		s = { id = swingId, action = action, born = at, last = at, before = before, lastYaw = yawDeg, pitch0 = pitchDeg, yaw = 0, pitch = 0, peak = 0, now = 0 }
		self.swings[key] = s
		return
	end
	s.last = at
	-- the heading may pass through +-180
	s.yaw += (yawDeg - s.lastYaw + 180) % 360 - 180
	s.lastYaw = yawDeg
	s.pitch = pitchDeg - s.pitch0
	local travel = Manip.TRAVEL[action]
	if travel then
		s.now = travel[1] * s.yaw + travel[2] * s.pitch
		if math.abs(s.now) > math.abs(s.peak) then
			s.peak = s.now
		end
	end
end

local function turnOf(s)
	local strike = Manip.TRAVEL[s.action] ~= nil
	return { peak = if strike then s.peak else nil, now = if strike then s.now else nil, yaw = s.yaw, pitch = s.pitch }
end

-- The turn of the fighter's current swing (of swing swingId, when given).
function Manip:turn(key: any, swingId: any?)
	local s = self.swings[key]
	if not s or (swingId ~= nil and s.id ~= swingId) then
		return nil
	end
	return turnOf(s)
end

-- The swing of the fighter that made contact at `now`: its id (the start it
-- was sampled with), action and turn. The current one, unless that is a
-- swing of the same action born within Manip.Rewrite of now right as the one
-- before it was last seen: then the one before, stopped by a parry.
function Manip:contact(key: any, now: number)
	local s = self.swings[key]
	if not s then
		return nil
	end
	local b = s.before
	if b and b.action == s.action and now - s.born <= Manip.Rewrite and s.born - b.last <= Manip.Rewrite then
		s = b
	end
	return { id = s.id, action = s.action, turn = turnOf(s) }
end

function Manip:forget(key: any)
	self.swings[key] = nil
end

-- How far through its release a swing is, from SwingMath.poseAt's phase and
-- progress: below 0 still in windup, above 1 in recovery; nil when idle.
-- cfg: the action's timings (P.Actions[action]).
function Manip.releaseShare(phase: any, progress: any, cfg: any): number?
	if type(progress) ~= "number" or type(cfg) ~= "table" or not (cfg.release > 0) then
		return nil
	end
	if phase == "Release" then
		return progress
	elseif phase == "Windup" then
		return (progress - 1) * cfg.windup / cfg.release
	elseif phase == "Recovery" then
		return 1 + progress * cfg.recovery / cfg.release
	end
	return nil
end

-- The target as the bots' swing tests stand it (tests/BotBrain.luau, "Swing
-- geometry"): an R6 fighter at rest, boxes for torso, head, arms and legs in
-- its root's frame (centre, half size).
Manip.BODY = {
	{ Vector3.new(0, 0, 0), Vector3.new(1, 1, 0.5) }, -- torso
	{ Vector3.new(0, 1.5, 0), Vector3.new(1, 0.5, 0.5) }, -- head
	{ Vector3.new(-1.5, 0, 0), Vector3.new(0.5, 1, 0.5) }, -- arms
	{ Vector3.new(1.5, 0, 0), Vector3.new(0.5, 1, 0.5) },
	{ Vector3.new(-0.5, -2, 0), Vector3.new(0.5, 1, 0.5) }, -- legs
	{ Vector3.new(0.5, -2, 0), Vector3.new(0.5, 1, 0.5) },
}
Manip.Coarse = 0.004 -- seconds between tries, then refined to the millisecond

-- whether segment a..b crosses the box (slabs)
local function crosses(a: Vector3, b: Vector3, centre: Vector3, half: Vector3): boolean
	local t0, t1 = 0, 1
	local d = b - a
	for _, axis in { "X", "Y", "Z" } do
		local lo, hi = (centre :: any)[axis] - (half :: any)[axis], (centre :: any)[axis] + (half :: any)[axis]
		local o, v = (a :: any)[axis], (d :: any)[axis]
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

-- Share of its release (0..1) at which a plain swing's blade first reaches a
-- target: the swinger at the origin looking level straight at it, never
-- turning, the target's root `distance` studs away on the flat and `rise`
-- studs above the swinger's (default 0). The blade is the hitting line, base
-- to tip and edge off the axis, as Sweep casts it. nil when it never reaches
-- in the release (out of reach) or the action is unknown. Some hundred poses:
-- once per contact, not per frame.
function Manip.plainShare(action: string, weapon: string?, distance: number, rise: number?): number?
	if type(action) ~= "string" or type(distance) ~= "number" or distance ~= distance then
		return nil
	end
	local cfg = Weapons.params(weapon).Actions[action]
	if type(cfg) ~= "table" or not (cfg.release > 0) then
		return nil
	end
	local g = Weapons.geometry(weapon)
	local eye = SwingMath.eyeFromRoot(CFrame.identity, 0)
	local root = Vector3.new(0, rise or 0, -distance)
	local function touches(into: number): boolean
		local pose = eye * SwingMath.poseAt(action, cfg.windup + into, weapon)
		local a, b = pose * Vector3.new(0, g.edge, -g.base), pose * Vector3.new(0, g.edge, -g.tip)
		for _, box in Manip.BODY do
			if crosses(a, b, root + box[1], box[2]) then
				return true
			end
		end
		return false
	end
	local step = Manip.Coarse
	local into = 0
	while into < cfg.release do
		if touches(into) then
			-- back to the first millisecond it touches
			local first = into
			for k = 1, math.floor(step * 1000 + 0.5) - 1 do
				local t = into - k / 1000
				if t < 0 or not touches(t) then
					break
				end
				first = t
			end
			return first / cfg.release
		end
		into += step
	end
	return nil
end

-- share: Manip.releaseShare at contact; release: the release's length, s;
-- plainAt: seconds into the release a plain swing arrives (Manip.plainShare
-- times the release, else BotBrain.hitEta(action, 0, P)); turn:
-- tracker:turn(...) or nil.
function Manip.measure(action: string, share: number, release: number, plainAt: number, turn: any?)
	local shift = share * release - plainAt
	local strike = Manip.TRAVEL[action] ~= nil
	local label
	if math.abs(shift) <= Manip.Plain then
		label = "plain"
	elseif shift < 0 then
		label = if strike then "ACCEL" else "early"
	else
		label = if strike then "DRAG" else "late"
	end
	return {
		action = action,
		label = label,
		shift = shift, -- seconds; negative = early
		share = share,
		plain = if release > 0 then plainAt / release else 0,
		turn = turn,
	}
end

local function deg(v: number): string
	return string.format("%+d", math.floor(v + 0.5))
end

-- "SWING     Dummy2 Right  DRAG +112 ms  (76% of release, plain 57%)  turn peak -38 now +4"
function Manip.text(name: string, m: any): string
	local text = string.format(
		"SWING     %s %s  %s %+d ms  (%d%% of release, plain %d%%)",
		name,
		m.action,
		m.label,
		math.floor(m.shift * 1000 + 0.5),
		math.floor(m.share * 100 + 0.5),
		math.floor(m.plain * 100 + 0.5)
	)
	local turn = m.turn
	if turn and turn.peak then
		text ..= string.format("  turn peak %s now %s", deg(turn.peak), deg(turn.now))
	elseif turn then
		text ..= string.format("  turn yaw %s pitch %s", deg(turn.yaw), deg(turn.pitch))
	end
	return text
end

local function pct(v: any): string
	return if type(v) == "number" and v == v then string.format("%d%%", math.floor(v * 100 + 0.5)) else "?"
end

local function studs(v: any): string
	return if type(v) == "number" and v == v then string.format("%.1f", v) else "?"
end

-- a real, finite number (the record comes over the network: NaN, inf or a
-- string must not reach string.format's %d)
local function finite(v: any): boolean
	return type(v) == "number" and v == v and math.abs(v) < math.huge
end

local function signed(v: any): string
	return if finite(v) then deg(v) else "?"
end

local function limit(v: any): string
	return if finite(v) then tostring(math.floor(math.abs(v) + 0.5)) else "?"
end

-- What a bot planned for a swing it dragged or accelerated, from the record
-- BladesServer hands DebugBus.botManip (degrees along the blade's travel,
-- + = with it; shares of the release):
-- "BOTPLAN   Dummy2 Right  DRAG  turn<=60/30  goal yaw -60 pitch +15  peak -58  release -41  back at 62%  expected 81%  dist 3.9 -> 4.3"
--   turn<=     the most its level may turn, main axis first: yaw then pitch
--              for a side strike, pitch then yaw for an overhead / under
--              (just the main one when the record has no other); both,
--              named, for anything else
--   goal       a drag's 2D goal, committed early in the swing: degrees off
--              facing the target (+yaw = to the bot's left, +pitch = up);
--              left out when there is none (an accel, or none picked)
--   peak       the furthest it got; release: where it was as the release
--              began ("no release": stopped in windup)
--   back at    a drag only: when it began sweeping back ("back in windup
--              -12%": that far before the release opened; "never back")
--   expected   where its controller last expected contact ("expected miss")
--   dist       base distance at release start -> at the end
function Manip.planText(name: string, r: any): string
	r = if type(r) == "table" then r else {}
	local action = tostring(r.action or "?")
	local drag = r.kind == "Drag"
	local label = if drag then "DRAG" elseif r.kind == "Accel" then "ACCEL" else string.upper(tostring(r.kind or "?"))
	local travel = Manip.TRAVEL[action]
	local turn
	if travel then
		local main, other = r.turnYaw, r.turnPitch
		if travel[1] == 0 then
			main, other = r.turnPitch, r.turnYaw
		end
		turn = "turn<=" .. limit(main)
		if main ~= nil and other ~= nil then
			turn ..= "/" .. limit(other)
		end
	else
		turn = "turn yaw<=" .. limit(r.turnYaw) .. " pitch<=" .. limit(r.turnPitch)
	end
	local parts = {
		string.format("BOTPLAN   %s %s  %s", tostring(name), action, label),
		turn,
	}
	if type(r.goalYaw) == "number" and type(r.goalPitch) == "number" then
		table.insert(parts, string.format("goal yaw %s pitch %s", signed(r.goalYaw), signed(r.goalPitch)))
	end
	table.insert(parts, "peak " .. signed(r.peak))
	table.insert(parts, if r.atRelease == nil then "no release" else "release " .. signed(r.atRelease))
	if drag then
		local back = r.backAt
		if back == nil then
			table.insert(parts, "never back")
		elseif type(back) == "number" and back < 0 then
			table.insert(parts, "back in windup " .. pct(back))
		else
			table.insert(parts, "back at " .. pct(back))
		end
	end
	table.insert(parts, if r.expected == nil then "expected miss" else "expected " .. pct(r.expected))
	if r.distStart ~= nil or r.distEnd ~= nil then
		table.insert(parts, string.format("dist %s -> %s", studs(r.distStart), studs(r.distEnd)))
	end
	return table.concat(parts, "  ")
end

return Manip
