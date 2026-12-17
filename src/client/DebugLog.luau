--!nonstrict
-- The debug menu's combat log, pure part (StarterPlayerScripts.DebugLog): a
-- capped buffer of lines (the oldest go first) and the text of each kind of
-- line. The host (BladesDebug) feeds it from the Feedback remote, the
-- server's hit reports and the local player's swing, and draws it. Tested in
-- tests/DebugLog.luau.
--   local log = DebugLog.new(cap?)           cap defaults to 300
--   log:start(now)                           empties it; stamps count from now
--   log:push(now, text, mine, tag?) -> entry { id, t, text, mine, tag }
--   log:visible(mineOnly) -> { entry }       oldest first
--   DebugLog.stamp(entry) -> "   12.34"       seconds since start
--   DebugLog.feedback(me, kind, ...) -> (text, mine)
--   DebugLog.report(me, r) -> (text, mine)
--   log:swing(swing, phase) -> text?         the local swing started or changed phase
--   DebugLog.describe(...) -> string         values as short text
-- log.version changes on every push or clear, so a view redraws only then.

local DebugLog = {}
DebugLog.__index = DebugLog

DebugLog.CAP = 300

function DebugLog.new(cap: number?)
	return setmetatable({
		cap = cap or DebugLog.CAP,
		entries = {},
		nextId = 1,
		t0 = 0,
		version = 0,
		lastKey = "",
		lastPhase = nil,
	}, DebugLog)
end

function DebugLog:start(now: number)
	table.clear(self.entries)
	self.t0 = now
	self.lastKey, self.lastPhase = "", nil
	self.version += 1
end

function DebugLog:push(now: number, text: string, mine: boolean, tag: string?)
	local e = { id = self.nextId, t = now - self.t0, text = text, mine = mine == true, tag = tag }
	self.nextId += 1
	local list = self.entries
	table.insert(list, e)
	local over = #list - self.cap
	if over > 0 then
		table.move(list, over + 1, #list, 1)
		for i = #list - over + 1, #list do
			list[i] = nil
		end
	end
	self.version += 1
	return e
end

function DebugLog:visible(mineOnly: boolean): { any }
	if not mineOnly then
		return self.entries
	end
	local out = {}
	for _, e in self.entries do
		if e.mine then
			table.insert(out, e)
		end
	end
	return out
end

function DebugLog.stamp(e): string
	return string.format("%8.2f", e.t)
end

local function short(v: any): string
	local t = typeof(v)
	if t == "Instance" then
		return v.Name
	elseif t == "number" then
		if v == math.floor(v) and math.abs(v) < 1e9 then
			return tostring(v)
		end
		return string.format("%.3f", v)
	elseif t == "Vector3" then
		return string.format("(%.1f,%.1f,%.1f)", v.X, v.Y, v.Z)
	elseif t == "table" then
		local n = 0
		for _ in v do
			n += 1
		end
		return "{" .. n .. "}"
	elseif t == "nil" then
		return "-"
	end
	return tostring(v)
end

function DebugLog.describe(...): string
	local parts = {}
	for i = 1, select("#", ...) do
		table.insert(parts, short((select(i, ...))))
	end
	return table.concat(parts, " ")
end

-- (kind, attacker, target, damage, position, extra...) about anyone's hit,
-- or (kind, details...) sent to this player alone (Rejected, Denied)
function DebugLog.feedback(me: Instance?, kind: any, a: any, b: any, c: any, d: any, ...): (string, boolean)
	local head = string.format("%-9s", string.upper(tostring(kind)))
	if typeof(a) == "Instance" then
		local text = head .. " " .. a.Name .. " > " .. short(b)
		if type(c) == "number" and c ~= 0 then
			text ..= "  -" .. short(c)
		end
		if select("#", ...) > 0 then
			text ..= "  " .. DebugLog.describe(...)
		end
		local mine = me ~= nil and (a == me or b == me)
		return text, mine
	end
	local rest = { a, b, c, d, ... }
	local n = select("#", ...) + 4
	while n > 0 and rest[n] == nil do
		n -= 1
	end
	return head .. (if n > 0 then " " .. DebugLog.describe(table.unpack(rest, 1, n)) else ""), true
end

-- one server validation report (BladesDebugServer)
function DebugLog.report(me: Instance?, r: any): (string, boolean)
	if type(r) ~= "table" then
		return "REPORT    ?", false
	end
	local text = string.format("REPORT    %s %s > %s %s", string.upper(tostring(r.result or "?")), short(r.attacker), short(r.target), tostring(r.partName or "-"))
	if r.result == "Rejected" and r.reason ~= nil then
		text ..= "  (" .. tostring(r.reason) .. ")"
	end
	if type(r.elapsed) == "number" then
		text ..= string.format("  %s %s %d ms", tostring(r.action), tostring(r.phase), math.floor(r.elapsed * 1000 + 0.5))
	end
	return text, me ~= nil and r.attacker == me
end

-- The local player's swing as BladesClient reports it each frame: a line when
-- a new action starts and each time its phase changes, nil otherwise.
function DebugLog:swing(swing: any, phase: any): string?
	local key = if type(swing) == "table" then tostring(swing.seq) .. ":" .. tostring(swing.action) else ""
	local ph = if type(phase) == "string" then phase else nil
	if key ~= self.lastKey then
		self.lastKey, self.lastPhase = key, ph
		if key == "" then
			return nil
		end
		return string.format("YOU       %s #%s  %s", tostring(swing.action), tostring(swing.seq), tostring(ph or "-"))
	end
	if key ~= "" and ph ~= self.lastPhase then
		self.lastPhase = ph
		return string.format("YOU       %s  > %s", tostring(swing.action), tostring(ph or "-"))
	end
	return nil
end

return DebugLog
