--!native
const Types = require(script.Parent.Parent.Shared.Types)

type PlayerEntityHolder = Types.PlayerEntityHolder
type Cells = { [number]: { PlayerEntityHolder } }

const MIN_PLAYERS = 4
const MIN_ENTITIES = 64
const CELLS_PER_ROW = 2 ^ 26

const NOBODY: { PlayerEntityHolder } = {}

const cellsByRange: { [number]: Cells } = {}
local everyone: { PlayerEntityHolder } = {}
local isWorthIt = false

const function GetKey(cellX: number, cellZ: number): number
	return cellX * CELLS_PER_ROW + cellZ
end

const function AddToNeighbours(cells: Cells, holder: PlayerEntityHolder, size: number)
	const position = holder._passPosition or holder._position
	const cellX = position.x // size
	const cellZ = position.z // size

	for offsetX = -1, 1 do
		for offsetZ = -1, 1 do
			const key = GetKey(cellX + offsetX, cellZ + offsetZ)
			const cell = cells[key]
			if cell then
				table.insert(cell, holder)
			else
				cells[key] = { holder }
			end
		end
	end
end

const function BuildCells(size: number): Cells
	const cells: Cells = {}
	for _, holder in everyone do
		AddToNeighbours(cells, holder, size)
	end
	return cells
end

const function Refresh(holders: { PlayerEntityHolder }, entityCount: number)
	everyone = holders
	isWorthIt = #holders >= MIN_PLAYERS and entityCount >= MIN_ENTITIES
	table.clear(cellsByRange)

	for _, holder in holders do
		const position = holder._position
		const isFinite = vector.magnitude(position) < math.huge
		holder._passPosition = position
		isWorthIt = isWorthIt and isFinite
	end
end

const function IsWorthIt(): boolean
	return isWorthIt
end

const function GetNearby(position: vector, range: number): { PlayerEntityHolder }
	if range == math.huge then
		return everyone
	end

	const size = range + 1
	local cells = cellsByRange[range]
	if not cells then
		cells = BuildCells(size)
		cellsByRange[range] = cells
	end

	return cells[GetKey(position.x // size, position.z // size)] or NOBODY
end

return {
	NOBODY = NOBODY,

	Refresh = Refresh,
	IsWorthIt = IsWorthIt,
	GetNearby = GetNearby,
}
