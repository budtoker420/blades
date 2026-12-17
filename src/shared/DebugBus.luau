--!strict
-- Hooks between the combat scripts and the debug menu (BladesDebug on the
-- client, BladesDebugServer on the server). Every hook is the same no-op
-- until a debug script replaces it, which it does only while an overlay that
-- needs the data is switched on, so a call costs one empty function call.
--
-- Client hooks (called by BladesClient):
--   sweep(sweep, swordCFrame, results, action, t)  just before each Sweep.step
--   hitSent(seq, target, result)                    after a Hit claim is sent
--   localState(swing, rules, phase, progress)       once per frame
-- Server hooks (called by BladesServer):
--   serverHit(player, seq, target, partName)        a Hit claim arrives
--   serverReject(player, reason)                    a claim is rejected
--   dummyAction(dummy) -> string?                   forces a dummy's next attack
--   hitDamage(attacker, target, damage) -> number?  a blow's damage, before it
--                                                   is dealt; a number replaces
--                                                   it (god mode: 0), nil keeps it
--   fighterTick(model, rules, t, P)                 every Heartbeat, for each
--                                                   standing fighter, after its
--                                                   Rules.tick and before it is
--                                                   published; may change the
--                                                   rules state in place
--                                                   (infinite stamina, forced
--                                                   states)
--   botManip(model, record)                         once per swing a bot
--                                                   dragged or accelerated, as
--                                                   its release ends, it is
--                                                   stopped, or its attack
--                                                   changes: what it planned
--                                                   (record: kind "Accel" /
--                                                   "Drag", action, turnYaw,
--                                                   turnPitch, peak,
--                                                   atRelease?, backAt?,
--                                                   expected?, distStart?,
--                                                   distEnd?; see
--                                                   DebugManip.planText)
-- BladesDebugServer installs hitDamage only while some fighter has god mode,
-- fighterTick only while some fighter has infinite stamina or a forced
-- state waiting, and botManip only while someone's combat log records.

type Hook = (...any) -> ...any

local function noop(...: any): ...any
	return nil
end

local DebugBus: { [string]: Hook } = {
	noop = noop,
	sweep = noop,
	hitSent = noop,
	localState = noop,
	serverHit = noop,
	serverReject = noop,
	dummyAction = noop,
	hitDamage = noop,
	fighterTick = noop,
	botManip = noop,
}

return DebugBus
