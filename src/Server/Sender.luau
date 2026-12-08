--!native
const RunService = game:GetService("RunService")

const Ticker = require(script.Parent.Parent.Shared.Ticker)
const Entity = require(script.Parent.Parent.Shared.Entity)
const EntityGrid = require(script.Parent.EntityGrid)
const Types = require(script.Parent.Parent.Shared.Types)
const Shared = script.Parent.Parent.Shared
const ModelHelper = require(Shared.ModelHelper)
const ClockUnwrap = require(Shared.ClockUnwrap)
const Stats = require(Shared.Stats).SERVER

const FULL_BYTES = 4 * 3 + 2 * 3 + 2
const YAW_BYTES = 4 * 3 + 2 + 2
const MAX_BUFFER_SIZE = 900

local BytesSentPerSec = 0
local PacketsSentPerSec = 0

const BUFFER = buffer.create(MAX_BUFFER_SIZE + 51)

type BufferHolder = { [Types.Ticker]: { buffer } }
const UnreliableEvent = Shared.Remotes.Replicate
const ReliableEvent = Shared.Remotes.ReplicateFull
const SafeReplicateEvent = Shared.Remotes.SafeReplicate

const function WriteTickerHeader(b: buffer, index: number, ticker: Types.Ticker, isHalf: boolean?): number
	const lastTicked = ticker.lastTicked
	const sendFull = ticker.config.FULL_ROTATION

	buffer.writeu32(b, index, ClockUnwrap.quantize(lastTicked)) -- changed to u32 fixed-point precision
	index += 4

	local packed = if isHalf then 1 else 0
	if sendFull then
		packed += 2
	end

	buffer.writeu8(b, index, packed)
	index += 1

	return index
end

const function Flush(player, index: number, id, event: (RemoteEvent | UnreliableRemoteEvent)?)
	const copy = buffer.create(index)
	buffer.copy(copy, 0, BUFFER, 0, index)

	const remote: any = event or UnreliableEvent
	remote:FireClient(player, id, copy)
	BytesSentPerSec += index
	PacketsSentPerSec += 1
end

const function FlushClientOwned(player, buffersT: { [number]: { buffer } }, event: RemoteEvent?)
	local index = 0

	for time, buffers in buffersT do
		const quantized = ClockUnwrap.quantize(time)
		buffer.writeu32(BUFFER, index, quantized)
		index += 4
		local indexToWriteLength = index
		index += 1

		local length = 0
		for _, buf in buffers do
			const sizeOffset = buffer.len(buf)

			if index + sizeOffset > MAX_BUFFER_SIZE then
				buffer.writeu8(BUFFER, indexToWriteLength, length)
				Flush(player, index, "O", event)
				index = 0
				buffer.writeu32(BUFFER, index, quantized)
				index += 4
				indexToWriteLength = index
				index += 1
				length = 0
			end

			buffer.copy(BUFFER, index, buf, 0, sizeOffset)
			length += 1
			index += sizeOffset
		end

		buffer.writeu8(BUFFER, indexToWriteLength, length)
	end

	if index > 0 then
		Flush(player, index, "O", event)
	end
end

const function FlushEntities(player, buffers: BufferHolder, isHalf: boolean?, event: RemoteEvent?)
	local index = 0
	const BUFFER = BUFFER
	for ticker, bufferT in buffers do
		const sizeOffset = ticker.config.FULL_ROTATION and FULL_BYTES or YAW_BYTES
		index = WriteTickerHeader(BUFFER, index, ticker, isHalf)
		local indexToWriteLength = index
		index += 1

		local length = 0
		for _, buf in bufferT do
			if index + sizeOffset > MAX_BUFFER_SIZE then
				buffer.writeu8(BUFFER, indexToWriteLength, length)
				Flush(player, index, "X", event)
				index = WriteTickerHeader(BUFFER, 0, ticker, isHalf)
				indexToWriteLength = index
				index += 1
				length = 0
			end

			length += 1
			buffer.copy(BUFFER, index, buf, 0, sizeOffset)
			index += sizeOffset
		end

		buffer.writeu8(BUFFER, indexToWriteLength, length)
	end

	if index > 0 then
		Flush(player, index, "X", event)
	end
end

const function AddBuffer(holder: BufferHolder, ticker: Types.Ticker, b: buffer)
	local bufferTable = holder[ticker]
	if not bufferTable then
		bufferTable = {}
		holder[ticker] = bufferTable
	end
	table.insert(bufferTable, b)
end

--//honestly tables should beeeee fine for nowww, could buffer it later if reallllly needed
const function GetEntityFullData(player: Player, entity: Types.Entity): Types.EntityReceivePacket?
	if entity.destroyed then
		return nil
	end
	const modelData, metaData = ModelHelper.ReadyModelFromRep(entity, player)

	local configName: string? = entity.entityConfig.NAME
	if configName == "DEFAULT" then
		configName = nil
	end

	local cframe = entity.latestCFrame or CFrame.identity
	local time = entity.lastClientClock or 0

	if entity.isContextOwner then
		const primaryPart = Entity.GetPrimaryPart(entity)
		if primaryPart then
			cframe = primaryPart.CFrame
		end

		time = os.clock()
	end

	return {
		id = entity.id,
		_player = entity._player,
		networkOwner = entity.networkOwner,
		cframe = cframe,
		time = time,
		config = configName,

		model = modelData,
		_modelMetaData = metaData,

		paused = entity.paused,
		autoUpdatePosition = entity.autoUpdatePosition,
		isHalfTicked = entity.isHalfTicked,
		_data = entity._data,
		_lockedCFReplication = entity._lockedCFReplication,
		_interpolationMode = entity._interpolationMode,
		_humanoidState = entity._humanoidState,
		_humanoidDisabledStates = entity._humanoidDisabledStates,

		mountParentId = entity.mountParentId,
		mountOffset = entity.mountOffset,
		broadPhase = entity.broadPhase :: any,
	}
end

local active: { [Types.Entity]: true } = {}

const function MarkActive(entity: Types.Entity)
	active[entity] = true
end

local activeCountFrames = 0
const function EndFrame()
	table.clear(active)
	activeCountFrames += 1
	if activeCountFrames % 1000 == 0 then
		active = {}
	end
end

local playerReplicateTotal = 0
local playerReplicateCount = 0
const function ReplicatePlayer(player: Player)
	const holder = EntityGrid.GetEntityHolder(player)
	if not holder then
		return
	end
	const listVersion = EntityGrid.GetListVersion()
	const fullPass = holder._syncedVersion ~= listVersion
	if not fullPass and next(active) == nil then
		return
	end
	debug.profilebegin("ReplicatePlayer")
	const replicatedOLD = holder.REPLICATED -- Leftovers will be removed
	const replicated = if fullPass then table.clone(replicatedOLD) else replicatedOLD
	holder.REPLICATED = replicated
	const lists: { [Types.Entity]: boolean } = if fullPass then {} else holder._lists :: any

	const holderEntityAdded = holder.EntityAdded
	const holderEntityRemoving = holder.EntityRemoving
	const normal = holder.NORMAL
	const half = holder.HALF

	const toSendFull = {}
	const toRemove = {}
	const clientOwned = {}
	const clientReliable = {}
	const entityChanges = {}

	const normalBuffers: BufferHolder = {}
	const halfBuffers: BufferHolder = {}
	const normalStops: BufferHolder = {}
	const halfStops: BufferHolder = {}
	const frameTimeNow = Ticker.GetGlobalTick()

	const function HandleClientEntities(entity: Types.Entity, isNormal: boolean)
		if entity.arriveFrame ~= frameTimeNow then -- (time will be the same during the same frame)
			return
		end
		if entity.networkOwner == player then
			return
		end
		const clientTime = entity.lastClientClock or 0
		const source = entity.cframeBuffer
		if not source then
			return
		end
		local cframeBuffer: buffer = source
		const flags = buffer.readu8(cframeBuffer, 2)
		if not isNormal then
			const cached = entity._halfBuffer
			if cached then
				cframeBuffer = cached
			else
				const lastHalf = entity._halfTime
				if
					bit32.band(flags, 14) == 0
					and lastHalf
					and clientTime >= lastHalf
					and clientTime - lastHalf < entity.entityConfig.TICK_RATE * 1.5
				then
					return
				end
				if bit32.band(flags, 2) == 0 then
					const halfBuffer = buffer.create(buffer.len(source))
					buffer.copy(halfBuffer, 0, source)
					buffer.writeu8(halfBuffer, 2, bit32.bor(flags, 2))
					cframeBuffer = halfBuffer
				end
				entity._halfBuffer = cframeBuffer
				entity._halfTime = clientTime
			end
		end
		const reliable = bit32.band(flags, 12) ~= 0 -- teleport or stop
		const target = if reliable then clientReliable else clientOwned
		if not target[clientTime] then
			target[clientTime] = {}
		end

		table.insert(target[clientTime], cframeBuffer)
	end

	const function Handle(entity: Types.Entity, isNormal: boolean)
		if entity.destroyed then
			return
		end
		if fullPass then
			lists[entity] = isNormal
			replicated[entity] = true
			if not replicatedOLD[entity] then
				holderEntityAdded:Fire(entity)
				table.insert(toSendFull, GetEntityFullData(player, entity))
				return
			end
			replicatedOLD[entity] = nil
		end
		if entity._changes then
			table.insert(entityChanges, entity._changes)
		end
		if entity.paused then
			return
		end

		const isServerOwned = entity.isContextOwner
		if not isServerOwned then
			HandleClientEntities(entity, isNormal)
			return
		end

		const ticker = entity._ticker
		if not (ticker and ticker.tickedFrame == frameTimeNow) then
			return
		end

		const isHalf = entity.isHalfTicked or not isNormal
		const cframeBuffer = entity.cframeBuffer

		if cframeBuffer and (entity._idleTicks or 0) > 0 then
			AddBuffer(isHalf and halfStops or normalStops, ticker, cframeBuffer)
			return
		end

		if isHalf and not ticker.isHalf then
			return
		end

		const toSend = if isHalf then cframeBuffer or entity._halfBuffer else cframeBuffer
		if toSend then
			AddBuffer(isHalf and halfBuffers or normalBuffers, ticker, toSend)
		end
	end
	const startTime = os.clock()
	if fullPass then
		for _, entity in normal do
			Handle(entity, true)
		end
		for _, entity in half do
			Handle(entity, false)
		end

		for entity, _ in replicatedOLD do
			replicated[entity] = nil
			holderEntityRemoving:Fire(entity)
			const id = entity._lastId or entity.id
			--negative id is used to determin remove type
			table.insert(toRemove, if entity.destroyed then id else -id)
		end
		holder._lists = lists
		holder._syncedVersion = listVersion
	else
		for entity in active do
			const isNormal = lists[entity]
			if isNormal ~= nil then
				Handle(entity, isNormal)
			end
		end
	end

	FlushClientOwned(player, clientOwned)
	FlushEntities(player, normalBuffers)
	FlushEntities(player, halfBuffers, true)

	FlushClientOwned(player, clientReliable, SafeReplicateEvent)
	FlushEntities(player, normalStops, false, SafeReplicateEvent)
	FlushEntities(player, halfStops, true, SafeReplicateEvent)

	if #toRemove > 0 or #toSendFull > 0 or #entityChanges > 0 then
		ReliableEvent:FireClient(player, toSendFull, toRemove, entityChanges)
	end
	debug.profileend()
	const endTime = os.clock()
	playerReplicateTotal += endTime - startTime
	playerReplicateCount += 1
end

local lastStatTime = os.clock()

if RunService:IsServer() then
	RunService.Heartbeat:Connect(function()
		Stats.REPLICATE_PLAYER_TIME_MS = playerReplicateTotal / math.max(playerReplicateCount, 1) * 1000
		if os.clock() - lastStatTime > 1 then
			Stats.BYTES_SENT_PER_SEC = BytesSentPerSec
			Stats.PACKETS_SENT_PER_SEC = PacketsSentPerSec
			BytesSentPerSec = 0
			PacketsSentPerSec = 0
			lastStatTime = os.clock()
			playerReplicateTotal = 0
			playerReplicateCount = 0
		end
	end)
end

return {
	ReplicatePlayer = ReplicatePlayer,
	MarkActive = MarkActive,
	EndFrame = EndFrame,
}
