const Shared = script.Parent
const Warn = require(script.Parent.Warn)
const Holder = require(Shared.Holder)
const Config = require(Shared.Config)
const Types = require(Shared.Types)

-- Some android devices are bugged with the new instance handlers. When SEND_LEGACY_MODEL_DATA is on the legacy meta data is
-- sent along with the handle, and the client falls back to it if the handle fails
-- https://devforum.roblox.com/t/unexpected-error-with-instancehandlerget-and-wait/4991302
const TAG = "CHRONO_MODEL_REPLICATOR"
const CHRONO_META_NAME = "__CHRONO_MODEL_META_ID"
const CHRONO_META_INSTANCE = "__CHRONO_MODEL_META_INSTANCE"

local ids = 0
const function AttachMetaData(model: Model | BasePart): string
	const metaInstance: Instance = model:FindFirstChild(CHRONO_META_INSTANCE) or Instance.new("Configuration")
	metaInstance.Name = CHRONO_META_INSTANCE
	metaInstance.Archivable = false -- clones of the model won't carry the id
	metaInstance.Parent = model
	const existing: string? = metaInstance:GetAttribute(CHRONO_META_NAME) :: any
	if existing then
		return existing
	end
	ids += 1
	const metaData = "CHRONO_" .. tostring(ids)
	metaInstance:SetAttribute(CHRONO_META_NAME, metaData)
	metaInstance:AddTag(TAG)
	return metaData
end

const function ReadyModelFromRep(
	entity: Types.Entity,
	playerSpecific: Player?
): (Model | string | BasePart | InstanceHandle?, string?)
	const model = entity.model
	const modelString = entity.modelString
	const replicationMode: "NATIVE" | "CUSTOM" = (entity.modelReplicationMode or "NATIVE") :: any

	if replicationMode == "NATIVE" and model then
		const metaData = if Config.FLAGS.SEND_LEGACY_MODEL_DATA then AttachMetaData(model) else nil
		return InstanceHandle.new(model), metaData
	elseif replicationMode == "CUSTOM" then
		if modelString then
			return modelString, nil
		end
		local ModelReplicator: Instance = Shared._CUSTOM_MODEL_REP

		-- This will replicate the model to the player as player guis is not replicated to other players
		const PlayerGui = playerSpecific and playerSpecific:FindFirstChildOfClass("PlayerGui")
		if PlayerGui then
			local clientModels = PlayerGui:FindFirstChild("_ChronoClientModels")
			if not clientModels then
				const screenGui = Instance.new("ScreenGui")
				screenGui.ResetOnSpawn = false
				screenGui.Name = "_ChronoClientModels"
				screenGui.Parent = PlayerGui
				clientModels = screenGui
			end
			ModelReplicator = clientModels :: Instance
		end
		if model then
			const source: Instance = model
			source.Archivable = true
			const modelClone = source:Clone()
			modelClone.Parent = ModelReplicator

			task.delay(2, function()
				modelClone:Destroy()
			end)
			return modelClone :: any, nil
		end
	elseif modelString then
		Warn.medium(`{modelString} is not a valid model string for entity {entity.id}`)
	end
	return nil, nil
end

local handlesBroken = false

const function CheckHandle(handle: InstanceHandle): (boolean, Instance?)
	if handlesBroken then
		return false, nil
	end
	const ok, result = pcall(handle.Get, handle)
	if not ok then
		handlesBroken = true
		Warn.medium(`InstanceHandle:Get() failed on this client, falling back to legacy method: {result}`)
		return false, nil
	end
	return true, result
end

const function CreateTempModel(): (Model, string)
	const model = Instance.new("Model")
	model.Name = "TempModel"

	const part = Instance.new("Part")
	part.Name = "Failed To Get Model"
	part.Size = Vector3.new(3, 5, 3)
	part.Anchored = true
	part.Parent = model

	model.PrimaryPart = part
	model.Parent = workspace

	return model, "CUSTOM"
end

const function CreateModelFromData(
	model: Model | string | BasePart | InstanceHandle?
): (Model | string | BasePart?, string?, InstanceHandle?)
	if not model then
		return nil, nil, nil
	end

	if type(model) == "string" then
		return model, "CUSTOM", nil
	end

	if typeof(model) == "InstanceHandle" then
		const ok, instance = CheckHandle(model)
		return instance :: any, "NATIVE", if ok then model else nil
	end

	if
		model.Parent == Shared._CUSTOM_MODEL_REP
		or (
			model.Parent
			and model.Parent.Name == "_ChronoClientModels"
			and model.Parent.Parent
			and model.Parent.Parent:IsA("PlayerGui")
		)
	then
		const clone = model:Clone()
		if clone then
			(clone :: any).Parent = Holder.GetEntityStorageInstance()
			return clone, "CUSTOM", nil
		end
		const tempModel, tempType = CreateTempModel()
		return tempModel, tempType, nil
	end

	return model, "NATIVE", nil
end

return {
	TAG = TAG,
	CHRONO_META_NAME = CHRONO_META_NAME,
	CheckHandle = CheckHandle,
	ReadyModelFromRep = ReadyModelFromRep,
	CreateModelFromData = CreateModelFromData,
}
