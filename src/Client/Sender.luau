const Players = game:GetService("Players")
const LocalPlayer = Players.LocalPlayer

const Shared = script.Parent.Parent.Shared
const Holder = require(Shared.Holder)
const Types = require(Shared.Types)
const Entity = require(Shared.Entity)
const ClockUnwrap = require(Shared.ClockUnwrap)
const Ticker = require(Shared.Ticker)
const ServerReplicate = require(script.Parent.Parent.Server.Replicate)
const UnreliableEvent = Shared.Remotes.Replicate
const SafeReplicateEvent = Shared.Remotes.SafeReplicate

const ClientOwned = Holder._clientOwned
if not ClientOwned[LocalPlayer] then
	ClientOwned[LocalPlayer] = {}
end
const PlayerEntities = ClientOwned[LocalPlayer]

const FULL_BYTES = 4 * 3 + 2 * 3 + 3
const YAW_BYTES = 4 * 3 + 2 + 3
const MAX_BUFFER_SIZE = 900

const BUFFER = buffer.create(MAX_BUFFER_SIZE + 50)
local INDEX = 0

const TAU = math.pi * 2

const CHECK_RATE = 1 / 60
local nextCheck = 0

local clock = 0
local hasTeleport = false
local hasStop = false

const function MapRotation(radians: number): number
	return math.round((radians + math.pi) / (TAU / 65535))
end

const function FireEvent(entity: Types.Entity, eventName: string, ...: any)
	const events = entity._events
	if not events then
		return
	end
	const signal = events[eventName]
	if signal then
		signal:Fire(entity, ...)
	end
end

const function SerializeFull(b: buffer, cframe: CFrame, index: number)
	const x, y, z = cframe.X, cframe.Y, cframe.Z
	const rx, ry, rz = cframe:ToOrientation()

	buffer.writef32(b, index, x)
	index += 4
	buffer.writef32(b, index, y)
	index += 4
	buffer.writef32(b, index, z)
	index += 4
	buffer.writeu16(b, index, MapRotation(rx))
	index += 2
	buffer.writeu16(b, index, MapRotation(ry))
	index += 2
	buffer.writeu16(b, index, MapRotation(rz))
	index += 2

	return index
end

const function SerializeYaw(b: buffer, cframe: CFrame, index: number)
	const x, y, z = cframe.X, cframe.Y, cframe.Z
	const _, ry, _ = cframe:ToOrientation()

	buffer.writef32(b, index, x)
	index += 4
	buffer.writef32(b, index, y)
	index += 4
	buffer.writef32(b, index, z)
	index += 4
	buffer.writeu16(b, index, MapRotation(ry))
	index += 2

	return index
end

const function Flush()
	if INDEX == 0 then
		return
	end

	const copy = buffer.create(INDEX + 4)
	buffer.writeu32(copy, 0, ClockUnwrap.quantize(clock))
	buffer.copy(copy, 4, BUFFER, 0, INDEX)
	if hasTeleport or hasStop then
		SafeReplicateEvent:FireServer(copy)
	else
		UnreliableEvent:FireServer(copy)
	end

	INDEX = 0
end

const function WriteEntity(
	id: number,
	cf: CFrame,
	fullCFrame: boolean?,
	halfTicked: boolean?,
	teleport: boolean?,
	stop: boolean?
)
	const length = if fullCFrame then FULL_BYTES else YAW_BYTES

	if INDEX + length > MAX_BUFFER_SIZE then
		Flush()
	end

	buffer.writeu16(BUFFER, INDEX, id)
	INDEX += 2
	local packed = if fullCFrame then 1 else 0

	if halfTicked then
		packed += 2
	end

	if teleport then
		packed += 4
	end

	if stop then
		packed += 8
	end

	buffer.writeu8(BUFFER, INDEX, packed)
	INDEX += 1

	if fullCFrame then
		INDEX = SerializeFull(BUFFER, cf, INDEX)
	else
		INDEX = SerializeYaw(BUFFER, cf, INDEX)
	end
end

--//This is to catch an edge case where the primarypart hasn't been replicated
const function CheckLocker(entity: Types.Entity)
	if entity._cfLockFailed then
		if entity._lockedCFReplication and entity.isContextOwner and not entity._player then
			const part = Entity._GetPart(entity)
			if part then
				Entity._LockPartPhysicsReplication(part)
				entity._cfLockFailed = nil
			end
		else
			entity._cfLockFailed = nil
		end
	end
end

const function CheckEntity(entity: Types.Entity)
	if entity.destroyed or entity.paused then
		return
	end

	const config = entity.entityConfig
	local tickRate = config.TICK_RATE

	if entity.isHalfTicked then
		tickRate = tickRate * 2
	elseif entity.isHalfTicked == nil then
		return
	end

	const now = clock
	const nextSend = entity._nextSend or 0
	if now < nextSend - CHECK_RATE * 0.1 then
		return
	end

	local following = nextSend + tickRate
	if now >= following + tickRate then
		following = (now // tickRate + 1) * tickRate
	end
	entity._nextSend = following

	const lastTime = entity.lastReplicatedTime or 0
	const difference = now - lastTime
	const tickDt = now - (entity._lastCheck or lastTime)
	entity._lastCheck = now
	CheckLocker(entity)
	FireEvent(entity, "Ticked", tickDt)
	const primaryPart = Entity.GetPrimaryPart(entity)

	if entity.autoUpdatePosition and primaryPart then
		Entity._Push(entity, now, primaryPart.CFrame)
	end

	const currentCFrame = entity.latestCFrame
	const lastCFrame = entity.lastCheckedCFrame
	if currentCFrame and ServerReplicate.HasCFrameChanged(lastCFrame, currentCFrame) then
		entity.lastReplicatedTime = now
		const fullCFrame = config.FULL_ROTATION
		entity.lastCheckedCFrame = currentCFrame
		const teleport = entity._teleport ~= nil
		hasTeleport = hasTeleport or teleport
		WriteEntity(entity.id, currentCFrame, fullCFrame, entity.isHalfTicked, teleport)
		entity._teleport = nil
		const step = if lastCFrame then currentCFrame.Position - lastCFrame.Position else Vector3.zero
		const paused = (entity._idleTicks or 0) > 0
		Entity._RecordMove(entity, step, if paused then math.max(math.round(difference / tickRate), 2) else 1)
	elseif currentCFrame then
		const idleTicks = Ticker._GetElapsedTicks(difference, tickRate)
		const stopAfter = entity._stopAfter or 1
		if idleTicks >= stopAfter and (entity._idleTicks or 0) < stopAfter then
			hasStop = true
			WriteEntity(entity.id, currentCFrame, config.FULL_ROTATION, entity.isHalfTicked, false, true)
		end
		entity._idleTicks = idleTicks
	end
end

const function Update()
	clock = os.clock()

	-- limits updates to sixty times a second
	-- server only receives at sixty times a second anyways
	-- so it just prevents bandwidth from piling up
	-- especially supposing roblox sends both IP, UDP, and Ethernet headers
	-- for every remote call in the same frame (not just the remote overhead!)

	if not Ticker._ShouldTick(nextCheck, clock, CHECK_RATE) then
		return
	end
	
	const following = nextCheck + CHECK_RATE
	nextCheck = if clock >= following + CHECK_RATE then clock + CHECK_RATE else following

	for entity in PlayerEntities do
		if entity.destroyed then
			PlayerEntities[entity] = nil
			continue
		end

		CheckEntity(entity)
	end

	Flush()
	hasTeleport = false
	hasStop = false
end

const function GetClock(): number
	return math.floor(clock * ClockUnwrap.SCALE) / ClockUnwrap.SCALE
end

return {
	Update = Update,
	GetClock = GetClock,
}
