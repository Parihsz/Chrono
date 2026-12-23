--!native
const RunService = game:GetService("RunService")
const Players = game:GetService("Players")
const Receiver = {}

const Shared = script.Parent.Parent.Shared
const Types = require(Shared.Types)

type MiddleMan = {
	priority: number,
	func: (player: Player, entity: Types.Entity, cframe: CFrame, arriveTime: number) -> Verdict,
}
const MiddleMans: { [string]: MiddleMan } = {}
local SortedMiddleMans: { MiddleMan } = {}
const Ticker = require(Shared.Ticker)
const InterpolationMath = require(Shared.InterpolationMath)
const Warn = require(Shared.Warn)
const ServerClock = require(script.Parent.ServerClock)
const Sender = require(script.Parent.Sender)
const Holder = require(Shared.Holder)
const Entity = require(Shared.Entity)
const Config = require(Shared.Config)
const ClockUnwrap = require(Shared.ClockUnwrap)
const Stats = require(Shared.Stats).SERVER
const Signals = require(Shared.Events)._Signals

const ClientClockWrap: ClockUnwrap.Store = {}
local BASE_MAX_TOTAL_BYTES_PER_FRAME_PER_PLAYER = 300

Config._WaitForLock(function()
	BASE_MAX_TOTAL_BYTES_PER_FRAME_PER_PLAYER = Config._GetConfig("MAX_TOTAL_BYTES_PER_FRAME_PER_PLAYER")
end)

local BytesReceived = 0

const UnreliableEvent = Shared.Remotes.Replicate
const SafeReplicateEvent = Shared.Remotes.SafeReplicate

const FULL_BYTES = 4 * 3 + 2 * 3
const YAW_BYTES = 4 * 3 + 2
const BASE_TELEPORT_TIME_THRESHOLD = 0.5

-- true blocks the packet, a Vector3 relays that position instead of the claimed one
type Verdict = boolean | Vector3

const function FireMiddleMans(player: Player, entity: Types.Entity, cframe: CFrame, arriveTime: number): Verdict
	if #SortedMiddleMans == 0 then
		return false
	end
	debug.profilebegin("FireMiddleMans")
	for _, mmData in SortedMiddleMans do
		const verdict = mmData.func(player, entity, cframe, arriveTime)
		if verdict then
			debug.profileend()
			return verdict
		end
	end
	debug.profileend()
	return false
end
const function UnmapRotation(x: number): number
	return (x / 65535) * (2 * math.pi) - math.pi
end
const function DeserializeFull(b: buffer, index: number): CFrame
	const x = buffer.readf32(b, index)
	index += 4
	const y = buffer.readf32(b, index)
	index += 4
	const z = buffer.readf32(b, index)
	index += 4
	const rx = UnmapRotation(buffer.readu16(b, index))
	index += 2
	const ry = UnmapRotation(buffer.readu16(b, index))
	index += 2
	const rz = UnmapRotation(buffer.readu16(b, index))
	index += 2
	return CFrame.new(x, y, z) * CFrame.fromOrientation(rx, ry, rz)
end

const function DeserializeYaw(b: buffer, index: number): CFrame
	const x = buffer.readf32(b, index)
	index += 4
	const y = buffer.readf32(b, index)
	index += 4
	const z = buffer.readf32(b, index)
	index += 4
	const ry = UnmapRotation(buffer.readu16(b, index))
	index += 2
	return CFrame.new(x, y, z) * CFrame.fromOrientation(0, ry, 0)
end

const function DeserializeEntityPacket(b: buffer, index: number): (number, CFrame, number, boolean, boolean)
	const id = buffer.readu16(b, index)
	index += 2
	const packed = buffer.readu8(b, index)
	index += 1
	const isFull = bit32.band(packed, 1) == 1
	const isTeleport = bit32.band(packed, 4) == 4
	const isStop = bit32.band(packed, 8) == 8

	local cframe: CFrame
	if isFull then
		cframe = DeserializeFull(b, index)
		index += FULL_BYTES
	else
		cframe = DeserializeYaw(b, index)
		index += YAW_BYTES
	end

	return id, cframe, index, isTeleport, isStop
end

const MaxThroughput: { [Player]: number } = {}

const function CalculateMaxThroughputForPlayer(player: Player): number
	const cached = MaxThroughput[player]
	if cached then
		return cached
	end
	local numberOfEntities = 0
	for _ in (Holder._clientOwned[player] or {}) :: any do
		numberOfEntities += 1
	end
	const maxBytes = BASE_MAX_TOTAL_BYTES_PER_FRAME_PER_PLAYER + numberOfEntities * (FULL_BYTES + 3)
	MaxThroughput[player] = maxBytes
	return maxBytes
end

const function HandleEntity(
	player: Player,
	id: number,
	serverClock: number,
	clientClock: number,
	cframe: CFrame,
	copyB: buffer,
	isTeleport: boolean,
	isStop: boolean
)
	const entity = Holder.GetEntityFromId(id)
	if not entity or entity.networkOwner ~= player then
		return
	end

	const position = cframe.Position
	const sum = position.X + position.Y + position.Z
	if sum ~= sum or math.abs(sum) == math.huge then -- NaN or inf
		return
	end

	const teleportTime = entity._teleport
	const withinTeleportThreshold = teleportTime
		and os.clock() - teleportTime < BASE_TELEPORT_TIME_THRESHOLD + math.max(player:GetNetworkPing(), 0) + 0.05
	if isTeleport then
		if withinTeleportThreshold then
			entity._teleport = nil
		else
			const packed = buffer.readu8(copyB, 2)
			buffer.writeu8(copyB, 2, bit32.band(packed, bit32.bnot(4)))
		end
	elseif withinTeleportThreshold then
		return
	end

	if entity.lastClientClock and clientClock < entity.lastClientClock then
		return
	end

	if isStop and entity.snapshot and entity.snapshot.stoppedAt then
		isStop = false
		const packed = buffer.readu8(copyB, 2)
		buffer.writeu8(copyB, 2, bit32.band(packed, bit32.bnot(8)))
	end

	debug.profilebegin("HandleEntity.FireMiddleMans")
	const verdict = FireMiddleMans(player, entity, cframe, serverClock)
	debug.profileend()
	if typeof(verdict) == "Vector3" then
		-- the relayed bytes carry the position as three f32 after the u16 id and u8 flags
		buffer.writef32(copyB, 3, verdict.X)
		buffer.writef32(copyB, 7, verdict.Y)
		buffer.writef32(copyB, 11, verdict.Z)
		cframe = CFrame.new(verdict) * cframe.Rotation
	elseif verdict then
		return
	end
	local velocity = nil
	if Config.FLAGS.SERVER_VELOCITY_FIX and entity.snapshot and entity.lastClientClock then
		const latest = entity.snapshot:GetLatest()
		const lastClientClock = entity.lastClientClock
		const baseTickRate = entity.entityConfig.TICK_RATE
		const tickrate = if entity.isHalfTicked then baseTickRate * 2 else baseTickRate
		if latest then
			velocity = InterpolationMath.CalculateVelocity(
				latest.value.Position,
				lastClientClock,
				cframe.Position,
				clientClock,
				tickrate
			)
		end
	end
	const pushed = if isStop
		then Entity._PushStopped(entity, serverClock, cframe)
		else Entity._Push(entity, serverClock, cframe, velocity)
	if pushed then
		const frame = Ticker.GetGlobalTick()
		const previous = entity.cframeBuffer
		if entity.arriveFrame == frame and entity.lastClientClock ~= nil and previous then
			const teleportFlag = bit32.band(buffer.readu8(previous, 2), 4) -- keep teleport flag
			buffer.writeu8(copyB, 2, bit32.bor(buffer.readu8(copyB, 2), teleportFlag))
		end
		entity.arriveFrame = frame
		Sender.MarkActive(entity)

		entity.lastClientClock = clientClock
		entity.cframeBuffer = copyB
		entity._halfBuffer = nil

		-- If we update the model on native this will cause the client to also update the model
		if entity.modelReplicationMode == "NATIVE" and not entity._lockedCFReplication then
			return
		end
		Entity._SetPartCFrame(entity, cframe)
	end
end

const TotalBytes = {}
const DroppedSends: { [Player]: number } = {}
const MaxBytesFor: { [Player]: number } = {}
const function OnReceive(player: Player, data: buffer)
	if typeof(data) ~= "buffer" or player.Parent == nil then
		return
	end
	TotalBytes[player] = (TotalBytes[player] or 0) + buffer.len(data)
	BytesReceived += buffer.len(data)
	const maxBytes = CalculateMaxThroughputForPlayer(player)
	if TotalBytes[player] > maxBytes then
		DroppedSends[player] = (DroppedSends[player] or 0) + 1
		MaxBytesFor[player] = maxBytes
		return
	end
	debug.profilebegin("Receiver.OnReceive")
	local index = 0
	const clientClock = ClockUnwrap.unwrapFor(ClientClockWrap, player, buffer.readu32(data, index))
	index += 4
	const serverClock = os.clock()
	const dataLength = buffer.len(data)

	ServerClock.Store(player, clientClock)

	while index < dataLength do
		const id, cframe, newIndex, isTeleport, isStop = DeserializeEntityPacket(data, index)
		const copy = buffer.create(newIndex - index)
		buffer.copy(copy, 0, data, index, newIndex - index)
		index = newIndex
		HandleEntity(player, id, serverClock, clientClock, cframe, copy, isTeleport, isStop)
	end
	debug.profileend()
end

const function SortMiddleMans()
	SortedMiddleMans = {}
	for _, data in MiddleMans do
		table.insert(SortedMiddleMans, data)
	end
	table.sort(SortedMiddleMans, function(a: MiddleMan, b: MiddleMan)
		return a.priority > b.priority
	end)
end

--[=[
	Registers a middle man function that can intercept incoming entity updates.

	@param name The unique name of the middle man
	@param priority The priority of the middle man ( higher priority runs first )
	@param func The function to call. Return true to block the update, a Vector3 to relay that position instead (rotation kept, the owner isn't moved), or false/nil to allow it.
]=]
function Receiver.RegisterMiddleMan(
	name: string,
	priority: number,
	func: (
		player: Player,
		entity: Types.Entity,
		cframe: CFrame,
		arriveTime: number
	) -> Verdict
)
	MiddleMans[name] = { priority = priority, func = func }
	SortMiddleMans()
end

--[=[
	Unregisters a middle man function.
	@param name The unique name of the middle man
]=]
function Receiver.UnregisterMiddleMan(name: string)
	MiddleMans[name] = nil
	SortMiddleMans()
end

if RunService:IsServer() then
	local lastByteCheckTime = 0
	RunService.Heartbeat:Connect(function()
		for player, dropped in DroppedSends do
			Warn.medium(
				"Player",
				player.Name,
				"exceeded max bytes per frame:",
				TotalBytes[player],
				"max:",
				MaxBytesFor[player],
				"dropped sends:",
				dropped
			)
			Signals.PlayerExceededByteLimit:Fire(player, TotalBytes[player], MaxBytesFor[player], dropped)
		end
		table.clear(DroppedSends)
		table.clear(MaxBytesFor)
		table.clear(TotalBytes)
		table.clear(MaxThroughput)

		if os.clock() - lastByteCheckTime > 1 then
			Stats.BYTES_RECEIVED_PER_SEC = BytesReceived
			BytesReceived = 0
			lastByteCheckTime = os.clock()
		end
	end)
	UnreliableEvent.OnServerEvent:Connect(OnReceive)
	SafeReplicateEvent.OnServerEvent:Connect(OnReceive)

	Shared.Remotes.ClientHeartbeat.OnServerEvent:Connect(function(player: Player, seconds: number)
		if type(seconds) ~= "number" or player.Parent == nil then
			return
		end
		const clientClock = ClockUnwrap.seatFullFor(ClientClockWrap, player, seconds)
		if clientClock == nil then
			return
		end
		ServerClock.Store(player, clientClock)
	end)

	Players.PlayerRemoving:Connect(function(player)
		ClientClockWrap[player] = nil
	end)
end

function Receiver._GetClientClockRaws(): { { player: Player, raw: number, offset: number } }
	const out = {}
	for player, state in ClientClockWrap do
		if state.lastRaw then
			table.insert(out, { player = player, raw = state.lastRaw, offset = state.offset })
		end
	end
	return out
end

return Receiver
