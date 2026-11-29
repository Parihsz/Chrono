const Shared = script.Parent.Parent.Shared

const RunService = game:GetService("RunService")

const Ticker = require(Shared.Ticker)
const Warn = require(Shared.Warn)
const ApplyMounts = require(script.Parent.Parent.Shared.ApplyMounts)
const AlignDriver = require(script.Parent.AlignDriver)
const Velocity = require(script.Parent.Velocity)
const RenderCache = require(script.Parent.ClientClock)
const ModelResolver = require(script.Parent.ModelResolver)
const Entity = require(Shared.Entity)
const Holder = require(Shared.Holder)
const Config = require(Shared.Config)
const Types = require(Shared.Types)
const Sender = require(script.Parent.Sender)
const Frustum = require(script.Parent.Frustum)
const UpdateEntityStats = require(script.Parent.EntityStats)
const Stats = require(Shared.Stats).CLIENT

const CLIENT_CLOCK_SYNC_RATE = 15 -- should be fine having lower then server
const MAX_OWNER_SMOOTH_DELAY = 2 -- seconds after an ownership change
require(script.Parent.Player)
require(script.Parent.Receiver)

const idMap = Holder.idMap

local TotalInterpolationTime = 0
local AmtInterpolations = 0

local CheckedThisFrame = 0
local MovedThisFrame = 0

local LastClockUpdate = os.clock()

type Mode = Types.INTERPOLATION_MODE | Types.InterpolationModeFunction

local bulkParts: { BasePart } = {}
local bulkCFrames: { CFrame } = {}

const function GetMode(entity: Types.Entity): Mode?
	const config = entity.entityConfig
	const mode: Mode? = entity._interpolationMode or config.INTERPOLATION_MODE

	if not mode or not entity.interpolation or config.CUSTOM_INTERPOLATION or mode == "NONE" then
		return nil
	end
	return mode
end

const function CanInterpolate(entity: Types.Entity, primaryPart: BasePart): boolean
	if entity.isContextOwner then
		return false
	end

	if entity.entityConfig.ASSEMBLY_ROOT_PART_CHECK and not entity._alignDriver then
		if primaryPart.AssemblyRootPart ~= primaryPart then
			Warn.low(
				"Primary part for entity "
					.. entity.id
					.. " is not the assembly root part. Skipping interpolation for this entity."
			)
			return false
		end
	end

	if Frustum.IsThrottled(entity) then
		return false
	end

	if not entity.snapshot then
		Warn.medium("No snapshot for entity", entity)
		return false
	end
	return true
end

const function NeedsInterpolation(entity: Types.Entity): boolean
	const renderedVersion = entity._renderedVersion
	if renderedVersion == nil then
		return true
	end
	const snapshot = entity.snapshot
	-- something else may have moved the part since it was drawn settled
	const primaryPart = Entity.GetPrimaryPart(entity)
	if
		snapshot
		and snapshot.version == renderedVersion
		and not entity._ownerChangedAt
		and primaryPart
		and primaryPart.CFrame == entity._renderedCFrame
	then
		return false
	end
	entity._renderedVersion = nil
	return true
end

const function IsSettled(entity: Types.Entity, snapshot: Types.Snapshot<CFrame, Vector3>, targetTime: number): boolean
	const latest = snapshot:GetLatest()
	return latest ~= nil and targetTime >= latest.t and not entity._ownerSmoothing
end

const function MarkRendered(
	entity: Types.Entity,
	snapshot: Types.Snapshot<CFrame, Vector3>,
	targetTime: number,
	drawn: CFrame
): boolean
	const settled = IsSettled(entity, snapshot, targetTime)
	entity._renderedVersion = if settled then snapshot.version else nil
	entity._renderedCFrame = if settled then drawn else nil
	return settled
end

const function GetVelocityMode(entity: Types.Entity): Types.ESTIMATE_VELOCITY?
	const mode = entity.entityConfig.ESTIMATE_VELOCITY
	return if mode == "NONE" then nil else mode
end

const function ClearVelocity(entity: Types.Entity)
	if entity._velocity then
		Velocity.Clear(entity, Entity.GetPrimaryPart(entity))
	end
end

const function SmoothOwnerChange(entity: Types.Entity, primaryPart: BasePart, targetCFrame: CFrame): CFrame
	const changedAt = entity._ownerChangedAt
	if changedAt then
		entity._ownerChangedAt = nil
		if os.clock() - changedAt < MAX_OWNER_SMOOTH_DELAY then
			const drawn = primaryPart.CFrame
			entity._ownerSmoothing = {
				offset = drawn.Position - targetCFrame.Position,
				rotation = drawn.Rotation * targetCFrame.Rotation:Inverse(),
				start = os.clock(),
			}
		end
	end
	return Entity._ApplyOwnerSmoothing(entity, targetCFrame)
end

const function GetRenderCFrame(
	entity: Types.Entity,
	primaryPart: BasePart,
	snapshot: Types.Snapshot<CFrame, Vector3>,
	mode: Mode
): (CFrame?, number)
	debug.profilebegin("Get Render CFrame")
	local targetTime = Entity.GetTargetRenderTime(entity)
	if mode == "ALIGN" then
		targetTime += os.clock() - LastClockUpdate
	end
	local targetCFrame = snapshot:GetAt(targetTime)
	debug.profileend()
	if targetCFrame and (entity._ownerChangedAt or entity._ownerSmoothing) then
		targetCFrame = SmoothOwnerChange(entity, primaryPart, targetCFrame)
	end
	return targetCFrame, targetTime
end

const function ApplyFunctionMode(
	entity: Types.Entity,
	mode: Types.InterpolationModeFunction,
	primaryPart: BasePart,
	snapshot: Types.Snapshot<CFrame, Vector3>,
	targetCFrame: CFrame,
	targetTime: number,
	velocityMode: Types.ESTIMATE_VELOCITY?
)
	local linear: Vector3?, angular: Vector3? = nil, nil
	if velocityMode then
		linear, angular = Velocity.Estimate(entity, targetCFrame, targetTime, true)
		if IsSettled(entity, snapshot, targetTime) then
			linear, angular = Vector3.zero, Vector3.zero
		end
	end
	const ok, rendered = pcall(mode, entity, primaryPart, targetCFrame, targetTime, linear, angular)
	if not ok then
		warn(`Chrono: INTERPOLATION_MODE function errored for entity {entity.id}: {rendered}`)
	end
	if ok and rendered then
		MarkRendered(entity, snapshot, targetTime, primaryPart.CFrame)
	else
		entity._renderedVersion = nil
	end
end

const function ApplyCFrameMode(
	entity: Types.Entity,
	mode: Mode,
	primaryPart: BasePart,
	snapshot: Types.Snapshot<CFrame, Vector3>,
	targetCFrame: CFrame,
	targetTime: number,
	velocityMode: Types.ESTIMATE_VELOCITY?
)
	if mode == "BULK" then
		table.insert(bulkParts, primaryPart)
		table.insert(bulkCFrames, targetCFrame)
	else
		-- Noted here that we encountered weird behavior with bulkmoveto on R6 rigs that had head as primary part
		-- SEE in ROSS https://discord.com/channels/385151591524597761/1406041519747764374/1408085390618919104
		primaryPart.CFrame = targetCFrame
	end
	const settled = MarkRendered(entity, snapshot, targetTime, targetCFrame)
	if velocityMode then
		Velocity.Step(entity, primaryPart, targetCFrame, targetTime, settled, velocityMode)
	end
end

const function Interpolate(entity: Types.Entity, mode: Mode)
	const primaryPart = Entity.GetPrimaryPart(entity)
	if not primaryPart or not CanInterpolate(entity, primaryPart) then
		return
	end
	const snapshot = entity.snapshot :: Types.Snapshot<CFrame, Vector3>
	CheckedThisFrame += 1
	const targetCFrame, targetTime = GetRenderCFrame(entity, primaryPart, snapshot, mode)
	if not targetCFrame then
		return
	end
	if entity.broadPhase and Frustum.IsCulled(entity, targetCFrame) then
		Velocity.Clear(entity, primaryPart)
		return
	end
	debug.profilebegin("Set CFrame")
	if targetCFrame == targetCFrame then -- skip NaN
		const velocityMode = GetVelocityMode(entity)
		if mode == "ALIGN" then
			AlignDriver.Step(entity, primaryPart, targetCFrame, targetTime, velocityMode)
		else
			if entity._alignDriver then
				AlignDriver.Clear(entity)
			end
			if type(mode) == "function" then
				ApplyFunctionMode(entity, mode, primaryPart, snapshot, targetCFrame, targetTime, velocityMode)
			else
				ApplyCFrameMode(entity, mode, primaryPart, snapshot, targetCFrame, targetTime, velocityMode)
			end
		end
	end
	MovedThisFrame += 1
	debug.profileend()
end

Config._WaitForLock(function()
	local steppedEntities: { Types.Entity } = {}
	RunService.Heartbeat:Connect(function(deltaTime: number)
		if AmtInterpolations > 59 then
			steppedEntities = {}
			bulkParts = {}
			bulkCFrames = {}
		end
		table.clear(steppedEntities)
		Frustum.Update()
		RenderCache.UpdateAll(deltaTime)
		LastClockUpdate = os.clock()
		debug.profilebegin("Prepare Frustum Check")
		Frustum.Prepare()
		debug.profileend()
		local total = 0
		const startTime = os.clock()
		debug.profilebegin("Interpolate Entities")
		for _, entity in idMap do
			ModelResolver(entity)
			if entity.destroyed then
				continue
			end
			if entity.mountParentId then
				AlignDriver.Clear(entity)
				ClearVelocity(entity)
				continue
			end
			if entity.paused then
				ClearVelocity(entity)
				continue
			end
			total += 1
			const mode = GetMode(entity)
			if mode == "ALIGN" then
				if not entity._alignDriver then
					Interpolate(entity, mode)
				end
				table.insert(steppedEntities, entity)
			elseif mode then
				if NeedsInterpolation(entity) then
					Interpolate(entity, mode)
				end
			else
				if entity._alignDriver then
					AlignDriver.Clear(entity)
				end
				ClearVelocity(entity)
			end
		end
		if #bulkParts > 0 then
			debug.profilebegin("BulkMoveTo")
			workspace:BulkMoveTo(bulkParts, bulkCFrames, Enum.BulkMoveMode.FireCFrameChanged)
			table.clear(bulkParts)
			table.clear(bulkCFrames)
			debug.profileend()
		end
		debug.profileend()
		const endTime = os.clock()
		debug.profilebegin("Update Entity Stats")
		UpdateEntityStats()
		debug.profileend()
		debug.profilebegin("[AlignDriver] Apply Velocities")
		AlignDriver.ApplyVelocities()
		debug.profileend()
		TotalInterpolationTime += (endTime - startTime)
		AmtInterpolations += 1

		ApplyMounts()
		if not Stats._PAUSE then
			Stats.TOTAL_CLIENT_ENTITIES_CHECKED_THIS_FRAME = total
			Stats.ENTITIES_MOVED_THIS_FRAME = MovedThisFrame
			Stats.TOTAL_CLIENT_ENTITIES = total
			Stats.AVG_INTERPOLATION_TIME_MS = (TotalInterpolationTime / AmtInterpolations) * 1000
		end
		MovedThisFrame = 0
		CheckedThisFrame = 0
		if AmtInterpolations > 60 then
			TotalInterpolationTime = 0
			AmtInterpolations = 0
		end
		Sender.Update()
		Ticker._IncrementGlobalTick()
	end)

	RunService.PreSimulation:Connect(function()
		-- for align pos
		debug.profilebegin("Interpolate Align Entities")
		Frustum.Prepare()
		for _, entity in steppedEntities do
			if entity.destroyed or entity.paused or entity.mountParentId then
				continue
			end
			if GetMode(entity) == "ALIGN" then
				Interpolate(entity, "ALIGN")
			end
		end
		debug.profileend()
	end)

	const ClientHeartbeatRemote = Shared.Remotes.ClientHeartbeat
	ClientHeartbeatRemote:FireServer(os.clock()) -- seed on join
	local clientHeartbeatAcc = 0
	RunService.Heartbeat:Connect(function(dt: number)
		clientHeartbeatAcc += dt
		if clientHeartbeatAcc >= CLIENT_CLOCK_SYNC_RATE then
			clientHeartbeatAcc = 0
			ClientHeartbeatRemote:FireServer(os.clock())
		end
	end)

	Shared.Remotes.ClientLoaded:FireServer()
end)

return nil
