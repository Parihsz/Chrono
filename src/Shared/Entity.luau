const Entity = {}

const Players = game:GetService("Players")
const RunService = game:GetService("RunService")
const Types = require(script.Parent.Types)
const Config = require(script.Parent.Config)
const Snapshot = require(script.Parent.Snapshots)
const InterpolationMath = require(script.Parent.InterpolationMath)
const ClientClock = require(script.Parent.Parent.Client.ClientClock)
const Holder = require(script.Parent.Holder)
const Signal = require(script.Parent.Signal)
const Events = require(script.Parent.Events)
const ModelHelper = require(script.Parent.ModelHelper)
const AlignDriver = require(script.Parent.Parent.Client.AlignDriver)
const Velocity = require(script.Parent.Parent.Client.Velocity)
const Warn = require(script.Parent.Warn)
const HumanoidState = require(script.Parent.HumanoidState)
const CFrameLock = require(script.Parent.CFrameLock)

const clientOwned = Holder._clientOwned
const IS_SERVER = RunService:IsServer()
const LOCAL_PLAYER = if IS_SERVER then nil else Players.LocalPlayer

const CHRONO_PRIMARY = "__CHRONO_PRIMARY"
const DELOAD_PARENT = "__CHRONO_DELOAD_PARENT"
const OWNER_SMOOTH_TIME = 0.3
const INTERPOLATION_MODES = { CFRAME = true, ALIGN = true, BULK = true, NONE = true }

const function GetInterpolationFunction(config: Types.EntityConfig): Types.InterpolationFunction
	return config.INTERPOLATION_FUNCTION or InterpolationMath.HermiteCFrame
end
const EVENT_NAMES = {
	Destroying = true,
	NetworkOwnerChanged = true,
	PushedSnapShot = true,
	TickChanged = true,
	DataChanged = true,
	Ticked = true,
	ModelChanged = true,
	LockChanged = true,
}

type Entity = Types.Entity

local READY = false

Config._WaitForLock(function()
	READY = true
end)

const RegisterChange = Holder.RegisterChange

--// Part helpers
const function SafeDestroy(instance: Instance?)
	if instance then
		pcall(instance.Destroy, instance)
	end
end

const function GetPart(self: Types.Entity): BasePart?
	const model = self.model
	if not model then
		return nil
	end
	if model:IsA("BasePart") then
		return model
	end
	if model:IsA("Model") then
		const chronoPrimary = self._chronoPrimary
		if chronoPrimary then
			const primary = model:FindFirstChild(chronoPrimary)
			if primary and primary:IsA("BasePart") then
				return primary
			else
				Warn.low(
					`Chrono primary part {chronoPrimary} not found or not a BasePart in model {model:GetFullName()} for entity id {self.id}. Falling back to default PrimaryPart.`
				)
			end
		end
		const primaryPart = model.PrimaryPart
		if primaryPart then
			return primaryPart
		end
	end
	return nil
end

const function GetRootPart(entity: Entity): BasePart?
	const primaryPart = Entity.GetPrimaryPart(entity)
	if primaryPart and IS_SERVER and entity._lockedCFReplication then
		return CFrameLock.GetLockedRoot(primaryPart)
	end
	return primaryPart
end

const function SetPartCFrame(entity, cframe: CFrame)
	const part = GetRootPart(entity)
	if part then
		part.CFrame = cframe
	end
end

--anchors depending on interpolation mode,config type and ownership
const function UpdateClientAnchor(self: Entity)
	if IS_SERVER or not (self.modelReplicationMode == "CUSTOM" or self._lockedCFReplication) then
		return
	end
	const part = GetPart(self)
	if not part then
		return
	end
	const mode = self._interpolationMode or self.entityConfig.INTERPOLATION_MODE
	const anchored = not self.isContextOwner and mode ~= "ALIGN"
	if anchored and not part.Anchored then
		part.AssemblyLinearVelocity = Vector3.zero
		part.AssemblyAngularVelocity = Vector3.zero
	end
	part.Anchored = anchored
end

--// Events
const function FireEvent(entity: Entity, eventName: string, ...: any)
	const events = entity._events
	if not events then
		return
	end
	const signal = events[eventName]
	if signal then
		signal:Fire(entity, ...)
	end
end

const function GetEvent(self: Entity, eventName: string): Types.Event<any>
	if not EVENT_NAMES[eventName] then
		error(`Chrono: Entity.GetEvent got unknown event "{eventName}"`, 2)
	end
	if not self._events then
		self._events = {}
	end
	const events = self._events :: { [string]: Types.Signal<any, any> }
	if not events[eventName] then
		events[eventName] = Signal.new() :: any
	end
	return events[eventName].Event
end

--// Ownership & clock
-- If buffer is given then it will create a client clock for the entity as well.
const function SetClock(self: Entity, buffer: number | false?)
	if self._clientClock then
		self._clientClock:Destroy()
		self._clientClock = nil
	end
	if buffer == false then
		self._clockBuffer = nil
		buffer = nil
	end
	buffer = buffer or self._clockBuffer
	self._clockBuffer = buffer :: any
	const entityBuffer = buffer or self.entityConfig.BUFFER or 0
	if self.networkOwner or buffer then
		const networkOwner = self.networkOwner
		self._clientClock = ClientClock.new(
			self.entityConfig.TICK_RATE,
			`Entity id: {self.id} plr: {networkOwner and networkOwner.Name or "SERVER"}`,
			entityBuffer,
			networkOwner
		)
	end
end

const function CheckNetworkOwner(self: Entity, prev: Player?)
	self.isContextOwner = self.networkOwner == LOCAL_PLAYER
	const isSameOwner = self.networkOwner == prev
	if not isSameOwner then
		if IS_SERVER then
			self.lastClientClock = nil
			self._halfTime = nil
		else
			self.latestTime = 0
			self.lastClientClock = 0
			self._ownerChangedAt = if self.isContextOwner or not self.registered then nil else os.clock()
			self._ownerSmoothing = nil
			HumanoidState.OnNetworkOwnerChanged(self, prev == LOCAL_PLAYER)
		end
	end
	if IS_SERVER then
		const part = GetPart(self)
		if part then
			const locked = self._lockedCFReplication

			if locked then
				CFrameLock.Unlock(part)
			end
			-- this is done to ensure the network owner is set correctly
			CFrameLock.SafeSetNetworkOwner(part, self.networkOwner)
			if locked then
				-- if it was locked again it could mess up ownership
				CFrameLock.Lock(part)
				const root = GetRootPart(self)
				if root then
					CFrameLock.SafeSetNetworkOwner(root, self.networkOwner)
					-- Anchors the player on the server,
					-- if the player was unanchored then it could cause weird issues
					-- where roblox takes back ownership and sets it to auto.
					root.Anchored = not isSameOwner
				end
			end
		end

		if self.isContextOwner and not self.entityConfig.STORE_SNAPSHOTS then
			self.snapshot = nil
		elseif not self.snapshot then
			self.snapshot = Snapshot(GetInterpolationFunction(self.entityConfig))
		end
	else
		if self.isContextOwner then
			Velocity.Clear(self, GetPart(self))
			AlignDriver.Clear(self)
		end
		const locked = self._lockedCFReplication

		if locked and self.isContextOwner then
			const part = GetPart(self)
			if part then
				CFrameLock.Lock(part)
				self._cfLockFailed = nil
			else
				-- delay the lock this is checked in client/sender::CheckLocker
				self._cfLockFailed = true
			end
			if self._player then
				CFrameLock.Unlock(part)
			end
		end
		UpdateClientAnchor(self)
	end

	if isSameOwner then
		return
	elseif self.snapshot and not IS_SERVER then
		self.snapshot:Clear()
	end

	if not IS_SERVER then
		SetClock(self)
	end

	if prev then
		const ownedEntities = clientOwned[prev]

		if ownedEntities then
			ownedEntities[self] = nil

			Events._Signals.PlayerOwnedRemoved:Fire(prev, self)
		end
	end
	if self.networkOwner then
		const ownedEntities = clientOwned[self.networkOwner]

		if ownedEntities then
			ownedEntities[self] = true

			Events._Signals.PlayerOwnedAdded:Fire(self.networkOwner, self)
		end
	end

	FireEvent(self, "NetworkOwnerChanged", self.networkOwner, prev)
end

const function SetEntityNetworkOwner(self: Entity, player: Player?)
	if player ~= self.networkOwner then
		const prev = self.networkOwner
		RegisterChange(self, "networkOwner", player)
		CheckNetworkOwner(self, prev)
		if not IS_SERVER then
			Entity.Clear(self)
			self._teleport = nil
		end
	end
	self.lastCheckedCFrame = nil
	UpdateClientAnchor(self)
end

--// Model
const function CheckModelReplicationMode(entity: Entity, mode: Types.MODEL_REPLICATION_MODE?): "NATIVE" | "CUSTOM"
	if not mode then
		mode = entity.modelReplicationMode
	end
	if not mode then
		const config = entity.entityConfig
		mode = config.MODEL_REPLICATION_MODE
	end
	mode = (mode :: any):upper()
	if mode ~= "NATIVE" and mode ~= "CUSTOM" and mode ~= "NATIVE_WITH_LOCK" then
		Warn.medium(`Invalid model replication mode {mode} for entity id {entity.id}, defaulting to NATIVE`)
		mode = "NATIVE"
	end
	entity._lockedCFReplication = false
	if mode == "NATIVE_WITH_LOCK" then
		mode = "NATIVE"
		entity._lockedCFReplication = true
	end
	return mode :: any
end

const function SetModel(
	self: Entity,
	model: Model | BasePart | string?,
	modelReplicationMode: Types.MODEL_REPLICATION_MODE?,
	noDestroy: boolean?
): ()
	const wasCustom = self.modelReplicationMode == "CUSTOM"

	if IS_SERVER then
		if self.modelReplicationMode == "NATIVE" and self._lockedCFReplication then
			const part = GetPart(self)
			self._lockedCFReplication = false
			CFrameLock.Unlock(part)
		end
		if not noDestroy then
			SafeDestroy(self.model)
		end
		self.model = nil
	elseif not IS_SERVER and wasCustom then
		SafeDestroy(self.model)
		self.model = nil
	elseif not IS_SERVER and self._lockedCFReplication then
		const part = GetPart(self)
		self._lockedCFReplication = false
		CFrameLock.Unlock(part)
	end
	local modelString
	if type(model) == "string" then
		modelString = model
		model = Config._GetEntityModel(model :: string) :: any
		if model then
			model = (model :: any):Clone()
		end

		if model then
			(model :: any).Parent = workspace
		end
	end
	const _model: Model? = model :: any
	const broadPhase = Config._GetBroadPhase(modelString :: string)

	const replicationMode: "NATIVE" | "CUSTOM" = CheckModelReplicationMode(self, modelReplicationMode)
	self.modelString = modelString
	self.model = _model
	self._renderedVersion = nil

	if IS_SERVER or not self.broadPhase then
		self.broadPhase = broadPhase
	end

	if _model then
		if replicationMode == "CUSTOM" then
			_model.Parent = Holder.GetEntityStorageInstance()
		end

		const chronoPrimary = _model:GetAttribute(CHRONO_PRIMARY)
		if chronoPrimary and type(chronoPrimary) == "string" then
			self._chronoPrimary = chronoPrimary
		end
	end

	self.modelReplicationMode = replicationMode

	--check for restroing a deloaded model
	if not IS_SERVER and _model and replicationMode == "NATIVE" then
		const handle: any = _model:GetAttribute(DELOAD_PARENT)
		if handle ~= nil then
			_model:SetAttribute(DELOAD_PARENT, nil)
			const parent = if typeof(handle) == "InstanceHandle" then handle:Get() else handle
			if _model.Parent == nil and typeof(parent) == "Instance" then
				_model.Parent = parent
			end
		end
	end

	const primaryPart = GetPart(self)
	if _model and not primaryPart then
		const warn = IS_SERVER and Warn.high or Warn.low
		warn(`{_model:GetFullName()} must have a PrimaryPart set for things like autoReplication and movement.`)
	elseif _model and not _model.Archivable then
		Warn.low(
			`{_model:GetFullName()} is not Archivable. It is recommended to set Archivable to true for entity models to prevent potential issues when cloning. Archivable has been set to true automatically.`
		)
		_model.Archivable = true
	end

	if not primaryPart then
		return
	end

	if not self.latestCFrame then
		Entity.SetCFrame(self, primaryPart.CFrame)
	end
	if self.latestCFrame then
		primaryPart.CFrame = self.latestCFrame
	end

	self.modelReplicationMode = Entity.GetModelReplicationType(self) :: any
	if self.modelReplicationMode :: any == "NATIVE_WITH_LOCK" then
		self._lockedCFReplication = true
		self.modelReplicationMode = "NATIVE"
	end
	UpdateClientAnchor(self)
end

--// Construction
function Entity._new(
	entityConfig: string?,
	model: Model | BasePart | string?,
	modelReplicationMode: Types.MODEL_REPLICATION_MODE?,
	initCFrame: CFrame?
): Entity
	local config = Config._GetEntityType(entityConfig)
	if not config then
		Warn.medium(`Entity config {entityConfig} not found. Using DEFAULT config.`)
		config = Config._GetEntityType("DEFAULT")
	end

	-- If the model doesn't exist and there's no init cframe then it won't be able to find a starting cframe
	if initCFrame == nil and typeof(model) == "string" then
		const _model = Config._GetEntityModel(model :: string)
		if _model == false then
			Warn.medium(`Entity's model doesn't exist, initCFrame is required. DEFAULTING to CFrame.new(0, 0, 0)`)
			initCFrame = CFrame.new(0, 0, 0)
		end
	end

	const self: Entity = {
		id = -1,

		registered = false,
		autoUpdatePosition = config.AUTO_UPDATE_POSITION ~= false,
		isContextOwner = false,
		networkOwner = nil,
		latestCFrame = initCFrame,
		paused = false,

		entityConfig = config,
		destroyed = false,

		interpolation = not IS_SERVER and true,
	}

	if LOCAL_PLAYER then
		self.snapshot = Snapshot(GetInterpolationFunction(config))
	end
	SetModel(self, model, modelReplicationMode)
	HumanoidState.Refresh(self, true)
	CheckNetworkOwner(self, nil)

	return self
end

--[=[
	Creates a new Entity instance and registers.

	@param entityConfig The entity configuration name to use. Defaults to "DEFAULT" if not provided or invalid.
	@param model The model to use for the entity. Can be a Model, BasePart, or a string representing a registered model name.
	@param modelReplicationMode The model replication mode to use. Will default of the entity config if not provided.
	@param initCFrame The initial CFrame for the entity. Optional.

	@return The newly created Entity instance.
]=]
function Entity.new(
	entityConfig: string?,
	model: Model | BasePart | string?,
	modelReplicationMode: Types.MODEL_REPLICATION_MODE?,
	initCFrame: CFrame?
): Entity
	if not READY then
		error("Chrono: Entity.new cannot be called until Chrono.Start() is called", 2)
	end
	const self = Entity._new(entityConfig, model, modelReplicationMode, initCFrame)
	Holder.RegisterEntity(self)
	return self
end

const function DefaultDeload(self: Entity, model: (Model | BasePart)?)
	if not model then
		return
	end
	if self.modelReplicationMode == "CUSTOM" then
		SafeDestroy(model)
		return
	end

	if not model.Parent then
		return
	end

	if LOCAL_PLAYER and model == LOCAL_PLAYER.Character then
		return
	end

	const primaryPart = if model:IsA("BasePart") then model else model.PrimaryPart
	if primaryPart then
		primaryPart.CFrame = CFrame.new(0, 10000000, 0)
	end

	const parent = model.Parent
	if parent then
		model:SetAttribute(DELOAD_PARENT, parent);
		(model :: Instance).Parent = nil
	end
end

const function RunDeload(self: Entity, reason: Types.DeloadReason)
	const model = self.model
	if not model or not model.Parent then
		if self.modelReplicationMode == "CUSTOM" then
			SafeDestroy(model)
		end
		return
	end
	const deload = self.entityConfig and self.entityConfig.DELOAD_FUNCTION
	if deload then
		const ok, handled = pcall(deload, self, model, reason)
		if not ok then
			Warn.high("DELOAD_FUNCTION errored for", self, handled)
		elseif handled == true then
			return
		end

		const current = Holder.GetEntityFromId(self.id)
		--edge case in case the deload function yields
		if current and current.model == model then
			return
		end
	end
	DefaultDeload(self, model)
end

function Entity._Load(self: Entity)
	const model = self.model
	if IS_SERVER or self._loaded or self.destroyed or not model or type(model) == "string" then
		return
	end
	self._loaded = true
	const load = self.entityConfig and self.entityConfig.LOAD_FUNCTION
	if load then
		task.spawn(load, self, model)
	end
end

--[=[
	Destroys the entity, unregistering it and cleaning up resources. Does nothing if already destroyed.
]=]
function Entity.Destroy(self: Entity)
	Entity._Deload(self, "DESTROYED")
end

function Entity._Deload(self: Entity, reason: Types.DeloadReason)
	if self.destroyed then
		return
	end
	self.destroyed = true
	FireEvent(self, "Destroying")
	Holder.UnregisterEntity(self)
	if self._clientClock then
		self._clientClock:Destroy()
	end

	const owner = self.networkOwner
	if owner then
		const ownedEntities = clientOwned[owner]
		if ownedEntities and ownedEntities[self] then
			ownedEntities[self] = nil
			Events._Signals.PlayerOwnedRemoved:Fire(owner, self)
		end
	end

	HumanoidState.Stop(self)

	Velocity.Clear(self, GetPart(self))
	AlignDriver.Clear(self)

	if not IS_SERVER then
		if self.modelReplicationMode ~= "CUSTOM" and self._lockedCFReplication then
			const primaryPart = GetPart(self)
			if primaryPart then
				CFrameLock.Unlock(primaryPart)
			end
		end
		if self.entityConfig and self.entityConfig.DELOAD_FUNCTION then
			task.spawn(RunDeload, self, reason)
		else
			RunDeload(self, reason)
		end
	else
		SafeDestroy(self.model)
	end

	for _, signal: Types.Signal<any> in (self._events or {}) :: any do
		signal:DisconnectAll()
	end
	self.model = nil
end

--// Model API
--[=[
	Sets the model for the entity.

	@param model The model to set for the entity. Can be a Model, BasePart, or a string representing a registered model name.
	@param modelReplicationMode The model replication mode to use. Will default to the last used mode or the entity config if not provided.
	@param noDestroy If true, will not destroy the previous model. Defaults to false.
]=]
function Entity.SetModel(
	self: Entity,
	model: Model | BasePart | string?,
	modelReplicationMode: Types.MODEL_REPLICATION_MODE?,
	noDestroy: boolean?
)
	const old = self.model
	const wasLocked = self._lockedCFReplication == true
	SetModel(self, model, modelReplicationMode, noDestroy)
	if IS_SERVER then
		const toReplicate, metaData = ModelHelper.ReadyModelFromRep(self, nil)
		RegisterChange(self, "model", self.model, true, toReplicate or false)
		RegisterChange(self, "_modelMetaData", metaData, true, metaData)
		const locked = self._lockedCFReplication == true
		RegisterChange(self, "_lockedCFReplication", locked, true)
		CheckNetworkOwner(self, self.networkOwner)
		if locked ~= wasLocked then
			FireEvent(self, "LockChanged", locked)
		end
	end
	HumanoidState.Refresh(self, true)
	FireEvent(self, "ModelChanged", self.model, old)
end

--[=[
	Gets the model associated with the entity.

	@return The model associated with the entity.
]=]
function Entity.GetModel(self: Entity): Model | BasePart?
	return self.model
end

--[=[
	Gets the primary part of the entity's model. If the model is a BasePart, returns the model itself.

	@return The primary part of the entity's model, or nil if no model or primary part exists.
]=]
function Entity.GetPrimaryPart(self: Entity): BasePart?
	if self.model then
		return GetPart(self)
	end
	return nil
end

--[=[
	Returns the current model replication type of the entity, which can be "NATIVE", "CUSTOM", or "NATIVE_WITH_LOCK".

]=]
function Entity.GetModelReplicationType(self: Entity): "NATIVE" | "CUSTOM" | "NATIVE_WITH_LOCK"
	local mode = self.modelReplicationMode

	if not mode then
		mode = self.entityConfig.MODEL_REPLICATION_MODE
	end
	if mode == "CUSTOM" then
		return "CUSTOM"
	end
	if self._lockedCFReplication then
		return "NATIVE_WITH_LOCK"
	end
	return "NATIVE"
end

--[=[
	Locks the native server CFrame replication for the entity.

	Only works if the entity's model replication mode is "NATIVE".

	Throws an error if called on the client or if the model replication mode is not "NATIVE".
]=]
function Entity.LockNativeServerCFrameReplication(self: Entity)
	if IS_SERVER then
		if self.modelReplicationMode ~= "NATIVE" then
			error(
				"Chrono: Entity.LockNativeServerCFrameReplication can only be called on NATIVE model replication mode entities",
				2
			)
		end
		if self._lockedCFReplication then
			return
		end
		RegisterChange(self, "_lockedCFReplication", true)

		CheckNetworkOwner(self, self.networkOwner)

		FireEvent(self, "LockChanged", true)
	else
		error("Chrono: Entity.LockNativeServerCFrameReplication can only be called on the server", 2)
	end
end

--[=[
	Unlocks the native server CFrame replication for the entity.

	Only works if the entity's model replication mode is "NATIVE".

	Throws an error if called on the client or if the model replication mode is not "NATIVE".
]=]
function Entity.UnlockNativeServerCFrameReplication(self: Entity)
	if IS_SERVER then
		if self.modelReplicationMode ~= "NATIVE" then
			error(
				"Chrono: Entity.UnlockNativeServerCFrameReplication can only be called on NATIVE model replication mode entities",
				2
			)
		end
		if not self._lockedCFReplication then
			return
		end
		RegisterChange(self, "_lockedCFReplication", false)
		const part = GetPart(self)
		CFrameLock.Unlock(part)
		CheckNetworkOwner(self, self.networkOwner)
		FireEvent(self, "LockChanged", false)
	else
		error("Chrono: Entity.UnlockNativeServerCFrameReplication can only be called on the server", 2)
	end
end

--// CFrame & snapshots
@native
const function PushSnapshot(self: Entity, time: number, value: CFrame, velocity: Vector3?, stopped: boolean?): boolean
	const snapshot = self.snapshot
	const newer = not self.latestTime or time > self.latestTime
	if newer then
		self.latestTime = time
		self.latestCFrame = value
	end
	if snapshot then
		const latest = snapshot:GetLatest()
		if not IS_SERVER and newer and latest and time - latest.t < 5 and not self.isContextOwner then
			const targetTime = Entity.GetTargetRenderTime(self)
			if math.abs(targetTime - latest.t) > 5 then
				snapshot:Clear()
				Warn.low(`Clearing Snapshot due to large time difference`)
			end
		end
		const baseTickRate = self.entityConfig.TICK_RATE
		const tickrate = if self.isHalfTicked then baseTickRate * 2 else baseTickRate
		-- for 2.3.0+ velocity calculation is done in the snapshot rather here
		snapshot:PushWithCheck(time, value, velocity, tickrate, stopped)
	end
	FireEvent(self, "PushedSnapShot", time, value, newer)
	return newer
end

--[=[
	Pushes a new CFrame value into the entity's snapshot.

	@param time The time associated with the CFrame value.
	@param value The CFrame value to push.
	@param velocity Optional velocity to push with the snapshot. If not provided, will be calculated based on the latest snapshot value.

	@return Whether the pushed value is the newest.
]=]
function Entity.Push(self: Entity, time: number, value: CFrame, velocity: Vector3?): boolean
	if type(time) ~= "number" or time ~= time then
		error(`Chrono: Entity.Push expected time to be a number, got {if time ~= time then "NaN" else typeof(time)}`, 2)
	end
	if typeof(value) ~= "CFrame" then
		error(`Chrono: Entity.Push expected value to be a CFrame, got {typeof(value)}`, 2)
	end
	return PushSnapshot(self, time, value, velocity)
end

-- pushes a stopped snapshot
function Entity._PushStopped(self: Entity, time: number, value: CFrame): boolean
	return PushSnapshot(self, time, value, nil, true)
end

-- Records a replicated change for stop events
function Entity._RecordMove(self: Entity, step: Vector3, gap: number)
	if gap > 1 then
		const lastStep = self._lastStep
		const repeats = lastStep ~= nil
			and vector.magnitude((step - lastStep) :: any) < vector.magnitude(lastStep :: any) * 0.25
		self._pausedSteps = if repeats then (self._pausedSteps or 0) + 1 else 0
	end
	self._stopAfter = if (self._pausedSteps or 0) >= 2 then gap + 1 else nil
	self._lastStep = step
	self._idleTicks = 0
end

--[=[
	Gets the CFrame value at a specific time from the entity's snapshot.

	@param time The time to get the CFrame value for.

	@return The CFrame value at the specified time, or the latest CFrame (can be nil) if no snapshot exists.
]=]
function Entity.GetAt(self: Entity, time: number): CFrame?
	const snapshot = self.snapshot
	if snapshot then
		return snapshot:GetAt(time) or self.latestCFrame
	else
		const latestTime = self.latestTime
		if
			IS_SERVER
			and self.networkOwner == nil
			and not self.entityConfig.STORE_SNAPSHOTS
			and latestTime
			and time > 0
			and time < latestTime
			and Config._GetConfig("WARNING_SEVERITY") == "LOW"
		then
			Warn.low(
				`Chrono: Entity.GetAt cannot rewind entity {self.id} because its history is disabled. `
					.. `Enable STORE_SNAPSHOTS for type "{self.entityConfig.NAME}". Returning latestCFrame.`
			)
		end
		return self.latestCFrame
	end
end

function Entity._ApplyOwnerSmoothing(self: Entity, cframe: CFrame): CFrame
	const smoothing = self._ownerSmoothing
	if not smoothing then
		return cframe
	end
	const left = 1 - (os.clock() - smoothing.start) / OWNER_SMOOTH_TIME
	if left <= 0 then
		self._ownerSmoothing = nil
		return cframe
	end
	return CFrame.new(cframe.Position + smoothing.offset * left)
		* CFrame.identity:Lerp(smoothing.rotation, left)
		* cframe.Rotation
end

const function GetClock(self: Entity): Types.ClientClock?
	if self._clientClock then
		return self._clientClock
	end
	const clocks = self.entityConfig.CLIENT_CLOCK
	if not clocks then
		return nil
	end
	return self.isHalfTicked and clocks.HALF or clocks.NORMAL
end

--[=[
	Gets the entity's client clock. First checks _clientClock then falls back to entity config

	@return The client clock, or nil if no clock is available
]=]
function Entity.GetClock(self: Entity): Types.ClientClock?
	return GetClock(self)
end

--[=[
	Gets the target render time from the entity's client clock, minus its render offset.

	@return The target render time, or -1 if no clock is available.
]=]
function Entity.GetTargetRenderTime(self: Entity): number
	const clock = GetClock(self)
	if not clock then
		return -1
	end
	return clock:GetTargetRenderTime() - (self._renderOffset or 0)
end

--[=[
	Client only. Draws the entity this many seconds back.

	@param seconds Seconds to draw behind the clock, 0 or more.
]=]
function Entity.SetRenderOffset(self: Entity, seconds: number?)
	if IS_SERVER then
		error("Chrono: Entity.SetRenderOffset can only be called on the client", 2)
	end
	if seconds ~= nil and (type(seconds) ~= "number" or seconds ~= seconds or seconds < 0 or seconds == math.huge) then
		error(`Chrono: Entity.SetRenderOffset expected a number of 0 or more, got {seconds}`, 2)
	end
	self._renderOffset = if seconds == 0 then nil else seconds
	self._renderedVersion = nil
end

--[=[
	Gets the current CFrame of the entity.

	@return The current CFrame of the entity.
]=]
function Entity.GetCFrame(self: Entity): CFrame?
	const part = GetPart(self)
	return self.latestCFrame or (part and part.CFrame)
end

--[=[
	Sets the current CFrame of the entity and locks the snapshot to the new time.

	@param cframe The CFrame to set for the entity.
]=]
function Entity.SetCFrame(self: Entity, cframe: CFrame)
	if typeof(cframe) ~= "CFrame" then
		error(`Chrono: Entity.SetCFrame expected a CFrame, got {typeof(cframe)}`, 2)
	end
	const latestTime = (self.latestTime or 0) + 0.00002
	if Config.FLAGS.SET_CFRAME_FIX then
		if IS_SERVER or self.networkOwner then
			self._teleport = os.clock()
		end
		if not IS_SERVER and not self.isContextOwner then
			Entity.Clear(self)
		end
	end

	self._ownerChangedAt = nil
	self._ownerSmoothing = nil
	if self.snapshot and Config.FLAGS.FIX_TELEPORT_JITTER then
		self.snapshot.lockedTime = latestTime
	end
	PushSnapshot(self, latestTime, cframe)
	RegisterChange(self, "latestCFrame", cframe, true)

	if self.isContextOwner or not IS_SERVER then
		SetPartCFrame(self, cframe)
	end
end

--[=[
	Clears the entity's snapshot and latest CFrame/time.
]=]
function Entity.Clear(self: Entity)
	const snapshot = self.snapshot
	self.latestTime = nil
	self.lastClientClock = nil
	if snapshot then
		snapshot:Clear()
	end
end

--[=[
	Sets whether the entity should auto update its position to the model's primary part CFrame.

	@param autoUpdate Whether to auto update the entity's position.
]=]
function Entity.SetAutoUpdatePos(self: Entity, autoUpdate: boolean)
	RegisterChange(self, "autoUpdatePosition", autoUpdate)
end

--// Ownership API
--[=[
	Sets the network owner of the entity. Can only be called on the server.

	@param player The player to set as the network owner. If nil, will clear the network owner.
]=]
function Entity.SetNetworkOwner(self: Entity, player: Player?)
	if IS_SERVER and player ~= self.networkOwner then
		SetEntityNetworkOwner(self, player)
		RegisterChange(self, "isHalfTicked", self.isHalfTicked, true)
	elseif not IS_SERVER then
		error("Chrono: Entity.SetNetworkOwner can only be called on the server", 2)
	end
end

function Entity.SyncOwnerShip(self: Entity)
	CheckNetworkOwner(self, self.networkOwner)
end

--// Config, clock & interpolation
--[=[
	Sets the entity configuration for the entity.

	@param entityConfig The entity configuration name to set.
]=]
function Entity.SetConfig(self: Entity, entityConfig: string)
	local config = Config._GetEntityType(entityConfig)
	if not config then
		Warn.medium(`Entity config {entityConfig} not found. Using Default config.`)
		config = Config._GetEntityType("DEFAULT")
	end
	RegisterChange(self, "entityConfig", config, false, config.NAME)
	self._renderedVersion = nil
	HumanoidState.Refresh(self)
	if self.snapshot then
		self.snapshot.Lerp = GetInterpolationFunction(config)
	end
	if IS_SERVER then
		if self.isContextOwner then
			if not config.STORE_SNAPSHOTS then
				self.snapshot = nil
			elseif not self.snapshot then
				self.snapshot = Snapshot(GetInterpolationFunction(config))
			end
		end
		return
	end
	Velocity.Clear(self, GetPart(self))
	UpdateClientAnchor(self)
	const clientClock = self._clientClock
	if clientClock then
		const tickRate = config.TICK_RATE
		clientClock._baseTickRate = tickRate
		clientClock:SetTickRate(if self.isHalfTicked then tickRate * 2 else tickRate)
		clientClock:UpdateBuffer(self._clockBuffer or config.BUFFER or 0)
	else
		SetClock(self)
	end
end

--[=[
	Gets the name of the entity's type.

	@return The entity type name, such as "DEFAULT" or "PLAYER".
]=]
function Entity.GetEntityType(self: Entity): string
	return self.entityConfig.NAME
end

--[=[
	Sets the client clock buffer for the entity.

	@param buffer? The buffer to set for the client clock. If nil, will use the entity config's buffer.
]=]
function Entity.SetClockBuffer(self: Entity, buffer: number?)
	if IS_SERVER then
		error("Chrono: Entity.SetClockBuffer can only be called on the client", 2)
	end
	const clientClock = self._clientClock
	if clientClock and (self.networkOwner or buffer ~= nil) then
		self._clockBuffer = buffer
		clientClock:UpdateBuffer(buffer or self.entityConfig.BUFFER or 0)
		return
	end

	const sharedClocks = self.entityConfig.CLIENT_CLOCK
	const sharedClock = sharedClocks and (self.isHalfTicked and sharedClocks.HALF or sharedClocks.NORMAL)
	SetClock(self, buffer ~= nil and buffer or false)

	const newClock = self._clientClock
	if newClock and not self.networkOwner and sharedClock and sharedClock.lastClockAt then
		newClock.lastClockAt = sharedClock.lastClockAt
		newClock.lastClockDuration = sharedClock.lastClockDuration
		newClock.renderAt = sharedClock.renderAt
	end
end

--[=[
	Switches how the client applies interpolated transforms to this entity.

	@param mode "CFRAME", "ALIGN", "BULK" or "NONE". Function modes can only be set in the entity type.
]=]
function Entity.SetInterpolationMode(self: Entity, mode: Types.INTERPOLATION_MODE)
	if mode and not INTERPOLATION_MODES[mode] then
		error(
			`Chrono: Entity.SetInterpolationMode expected "CFRAME", "ALIGN", "BULK" or "NONE", got {tostring(mode)}`,
			2
		)
	end
	RegisterChange(self, "_interpolationMode", mode)
	self._renderedVersion = nil

	Velocity.Clear(self, GetPart(self))
	if mode == "ALIGN" then
		HumanoidState.Refresh(self, true)
	else
		HumanoidState.Stop(self)
		AlignDriver.Clear(self)
	end
	UpdateClientAnchor(self)
end

--[=[
	Sets the broad phase vector for the entity.

	@param broadPhase The broad phase vector to set.
]=]
function Entity.SetBroadPhase(self: Entity, broadPhase: vector?)
	RegisterChange(self, "broadPhase", broadPhase)
end

function Entity._SetTickMode(self: Entity, isHalfTicked: boolean?)
	if self.isHalfTicked == isHalfTicked then
		return
	end
	if not self.isContextOwner then
		RegisterChange(self, "isHalfTicked", isHalfTicked)
	else
		self.isHalfTicked = isHalfTicked
	end
	FireEvent(self, "TickChanged", isHalfTicked == nil and "NONE" or if isHalfTicked then "HALF" else "NORMAL")
end

--// Data & replication state
--[=[
	Gets the user associated data with the entity.

	@return The data associated with the entity.
]=]
function Entity.GetData(self: Entity): any
	return self._data
end

--[=[
	Sets the user associated data with the entity.

	@param data The data to associate with the entity.
]=]
function Entity.SetData(self: Entity, data: any)
	RegisterChange(self, "_data", data, true)
	FireEvent(self, "DataChanged", data)
end

--[=[
	Pauses replication for the entity.
]=]
function Entity.PauseReplication(self: Entity)
	RegisterChange(self, "paused", true)
end

--[=[
	Resumes replication for the entity.
]=]
function Entity.ResumeReplication(self: Entity)
	RegisterChange(self, "paused", false)
end

--// Mounting
--[=[
	Sets the mount of the entity.

	@param parent The parent entity to mount to. If nil, will clear the mount.
	@param offset The CFrame offset from the parent entity.
]=]
function Entity.SetMount(self: Entity, parent: Entity?, offset: CFrame?)
	if not IS_SERVER then
		error("Chrono: Entity.SetMount can only be called on the server", 2)
	end

	if parent == nil then
		return Entity.ClearMount(self)
	end

	if self == parent then
		error("Chrono: Entity.SetMount cannot mount an entity to itself", 2)
	end

	if not parent.registered then
		error("Chrono: Entity.SetMount parent entity must be registered before mounting", 2)
	end

	RegisterChange(self, "mountParentId", parent.id)
	RegisterChange(self, "mountOffset", offset)
	Events._Signals.EntityMountChanged:Fire(self, parent.id)
end

--[=[
	Clears the mount of the entity.
]=]
function Entity.ClearMount(self: Entity)
	if not IS_SERVER then
		error("Chrono: Entity.ClearMount can only be called on the server", 2)
	end
	if not self.mountParentId then
		return
	end

	RegisterChange(self, "mountParentId", nil)
	RegisterChange(self, "mountOffset", nil)
	Events._Signals.EntityMountChanged:Fire(self, nil)
end

--[=[
	Gets the mount root of the entity and the offset from the root.

	@return The mount root, or the entity itself if it isn't mounted, and the offset or an empty cf.
]=]
function Entity.GetMountRoot(self: Entity): (Entity, CFrame)
	if not self.mountParentId then
		return self, CFrame.identity
	end
	local current: Entity = self
	local offset = CFrame.identity
	const seen: { [Entity]: true } = {}
	while current.mountParentId do
		seen[current] = true
		const parent = Holder.GetEntityFromId(current.mountParentId)
		if not parent or parent.destroyed then
			break
		end
		offset = (current.mountOffset or CFrame.identity) * offset
		current = parent
		if seen[current] then
			break -- cycle
		end
	end
	return current, offset
end

--// Events API
--[=[
	Gets the event signal for the specified event name.

	@param eventName The name of the event to get.

	@return The event signal associated with the specified event name.
]=]
Entity.GetEvent = (GetEvent :: any) :: ((
	self: Entity,
	eventName: "Destroying"
) -> Types.Event<(entity: Entity) -> (), Entity>) & ((
	self: Entity,
	eventName: "NetworkOwnerChanged"
) -> Types.Event<(entity: Entity, newOwner: Player?, prevOwner: Player?) -> (), Entity, Player?, Player?>) & ((
	self: Entity,
	eventName: "PushedSnapShot"
) -> Types.Event<
	(entity: Entity, time: number, value: CFrame, isNewest: boolean) -> (),
	Entity,
	number,
	CFrame,
	boolean
>) & ((
	self: Entity,
	eventName: "TickChanged"
) -> Types.Event<(entity: Entity, newTickType: "NONE" | "HALF" | "NORMAL") -> (), Entity, string>) & ((
	self: Entity,
	eventName: "DataChanged"
) -> Types.Event<(entity: Entity, data: any) -> (), Entity, any>) & ((
	self: Entity,
	eventName: "Ticked"
) -> Types.Event<(entity: Entity, dt: number) -> (), Entity, number>) & ((
	self: Entity,
	eventName: "ModelChanged"
) -> Types.Event<
	(entity: Entity, newModel: Model | BasePart?, oldModel: Model | BasePart?) -> (),
	Entity,
	Model | BasePart?,
	Model | BasePart?
>) & ((
	self: Entity,
	eventName: "LockChanged"
) -> Types.Event<(entity: Entity, isLocked: boolean) -> (), Entity, boolean>)

--// Internal
local function register(player: Player)
	if not clientOwned[player] then
		clientOwned[player] = {}
	end
end
Players.PlayerAdded:Connect(register)

for _, player in Players:GetPlayers() do
	register(player)
end

if Players.LocalPlayer then
	register(Players.LocalPlayer)
end

Players.PlayerRemoving:Connect(function(player)
	clientOwned[player] = nil
end)

Entity._FireEvent = FireEvent
Entity._Push = PushSnapshot

Entity._GetPart = GetPart
Entity._SetPartCFrame = SetPartCFrame
Entity._GetRootPart = GetRootPart
Entity._LockPartPhysicsReplication = CFrameLock.Lock
Entity._UnlockPartPhysicsReplication = CFrameLock.Unlock
Entity._UpdateClockBuffer = SetClock
Entity._SetHumanoidState = HumanoidState.SetState
Entity._SetHumanoidDisabledStates = HumanoidState.SetDisabledStates
Entity._SetEntityNetworkOwner = SetEntityNetworkOwner

return Entity
