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

const function Flush(players: { Player }, index: number, id: string, event: RemoteEvent?)
	const copy = buffer.create(index)
	buffer.copy(copy, 0, BUFFER, 0, index)

	for _, player in players do
		if event then
			event:FireClient(player, id, copy)
		else
			UnreliableEvent:FireClient(player, id, copy)
		end
	end
	BytesSentPerSec += index * #players
	PacketsSentPerSec += #players
end

const function FlushClientOwned(players: { Player }, buffersT: { [number]: { buffer } }, event: RemoteEvent?)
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
				Flush(players, index, "O", event)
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
		Flush(players, index, "O", event)
	end
end

const function FlushEntities(players: { Player }, buffers: BufferHolder, isHalf: boolean?, event: RemoteEvent?)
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
				Flush(players, index, "X", event)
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
		Flush(players, index, "X", event)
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

type ServerBuffers = {
	normal: BufferHolder,
	half: BufferHolder,
	normalStops: BufferHolder,
	halfStops: BufferHolder,
}

const function NewServerBuffers(): ServerBuffers
	return { normal = {}, half = {}, normalStops = {}, halfStops = {} }
end

const function AddServerOwned(buffers: ServerBuffers, entity: Types.Entity, isNormal: boolean)
	const ticker = entity._ticker
	if not (ticker and ticker.tickedFrame == Ticker.GetGlobalTick()) then
		return
	end

	const isHalf = entity.isHalfTicked or not isNormal
	const cframeBuffer = entity.cframeBuffer

	if cframeBuffer and (entity._idleTicks or 0) > 0 then
		AddBuffer(if isHalf then buffers.halfStops else buffers.normalStops, ticker, cframeBuffer)
		return
	end

	if isHalf and not ticker.isHalf then
		return
	end

	const toSend = if isHalf then cframeBuffer or entity._halfBuffer else cframeBuffer
	if toSend then
		AddBuffer(if isHalf then buffers.half else buffers.normal, ticker, toSend)
	end
end

const function FlushServerOwned(players: { Player }, buffers: ServerBuffers)
	FlushEntities(players, buffers.normal)
	FlushEntities(players, buffers.half, true)
	FlushEntities(players, buffers.normalStops, false, SafeReplicateEvent)
	FlushEntities(players, buffers.halfStops, true, SafeReplicateEvent)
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
local activeCount = 0

const function MarkActive(entity: Types.Entity)
	if not active[entity] then
		active[entity] = true
		activeCount += 1
	end
end

local activeCountFrames = 0
const function EndFrame()
	table.clear(active)
	activeCount = 0
	activeCountFrames += 1
	if activeCountFrames % 1000 == 0 then
		active = {}
	end
end

const function GetLoadedPlayers(players: { Player }): { Player }
	const loaded = {}
	for _, player in players do
		if EntityGrid.GetEntityHolder(player) then
			table.insert(loaded, player)
		end
	end
	return loaded
end

const function ReplicateShared(players: { Player })
	const loaded = GetLoadedPlayers(players)
	if activeCount == 0 or #loaded == 0 then
		return
	end
	debug.profilebegin("ReplicateShared")

	const buffers = NewServerBuffers()
	for entity in active do
		const isNormal = EntityGrid.GetSharedState(entity)
		if isNormal == nil or not entity.isContextOwner or entity._changes then
			continue
		end

		active[entity] = nil
		activeCount -= 1
		if not entity.paused and not entity.destroyed then
			AddServerOwned(buffers, entity, isNormal)
		end
	end
	FlushServerOwned(loaded, buffers)

	debug.profileend()
end

const function SortById(a: Types.Entity, b: Types.Entity): boolean
	return a.id < b.id
end

-- Copied because the EntityAdded and EntityRemoving signals can add to it
const function GetPending(holder: Types.PlayerEntityHolder): { { Types.Entity } }
	const states = holder._states
	const normal, half, removed = {}, {}, {}
	for entity in holder._pending do
		const state = states[entity]
		const list = if entity.destroyed or state == nil then removed elseif state then normal else half
		table.insert(list, entity)
	end
	table.sort(normal, SortById)
	table.sort(half, SortById)
	return { normal, half, removed }
end

local playerReplicateTotal = 0
local playerReplicateCount = 0
const function ReplicatePlayer(player: Player)
	const holder = EntityGrid.GetEntityHolder(player)
	if not holder then
		return
	end
	if activeCount == 0 and next(holder._pending) == nil then
		return
	end
	debug.profilebegin("ReplicatePlayer")
	const startTime = os.clock()

	const states = holder._states
	const replicated = holder.REPLICATED
	const normal = holder.NORMAL
	const half = holder.HALF

	const added = {}
	const toSendFull = {}
	const toRemove = {}
	const clientOwned = {}
	const clientReliable = {}
	const entityChanges = {}
	const serverOwned = NewServerBuffers()
	const frameTimeNow = Ticker.GetGlobalTick()

	const function HandlePending(entity: Types.Entity)
		const shouldReplicate = states[entity] ~= nil and not entity.destroyed
		const isReplicated = replicated[entity] ~= nil
		if shouldReplicate == isReplicated then
			return
		end

		if shouldReplicate then
			added[entity] = true
			replicated[entity] = true
			holder.EntityAdded:Fire(entity)
			table.insert(toSendFull, GetEntityFullData(player, entity))
		else
			replicated[entity] = nil
			holder.EntityRemoving:Fire(entity)
			const id = entity._lastId or entity.id
			--negative id is used to determin remove type
			table.insert(toRemove, if entity.destroyed then id else -id)
		end
	end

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
		if entity.destroyed or added[entity] then
			return
		end
		if entity._changes then
			table.insert(entityChanges, entity._changes)
		end
		if entity.paused then
			return
		end

		if entity.isContextOwner then
			AddServerOwned(serverOwned, entity, isNormal)
		else
			HandleClientEntities(entity, isNormal)
		end
	end

	for _, group in GetPending(holder) do
		for _, entity in group do
			holder._pending[entity] = nil
			HandlePending(entity)
		end
	end

	if #normal + #half < activeCount then
		for _, entity in normal do
			if active[entity] then
				Handle(entity, true)
			end
		end
		for _, entity in half do
			if active[entity] then
				Handle(entity, false)
			end
		end
	else
		for entity in active do
			const isNormal = states[entity]
			if isNormal ~= nil then
				Handle(entity, isNormal)
			end
		end
	end

	const players = { player }
	FlushClientOwned(players, clientOwned)
	FlushClientOwned(players, clientReliable, SafeReplicateEvent)
	FlushServerOwned(players, serverOwned)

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
	ReplicateShared = ReplicateShared,
	ReplicatePlayer = ReplicatePlayer,
	MarkActive = MarkActive,
	EndFrame = EndFrame,
}
