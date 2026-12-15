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
}

return DebugBus
