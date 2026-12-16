--!strict
-- How a team of battle bots fights together (Config.Battle.Tactics). Each bot
-- still fights its own foe with the duel bot's mind; this decides where it
-- stands and how bold it is, every frame, from a snapshot of the field:
--   the line     at the start each team walks up as one line, at the pace of
--                its slowest, and a bot breaks off only when the enemy is close
--   slots        several bots on one enemy spread round it at different angles
--                instead of queueing behind each other; past MaxPerTarget the
--                next waits a step back as a reserve
--   flanks       an enemy at its side or back (not the one it fights) is
--                stepped away from, so it keeps its enemies in front
--   odds         outnumbered where it stands, it gives ground toward its
--                teammates, stands further off and attacks less; with the
--                numbers it presses
--   room         teammates keep apart, so they neither clump nor block
-- Pure: positions in, orders (Tac) out. BladesServer builds the snapshot and
-- carries the orders out (fightStep).

local BotBrain = require(script.Parent.BotBrain)

local BattleTactics = {}

local FLAT = Vector3.new(1, 0, 1)

export type Fighter = {
	key: any, -- identifies it (the server passes the Model)
	team: string,
	pos: Vector3, -- root position
	bot: boolean, -- planned for only when a bot; players are counted as allies / enemies
	target: any?, -- bots: key of the fighter it fights (nil: none)
	mode: string?, -- bots: "Advance" (walking up in its team's line) or "Engage"
	slot: number?, -- bots: its place in its team's line, 1..size
}
export type Line = { start: Vector3, facing: Vector3, size: number } -- facing: flat unit vector toward the enemy
export type Snapshot = {
	fighters: { Fighter },
	lines: { [string]: Line }, -- by team
	fronts: { [string]: number }, -- studs each team's line has advanced from its start
	walk: number, -- walk speed, studs/s
}
export type Tac = {
	mode: string, -- "Advance" or "Engage"
	goal: Vector3?, -- Advance: where to walk to (its place in the line, moved up by the front)
	push: Vector3, -- extra flat velocity, studs/s (spacing + flank + retreat), at most walk
	rangeAdd: number, -- studs added to its fighting distance
	circle: number?, -- circling speed toward its surround slot (BotBrain.steer's sign); nil: its own drift
	hold: boolean, -- throws no attacks of its own (in the line, or a reserve)
	gapScale: number, -- multiplies the idle gap between its attacks
	odds: number, -- BotBrain.localOdds where it stands
	reserve: boolean, -- too many on its target already: waits a step back
	slotDeg: number?, -- its slot bearing, when it has one
	mates: { Vector3 }, -- teammates already closer than Spacing: never walked into (keepRoom)
}

-- Studs `pos` stands ahead of the line's start, along its facing.
function BattleTactics.progress(line: Line, pos: Vector3): number
	return ((pos - line.start) * FLAT):Dot(line.facing * FLAT)
end

-- Moves each team's front on while it has bots still walking up in line.
function BattleTactics.advance(snap: Snapshot, dt: number, T: any)
	for team, line in snap.lines do
		local progress = {}
		for _, f in snap.fighters do
			if f.bot and f.team == team and f.mode == "Advance" then
				table.insert(progress, BattleTactics.progress(line, f.pos))
			end
		end
		if #progress > 0 then
			snap.fronts[team] = BotBrain.advanceFront(snap.fronts[team] or 0, progress, dt, T.AdvanceSpeed * snap.walk, T.LineSlack)
		end
	end
end

-- Its place in the line once the line has come `front` studs.
function BattleTactics.lineGoal(line: Line, slot: number, front: number, spacing: number): Vector3
	local spots = BotBrain.lineSpots(line.start + line.facing * front, line.facing, line.size, spacing)
	if #spots == 0 then
		return line.start + line.facing * front
	end
	return spots[math.clamp(math.floor(slot), 1, #spots)]
end

local function flatDist(a: Vector3, b: Vector3): number
	return ((a - b) * FLAT).Magnitude
end

-- Whether a bot walking up in line breaks off to fight: an enemy is close, or
-- a teammate nearby is already fighting and an enemy is not far.
function BattleTactics.engages(f: Fighter, snap: Snapshot, T: any): boolean
	local near, mateIn = math.huge, false
	for _, o in snap.fighters do
		if o.key == f.key then
			continue
		end
		local d = flatDist(o.pos, f.pos)
		if o.team ~= f.team then
			near = math.min(near, d)
		elseif d <= T.EngageRange and (not o.bot or o.mode == "Engage") then
			mateIn = true
		end
	end
	return near <= T.EngageRange or (mateIn and near <= T.EngageRange * 1.6)
end

-- `vel` without what of it heads into a teammate already closer than Spacing
-- (`mates`): it slides past them instead of walking into them. Whatever else
-- moves the bot (its own foe, its slot, a flank) gives way to its teammates.
function BattleTactics.keepRoom(vel: Vector3, pos: Vector3, mates: { Vector3 }): Vector3
	for _, m in mates do
		local off = (m - pos) * FLAT
		if off.Magnitude > 1e-3 then
			local dir = off.Unit
			local into = vel:Dot(dir)
			if into > 0 then
				vel -= dir * into
			end
		end
	end
	return vel
end

local function capped(v: Vector3, limit: number): Vector3
	if v.Magnitude > limit then
		return if limit > 1e-6 then v.Unit * limit else Vector3.zero
	end
	return v
end

-- Orders for every bot in the snapshot (none for players).
function BattleTactics.plan(snap: Snapshot, T: any, spacing: number): { [any]: Tac }
	local walk = snap.walk
	local byKey: { [any]: Fighter } = {}
	for _, f in snap.fighters do
		byKey[f.key] = f
	end

	-- who fights whom: the engaged bots on each enemy share it out in slots
	local on: { [any]: { Fighter } } = {}
	for _, f in snap.fighters do
		local target = f.bot and f.mode == "Engage" and f.target ~= nil and byKey[f.target] or nil
		if target and target.team ~= f.team then
			local list = on[target.key]
			if not list then
				list = {}
				on[target.key] = list
			end
			table.insert(list, f)
		end
	end
	local slotOf: { [any]: number? } = {}
	local refOf: { [any]: Vector3 } = {}
	local slottedOn: { [any]: number } = {}
	for key, list in on do
		local target = byKey[key]
		local sum = Vector3.zero
		local positions = {}
		for _, f in list do
			sum += f.pos
			table.insert(positions, f.pos)
		end
		local ref = (sum / #list - target.pos) * FLAT
		if ref.Magnitude < 1e-3 then
			ref = (list[1].pos - target.pos) * FLAT
		end
		ref = if ref.Magnitude > 1e-3 then ref.Unit else Vector3.new(0, 0, -1)
		refOf[key] = ref
		local slots = BotBrain.assignSlots(target.pos, ref, positions, T.SlotSpread, T.MaxPerTarget)
		local n = 0
		for i, f in list do
			slotOf[f.key] = slots[i]
			if slots[i] ~= nil then
				n += 1
			end
		end
		slottedOn[key] = n
	end

	local tacs: { [any]: Tac } = {}
	for _, f in snap.fighters do
		if not f.bot then
			continue
		end
		local allies, enemies = {}, {}
		for _, o in snap.fighters do
			if o.key ~= f.key then
				table.insert(if o.team == f.team then allies else enemies, o.pos)
			end
		end
		local push = BotBrain.spacingPush(f.pos, allies, T.Spacing, T.SpacingPush * walk)
		local mates = {}
		for _, a in allies do
			if flatDist(a, f.pos) < T.Spacing then
				table.insert(mates, a)
			end
		end
		local odds = BotBrain.localOdds(f.pos, allies, enemies, T.OddsRadius)
		local line = snap.lines[f.team]
		if f.mode ~= "Engage" and line then
			tacs[f.key] = {
				mode = "Advance",
				goal = BattleTactics.lineGoal(line, f.slot or 1, snap.fronts[f.team] or 0, spacing),
				push = capped(push, walk),
				mates = mates,
				rangeAdd = 0,
				circle = nil,
				hold = true,
				gapScale = 1,
				odds = odds,
				reserve = false,
				slotDeg = nil,
			}
			continue
		end
		local tac: Tac = {
			mode = "Engage",
			goal = nil,
			push = push,
			mates = mates,
			rangeAdd = 0,
			circle = nil,
			hold = false,
			gapScale = 1,
			odds = odds,
			reserve = false,
			slotDeg = nil,
		}
		local target = if f.target ~= nil then byKey[f.target] else nil
		if target and target.team ~= f.team and on[target.key] then
			local deg = slotOf[f.key]
			if deg == nil then
				tac.reserve, tac.hold = true, true
				tac.rangeAdd += T.ReserveGap
			else
				tac.slotDeg = deg
				if (slottedOn[target.key] or 0) >= 2 then
					tac.circle = BotBrain.slotCircle(f.pos, target.pos, refOf[target.key], deg, T.SlotGain, T.SlotSpeed * walk)
				end
			end
			local others = {}
			for _, o in snap.fighters do
				if o.team ~= f.team and o.key ~= target.key then
					table.insert(others, o.pos)
				end
			end
			tac.push += BotBrain.flankPush(f.pos, target.pos, others, T.FrontArc, T.FlankRadius, T.FlankPush * walk)
		end
		if odds < 0 then
			-- fall back toward the teammates it is not already with (pulled into
			-- those beside it, it would crowd them closer than Spacing)
			local apart = {}
			for _, a in allies do
				if flatDist(a, f.pos) > T.Spacing then
					table.insert(apart, a)
				end
			end
			tac.push += BotBrain.retreatPush(f.pos, apart, T.RetreatPush * walk)
			tac.rangeAdd += T.OutnumberedRange
			tac.gapScale = T.HoldGap
		elseif odds > 0 then
			tac.gapScale = T.PressGap
		end
		tac.push = capped(BattleTactics.keepRoom(tac.push, f.pos, mates), walk)
		tacs[f.key] = tac
	end
	return tacs
end

return BattleTactics
