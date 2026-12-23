export type SnapshotData<Value = CFrame, Velocity = Vector3> = {
	t: number,
	value: Value,
	velocity: Velocity,
}

--// FX is the function template for the events.
export type Signal<fx, T...> = {
	Fire: (self: any, T...) -> (),
	DisconnectAll: (self: any) -> (),
	HasListeners: (self: any) -> boolean,
	Event: Event<fx, T...>,
	_binCleanup: (self: any) -> (),
}

export type ClientEntitiesStats = {
	id: number,
	entity: Entity,
	networkOwner: Player?,
	isCharacter: boolean,
	config: string,
	lastReceivedTime: number?,
	lastReplicatedTime: number?,

	averageLatency: number?,
	targetTime: number?,
	deviation: number?,
	bufferedTime: number?,
	currentPosition: Vector3?,
	snapshots: { SnapshotData<CFrame, Vector3> },
}

export type ServerEntitiesStats = {
	id: number,
	isPaused: boolean,
	networkOwner: Player?,
	isCharacter: boolean,
	config: string,
	tickRate: number?,
	lastTicked: number?,
	lastPosition: Vector3?,
	modelType: MODEL_REPLICATION_MODE?,
	interpolationMode: INTERPOLATION_MODE?,
}
export type Connection = {
	Disconnect: (self: any) -> (),
	Connected: boolean,
	_binCleanup: (self: any) -> (),
}

export type Event<fx, T...> = {
	Connect: (self: any, FN: fx, defer: boolean?) -> Connection,
	Once: (self: any, FN: fx, defer: boolean?) -> Connection,
	Wait: (self: any, defer: boolean?) -> T...,
	_binCleanup: () -> (),
}

export type Snapshot<Value, Velocity> = {
	cache: { SnapshotData<Value, Velocity> },
	head: number,
	count: number,
	lockedTime: number,
	peakSpeed: number,
	stoppedAt: number?, -- time of the newest snapshot if it is where the entity stopped
	version: number, -- bumped on every change to the stored snapshots
	Lerp: (from: Value, to: Value, v0: Velocity, v1: Velocity, t: number, dt: number) -> Value,

	Push: (self: Snapshot<Value, Velocity>, t: number, value: Value, velocity: Velocity) -> (),
	PushWithCheck: (
		self: Snapshot<Value, Velocity>,
		t: number,
		value: Value,
		velocity: Velocity?,
		tickrate: number,
		stopped: boolean?
	) -> (),

	GetLatest: (self: Snapshot<Value, Velocity>) -> SnapshotData<Value, Velocity>?,
	GetAt: (self: Snapshot<Value, Velocity>, t: number, bypassLock: boolean?) -> Value?,
	Clear: (self: Snapshot<Value, Velocity>) -> (),
}

export type PlayerEntityHolder = {
	PLAYER: Player,
	HALF: { Entity },
	NORMAL: { Entity },
	REPLICATED: { [Entity]: true },
	EntityAdded: Signal<(Entity) -> (), Entity>,
	EntityRemoving: Signal<(Entity) -> (), Entity>,
	_position: vector,
	_passPosition: vector?, -- where they were when the current grid pass started
	_states: { [Entity]: boolean }, -- true if it is in NORMAL, false if it is in HALF
	_indexes: { [Entity]: number },
	_pending: { [Entity]: true },
}

export type EntityGridState = {
	normalCount: number,
	halfCount: number,
	addedFrame: number?,
	nearby: { PlayerEntityHolder },

	holders: { PlayerEntityHolder }?,
	normalTickDistance: number?,
	halfTickDistance: number?,
	owner: Player?,
	leavesRange: boolean?,
}

export type MODEL_REPLICATION_MODE = "NATIVE" | "NATIVE_WITH_LOCK" | "CUSTOM"

export type INTERPOLATION_MODE = "CFRAME" | "ALIGN" | "BULK" | "NONE"

export type ESTIMATE_VELOCITY = "NONE" | "LINEAR" | "ANGULAR" | "BOTH"

export type VelocityState = {
	cframe: CFrame,
	time: number,
	linear: Vector3,
	angular: Vector3,
}

export type InterpolationModeFunction = (
	entity: Entity,
	part: BasePart,
	cframe: CFrame,
	renderTime: number,
	linearVelocity: Vector3?, -- set when ESTIMATE_VELOCITY isn't NONE
	angularVelocity: Vector3? -- set when ESTIMATE_VELOCITY isn't NONE
) -> boolean?

export type DeloadReason = "DESTROYED" | "OUT_OF_RANGE"
export type DeloadFunction = (entity: Entity, model: Model | BasePart?, reason: DeloadReason) -> boolean?
export type LoadFunction = (entity: Entity, model: Model | BasePart) -> ()

export type InterpolationFunction = (
	from: CFrame,
	to: CFrame,
	v0: Vector3,
	v1: Vector3,
	t: number,
	dt: number
) -> CFrame

export type AlignDriver = {
	part: BasePart,
	container: Camera,
	driverPart: BasePart,
	targetPart: BasePart,
	alignPosition: AlignPosition,
	alignOrientation: AlignOrientation,
	velocity: Vector3?,
	angularVelocity: Vector3?,
	velocityMode: ESTIMATE_VELOCITY?, -- ESTIMATE_VELOCITY, nil when off
}

export type EntityConfig = {
	NAME: string,
	ticker: Ticker?, -- server only, available after Start
	CLIENT_CLOCK: {
		NORMAL: ClientClock?,
		HALF: ClientClock?,
	}?,

	BUFFER: number,
	TICK_RATE: number,
	FULL_ROTATION: boolean?, -- defaults to false
	AUTO_UPDATE_POSITION: boolean?, -- defaults to true
	STORE_SNAPSHOTS: boolean?, -- defaults to false
	MODEL_REPLICATION_MODE: MODEL_REPLICATION_MODE?,
	NORMAL_TICK_DISTANCE: number?,
	HALF_TICK_DISTANCE: number?,
	HALF_TICK_MARGIN: number?, -- defaults to 0
	CUSTOM_INTERPOLATION: boolean?,
	ASSEMBLY_ROOT_PART_CHECK: boolean?,
	INTERPOLATION_MODE: (INTERPOLATION_MODE | InterpolationModeFunction)?, -- defaults to DEFAULT_INTERPOLATION_MODE
	INTERPOLATION_FUNCTION: InterpolationFunction?, -- nil uses Hermite position + CFrame:Lerp rotation
	ESTIMATE_VELOCITY: ESTIMATE_VELOCITY?, -- defaults to "NONE"
	DELOAD_FUNCTION: DeloadFunction?, -- nil uses the default deload behavior
	LOAD_FUNCTION: LoadFunction?,
	UpdateBuffer: (self: EntityConfig, buffer: number) -> ()?,
}

export type EntityConfigInput = {
	BUFFER: number,
	TICK_RATE: number,
	FULL_ROTATION: boolean?,
	AUTO_UPDATE_POSITION: boolean?, -- If false have to manually call Entity.push
	STORE_SNAPSHOTS: boolean?, -- Should snapshots be stored on the server. Excludes client owned
	MODEL_REPLICATION_MODE: MODEL_REPLICATION_MODE?,
	ASSEMBLY_ROOT_PART_CHECK: boolean?, -- If true, will check if the primary part is the root part of the model or inside the model.

	NORMAL_TICK_DISTANCE: number?,
	HALF_TICK_DISTANCE: number?,
	HALF_TICK_MARGIN: number?, -- Studs past HALF_TICK_DISTANCE an entity a player already has stays replicated
	CUSTOM_INTERPOLATION: boolean?,
	INTERPOLATION_MODE: (INTERPOLATION_MODE | InterpolationModeFunction)?, -- "CFRAME" sets CFrame directly, "BULK" batches it with BulkMoveTo, "ALIGN" drives AlignPosition/AlignOrientation, or a function
	INTERPOLATION_FUNCTION: InterpolationFunction?, -- Interpolates between two snapshots.
	ESTIMATE_VELOCITY: ESTIMATE_VELOCITY?,
	DELOAD_FUNCTION: DeloadFunction?, -- Client only. Return true to skip the default deload behavior.
	LOAD_FUNCTION: LoadFunction?, -- Client only. Runs once when the entity first has a model.
	-- Might consider giving a config level replication rules instead of just entity
}

export type Ticker = {
	isHalf: boolean,
	tickRate: number,
	tickHalfRate: number,
	lastTicked: number,
	_nextTick: number, -- os.clock() of the next scheduled tick
	tickedFrame: number,
	objects: { Entity },
	Ticked: Event<(ticker: Ticker, dt: number) -> (), Ticker, number>,
	_tickedSignal: Signal<(ticker: Ticker, dt: number) -> (), Ticker, number>,
	config: EntityConfig,
	dt: number,
	halfdt: number,
}

export type InterpolationBuffer = {
	init: boolean,
	averageLatency: number,
	deviation: number,
	lastLatency: number,
	lastSendTime: number?,
	maxSendGap: number,
	idle: boolean,
	clientClock: ClientClock,
}

export type ClientClock = {
	name: string,
	lastClockAt: number?,
	lastClockDuration: number,
	renderAt: number?,
	tickRate: number,
	_baseTickRate: number,
	_owner: Player?,
	buffer: InterpolationBuffer?,
	bufferConst: number?,

	Clear: (self: ClientClock) -> (),
	GetTargetRenderTime: (self: ClientClock) -> number,
	GetEstimatedServerTime: (self: ClientClock) -> number,
	OnSnapShot: (self: ClientClock, currentTime: number) -> (),
	OnStop: (self: ClientClock, stopTime: number) -> (),
	Refresh: (self: ClientClock, currentTime: number) -> boolean,
	SetTickRate: (self: ClientClock, tickRate: number) -> (),
	UpdateBuffer: (self: ClientClock, time: number?) -> (),
	Destroy: (self: ClientClock) -> (),
}

export type ReplicationRule = {}

export type EntityReceivePacket = {
	id: number,
	_player: Player?,
	networkOwner: Player?,
	time: number,
	cframe: CFrame,
	config: string?,
	model: string | Model | BasePart | InstanceHandle?,
	_modelMetaData: string?,
	paused: boolean?,
	autoUpdatePosition: boolean?,
	isHalfTicked: boolean?,
	_data: any,
	mountParentId: number?,
	mountOffset: CFrame?,
	broadPhase: vector?,
	_lockedCFReplication: boolean?,
	_interpolationMode: INTERPOLATION_MODE?,
	_humanoidState: number?,
	_humanoidDisabledStates: number?,
}

export type Entity = {
	-- Identity
	id: number,
	_lastId: number?, -- id before it was released
	entityConfig: EntityConfig, -- defaults to DEFAULT config
	registered: boolean,
	destroyed: boolean,
	paused: boolean,
	_data: any,
	_events: { [string]: Signal<any, any> }?,
	_changes: { { string | any } }?, -- (Server) field changes queued for this frame

	-- Ownership
	networkOwner: Player?,
	isContextOwner: boolean, -- true if this machine owns it
	_player: Player?, -- set when the entity is a player's character

	-- Model
	model: Model | BasePart?,
	modelString: string?,
	modelReplicationMode: "NATIVE" | "CUSTOM"?,
	_chronoPrimary: string?,
	_modelHandle: InstanceHandle?, -- (Client) resolves NATIVE models that stream in late
	_modelMetaData: string?, -- (Client) fallback for _modelHandle if InstanceHandle:Get() fails (SEND_LEGACY_MODEL_DATA)
	_loaded: boolean?, -- (Client) LOAD_FUNCTION has run
	_lockedCFReplication: boolean?,
	_cfLockFailed: boolean?, -- (Client) retry the lock once the part exists
	broadPhase: vector?,

	-- CFrame & snapshots
	snapshot: Snapshot<CFrame, Vector3>?,
	latestCFrame: CFrame?,
	latestTime: number?,
	lastCheckedCFrame: CFrame?,
	lastReplicatedTime: number?,
	_nextSend: number?, -- os.clock() of the owner's next scheduled send check (client)
	_lastCheck: number?, -- os.clock() of the owner's last send check (client)
	lastClientClock: number?,
	_teleport: number?,

	-- Ticking (Server)
	autoUpdatePosition: boolean,
	replicationRules: { ReplicationRule }?,
	isHalfTicked: boolean?,
	_ticker: Ticker?,
	_tickerIndex: number?,
	cframeBuffer: buffer?, -- serialized cframe to send this frame
	_idleTicks: number?, -- ticks in a row with no change
	_stopAfter: number?, -- unchanged ticks before a pause counts as a stop (1 if nil)
	_lastStep: Vector3?,
	_pausedSteps: number?, -- changes in a row that came after a pause and repeated the step before
	_halfBuffer: buffer?, -- serialized cframe for half rate
	arriveFrame: number?, -- tick a client owned update arrived on
	_halfTime: number?, -- owner timestamp of the last update relayed at half rate
	_grid: EntityGridState?,

	-- Interpolation (Client)
	interpolation: boolean,
	_interpolationMode: INTERPOLATION_MODE?,
	_alignDriver: AlignDriver?,
	_velocity: VelocityState?, -- velocity estimate (ESTIMATE_VELOCITY and ALIGN)
	_clockBuffer: number?, -- per entity buffer override from SetClockBuffer
	_clientClock: ClientClock?, -- own clock for player owned or custom buffered entities
	_ownerChangedAt: number?, -- time when owner changed
	_ownerSmoothing: { offset: Vector3, rotation: CFrame, start: number }?,
	_renderedVersion: number?, -- (Client) snapshot version whose final CFrame has been drawn
	_renderOffset: number?, -- (Client) seconds drawn behind the clock, from SetRenderOffset
	_renderedCFrame: CFrame?, -- (Client) the CFrame drawn for _renderedVersion
	_outofBroadPhaseTick: number?,

	-- Humanoid state replication
	_humanoidState: number?,
	_humanoidDisabledStates: number?,
	_ownDisabledStates: number?,
	_ownStatesHumanoid: Humanoid?, -- the humanoid _ownDisabledStates was read from
	_humanoidStateConn: RBXScriptConnection?,
	_humanoidStateEnabledConn: RBXScriptConnection?,

	-- Mounting
	mountParentId: number?,
	mountOffset: CFrame?,
}

return nil
