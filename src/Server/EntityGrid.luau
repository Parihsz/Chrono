--!native
const Players = game:GetService("Players")

const RunService = game:GetService("RunService")

const Events = require(script.Parent.Parent.Shared.Events)
const Config = require(script.Parent.Parent.Shared.Config)
const ReplicationRules = require(script.Parent.Parent.Shared.ReplicationRules)
const RuleAllows = ReplicationRules.Allows
const Stats = require(script.Parent.Parent.Shared.Stats)
const PlayerCells = require(script.Parent.PlayerCells)

const Shared = script.Parent.Parent.Shared
const Types = require(Shared.Types)
const Holder = require(Shared.Holder)
const Ticker = require(Shared.Ticker)
const Entity = require(Shared.Entity)
const Signal = require(Shared.Signal)

const SetTickMode = Entity._SetTickMode

type Entity = Types.Entity

local UPDATE_INTERVAL = 0.1
local MAX_TIME_PER_UPDATE = 0.0005

local lastUpdate = 0

Config._WaitForLock(function()
	UPDATE_INTERVAL = Config._GetConfig("GRID_UPDATE_INTERVAL") or UPDATE_INTERVAL
	MAX_TIME_PER_UPDATE = Config._GetConfig("GRID_MAX_UPDATE_TIME") or MAX_TIME_PER_UPDATE
end)

local FULL_TICKED = 0
local HALF_TICKED = 0
local UN_TICKED = 0

type PlayerEntityHolder = Types.PlayerEntityHolder

const FULL_CHECK_INTERVAL = 64
const CHECKS_PER_CLOCK_READ = 8

const entities = Holder.idMap
const playerToHolder: { [Player]: PlayerEntityHolder } = {}
local holders: { PlayerEntityHolder } = {}
const removedEntities: { [Entity]: true } = {}
local entityCount = 0
local passCount = 0

const function RefreshHolders()
	holders = {}
	for _, holder in playerToHolder do
		table.insert(holders, holder)
	end
end

const function GetGridState(entity: Entity): Types.EntityGridState
	const existing = entity._grid
	if existing then
		return existing
	end
	const grid: Types.EntityGridState = { normalCount = 0, halfCount = 0, nearby = {} }
	entity._grid = grid
	return grid
end

const function CountViewer(entity: Entity, isNormal: boolean, amount: number)
	const grid = GetGridState(entity)
	if isNormal then
		grid.normalCount += amount
	else
		grid.halfCount += amount
	end
end

const function AddToList(holder: PlayerEntityHolder, entity: Entity, isNormal: boolean)
	const list = if isNormal then holder.NORMAL else holder.HALF
	table.insert(list, entity)
	holder._indexes[entity] = #list
	CountViewer(entity, isNormal, 1)
end

const function RemoveFromList(holder: PlayerEntityHolder, entity: Entity, isNormal: boolean)
	const list = if isNormal then holder.NORMAL else holder.HALF
	const indexes = holder._indexes
	const index = indexes[entity]
	const last = list[#list]

	list[index] = last
	indexes[last] = index
	list[#list] = nil
	indexes[entity] = nil
	CountViewer(entity, isNormal, -1)
end

-- true is NORMAL, false is HALF, nil is not replicated
const function SetState(holder: PlayerEntityHolder, entity: Entity, state: boolean?)
	const previous = holder._states[entity]
	if previous == state or not playerToHolder[holder.PLAYER] then
		return
	end

	if previous ~= nil then
		RemoveFromList(holder, entity, previous)
	end
	if state ~= nil then
		AddToList(holder, entity, state)
	end
	holder._states[entity] = state

	if previous == nil then
		GetGridState(entity).addedFrame = Ticker.GetGlobalTick()
	end
	if previous == nil or state == nil then
		holder._pending[entity] = true
	end
end

const function RemoveFromPlayers(entity: Entity)
	for _, holder in holders do
		SetState(holder, entity, nil)
	end
	entity._grid = nil
end

const function OnEntityRemoved(entity: Entity)
	removedEntities[entity] = true
	for _, holder in holders do
		if holder._states[entity] ~= nil then
			holder._pending[entity] = true
		end
	end
end

const function HandleRemovedEntities()
	for entity in removedEntities do
		RemoveFromPlayers(entity)
	end
	table.clear(removedEntities)
end

-- if entity is native then we keep it half ticked else remove it
const function LeavesRange(entity: Entity): boolean
	return entity._lockedCFReplication == true or entity.modelReplicationMode ~= "NATIVE"
end

const function UpdateStates(entity: Entity, position: vector, viewers: { PlayerEntityHolder })
	const entityConfig = entity.entityConfig
	const normalTickDistance = entityConfig.NORMAL_TICK_DISTANCE or math.huge
	const halfTickDistance = entityConfig.HALF_TICK_DISTANCE or math.huge
	const keepDistance = halfTickDistance + (entityConfig.HALF_TICK_MARGIN or 0)
	const leavesRange = LeavesRange(entity)
	const networkOwner = entity.networkOwner
	const hasRule = ReplicationRules._HasRule(entity)

	for _, holder in viewers do
		const allowed = not hasRule or RuleAllows(entity, holder.PLAYER)
		const previous = holder._states[entity]
		local state: boolean? = nil

		if allowed and holder.PLAYER == networkOwner then
			-- owners are always replicated
			state = true
		elseif allowed then
			const distance = vector.magnitude(position - (holder._passPosition or holder._position))
			const maxDistance = if previous ~= nil then keepDistance else halfTickDistance
			const outOfRange = leavesRange and distance > maxDistance
			if not outOfRange then
				state = distance <= normalTickDistance
			end
		end

		if state ~= previous then
			SetState(holder, entity, state)
		end
	end
end

const function GetNearby(entity: Entity, position: vector): { PlayerEntityHolder }
	const entityConfig = entity.entityConfig
	const halfTickDistance = entityConfig.HALF_TICK_DISTANCE or math.huge
	const normalTickDistance = entityConfig.NORMAL_TICK_DISTANCE or math.huge

	if halfTickDistance < math.huge and LeavesRange(entity) then
		return PlayerCells.GetNearby(position, halfTickDistance + (entityConfig.HALF_TICK_MARGIN or 0))
	end
	if normalTickDistance < math.huge then
		return PlayerCells.GetNearby(position, normalTickDistance)
	end
	return PlayerCells.NOBODY
end

const function NeedsFullCheck(entity: Entity, grid: Types.EntityGridState): boolean
	return not PlayerCells.IsWorthIt()
		or grid.holders ~= holders
		or grid.normalTickDistance ~= entity.entityConfig.NORMAL_TICK_DISTANCE
		or grid.halfTickDistance ~= entity.entityConfig.HALF_TICK_DISTANCE
		or grid.owner ~= entity.networkOwner
		or grid.leavesRange ~= LeavesRange(entity)
		or ReplicationRules._HasRule(entity)
		or (entity.id + passCount) % FULL_CHECK_INTERVAL == 0
end

const function CheckEveryone(entity: Entity, grid: Types.EntityGridState, position: vector)
	grid.holders = holders
	grid.normalTickDistance = entity.entityConfig.NORMAL_TICK_DISTANCE
	grid.halfTickDistance = entity.entityConfig.HALF_TICK_DISTANCE
	grid.owner = entity.networkOwner
	grid.leavesRange = LeavesRange(entity)
	grid.nearby = holders
	UpdateStates(entity, position, holders)
end

const function CheckNearby(entity: Entity, grid: Types.EntityGridState, position: vector)
	const nearby = GetNearby(entity, position)
	const lastNearby = grid.nearby
	grid.nearby = nearby

	if #nearby + #lastNearby >= #holders then
		UpdateStates(entity, position, holders)
		return
	end

	UpdateStates(entity, position, nearby)
	if lastNearby ~= nearby then
		UpdateStates(entity, position, lastNearby)
	end
end

const function UpdateTicker(entity: Entity, grid: Types.EntityGridState)
	const configTicker = entity.entityConfig.ticker
	if not configTicker then
		return
	end

	const currentTicker = entity._ticker
	if grid.normalCount > 0 then
		SetTickMode(entity, false)
		FULL_TICKED += 1
	elseif grid.halfCount > 0 then
		SetTickMode(entity, true)
		HALF_TICKED += 1
	else
		SetTickMode(entity, nil)
		UN_TICKED += 1
		if currentTicker then
			Ticker.Remove(currentTicker, entity)
		end
		return
	end

	if currentTicker ~= configTicker then
		Ticker.move(entity, configTicker)
	end
end

const function Check(entity: Entity)
	const part = Entity.GetPrimaryPart(entity)
	const cframe = part and part.CFrame or entity.latestCFrame
	if not cframe or not entity.registered then
		RemoveFromPlayers(entity)
		return
	end

	const position: vector = cframe.Position :: any
	const isNaN = position ~= position
	const grid = GetGridState(entity)
	if isNaN or NeedsFullCheck(entity, grid) then
		CheckEveryone(entity, grid, position)
	else
		CheckNearby(entity, grid, position)
	end

	const removedByRule = not entity.registered
	if removedByRule then
		RemoveFromPlayers(entity)
		return
	end
	UpdateTicker(entity, grid)
end

local yielded: thread? = nil
local totalTime = 0
const function DoLoop()
	totalTime = 0
	FULL_TICKED = 0
	HALF_TICKED = 0
	UN_TICKED = 0
	passCount += 1
	PlayerCells.Refresh(holders, entityCount)
	debug.profilebegin("EntityGrid.Update")
	local count = 0
	local start = os.clock()
	local sections = 1
	-- clone as the table could be mutated
	for _, entity in table.clone(entities) do
		Check(entity)
		count += 1
		if count % CHECKS_PER_CLOCK_READ == 0 and os.clock() - start > MAX_TIME_PER_UPDATE then
			sections += 1
			debug.profileend()
			totalTime += os.clock() - start
			yielded = coroutine.running()
			coroutine.yield()
			yielded = nil
			start = os.clock()
			debug.profilebegin("EntityGrid.ResumeUpdate")
		end
	end
	entityCount = count
	debug.profileend()
	totalTime += os.clock() - start
	Stats.SERVER.GRID_UPDATE_SECTIONS = sections
	Stats.SERVER.ENTITY_GRID_UPDATE_TIME_MS = totalTime * 1000
	Stats.SERVER.NUMBER_OF_ENTITIES = count
	Stats.SERVER.ENTITIES_FULL_TICKED = FULL_TICKED
	Stats.SERVER.ENTITIES_HALF_TICKED = HALF_TICKED
	Stats.SERVER.NON_TICKED = UN_TICKED

	if Stats.SERVER._SHOULD_REPLICATE then
		const gridStats = {}
		for _, holder in playerToHolder do
			const entry = { HALF = {}, NORMAL = {} }
			for _, entity in holder.NORMAL do
				table.insert(entry.NORMAL, entity.id)
			end
			for _, entity in holder.HALF do
				table.insert(entry.HALF, entity.id)
			end
			gridStats[holder.PLAYER.Name] = entry
		end
		Stats.SERVER.GRID_STATS = gridStats
	end
end

-- this might be able to be optimized more later
const function Update()
	HandleRemovedEntities()
	if yielded then
		task.spawn(yielded)
		return
	end
	if os.clock() - lastUpdate < UPDATE_INTERVAL then
		return
	end
	lastUpdate = os.clock()
	task.spawn(DoLoop)
end

const function UpdatePlayerPosition(player: Player, position: vector)
	const holder = playerToHolder[player]
	if holder and position then
		holder._position = position
	end
end

const function GetSharedState(entity: Entity): boolean?
	const grid = entity._grid
	if not grid or grid.addedFrame == Ticker.GetGlobalTick() then
		return nil
	end
	if grid.normalCount == #holders then
		return true
	end
	if grid.halfCount == #holders then
		return false
	end
	return nil
end

const function GetEntityHolder(Player: Player): PlayerEntityHolder?
	return playerToHolder[Player]
end

const function IsReplicated(player: Player, entity: Entity): boolean
	const holder = playerToHolder[player]
	return holder ~= nil and holder.REPLICATED[entity] == true
end

const function PlayerAdded(player: Player)
	if playerToHolder[player] then
		return
	end
	const t: PlayerEntityHolder = {
		PLAYER = player,
		HALF = {},
		NORMAL = {},
		REPLICATED = {},
		_position = vector.zero,
		_states = {},
		_indexes = {},
		_pending = {},
		EntityAdded = Signal.new(),
		EntityRemoving = Signal.new(),
	}
	playerToHolder[player] = t
	RefreshHolders()

	Events._Signals.PlayerLoaded:Fire(player)
end
if RunService:IsServer() then
	Shared.Remotes.ClientLoaded.OnServerEvent:Connect(PlayerAdded)

	Events.EntityRemoved:Connect(OnEntityRemoved)

	Players.PlayerRemoving:Connect(function(player: Player)
		const holder = playerToHolder[player]
		if not holder then
			return
		end
		holder.EntityAdded:DisconnectAll()
		holder.EntityRemoving:DisconnectAll()
		for entity, isNormal in holder._states do
			CountViewer(entity, isNormal, -1)
		end
		playerToHolder[player] = nil
		RefreshHolders()
	end)
end

return {
	Update = Update,
	UpdatePlayerPosition = UpdatePlayerPosition,
	GetEntityHolder = GetEntityHolder,
	GetSharedState = GetSharedState,
	IsReplicated = IsReplicated,
}
