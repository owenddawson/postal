--!strict
--!native
--!optimize 2

const Codecs = require(script.Codecs)

type Codec = Codecs.Codec
type Cost = Codecs.Cost

export type ReadAll = (bytes: buffer, offset: number) -> (number, ...any)
export type WriteAll = (bytes: buffer, offset: number, ...any) -> number

export type Parameters = {
	read: ReadAll,
	write: WriteAll,
	count: number,
	-- The parameters' largest possible size, or nil when it is over MAX_RESERVED_BYTES.
	reserve: number?,
	usesInstances: boolean,
	-- The parameter's own reader when there is exactly one, so Deserialize can skip the wrapper.
	readOne: Codecs.Read?,
}

-- Each wire type is typed as the value it carries, so a packet's arguments are inferred from its schema.
export type Types = {
	Any: any,
	Nil: nil,
	NumberS8: number,
	NumberS16: number,
	NumberS24: number,
	NumberS32: number,
	NumberU8: number,
	NumberU16: number,
	NumberU24: number,
	NumberU32: number,
	NumberF16: number,
	NumberF24: number,
	NumberF32: number,
	NumberF64: number,
	NumberU4: { number },
	String: string,
	StringLong: string,
	Characters: string,
	Buffer: buffer,
	BufferLong: buffer,
	Instance: Instance,
	Boolean8: boolean,
	Boolean1: { boolean },
	BooleanNumber: { Boolean: boolean, Number: number },
	NumberRange: NumberRange,
	BrickColor: BrickColor,
	Color3: Color3,
	UDim: UDim,
	UDim2: UDim2,
	Rect: Rect,
	Vector2S16: Vector2,
	Vector2F24: Vector2,
	Vector2F32: Vector2,
	Vector3S16: Vector3,
	Vector3F24: Vector3,
	Vector3F32: Vector3,
	CFrameF24U8: CFrame,
	CFrameF32U8: CFrame,
	CFrameF32U16: CFrame,
	Region3: Region3,
	NumberSequence: NumberSequence,
	ColorSequence: ColorSequence,
	CharacterSet: (characters: string) -> string,
	Static: <T>(values: { T }) -> T,
	Enum: (enum: Enum) -> EnumItem,
	Optional: <T>(value: T) -> T?,
}

const U16_MAX = 65535
-- Kept small because every batch buffer grows to fit the reservation.
const MAX_RESERVED_BYTES = 4096

local compile: (schema: any) -> Codec

const function compileArray(itemSchema: any): Codec
	const item = compile(itemSchema)
	const readItem = item.read
	const writeItem = item.write
	const itemsUseBytes = item.cost == "bytes"
	if item.cost == "nothing" then
		error("Postal: array items must carry data; an array of Nil cannot be sent", 0)
	end

	return Codecs.codec({
		read = function(bytes: buffer, offset: number): ({ any }, number)
			const count = buffer.readu16(bytes, offset)
			offset += 2
			-- Without this check a 3-byte packet could claim 65,535 items and stall the server.
			const available = if itemsUseBytes then buffer.len(bytes) - offset else Codecs.remainingInstances()
			if count > available then
				error(`Postal: array length {count} exceeds the remaining data`, 0)
			end
			const values = table.create(count)
			for index = 1, count do
				values[index], offset = readItem(bytes, offset)
			end
			return values, offset
		end,
		usesInstances = item.usesInstances,
		maxSize = if item.maxSize ~= nil then 2 + U16_MAX * item.maxSize else nil,
		write = function(bytes: buffer, offset: number, values: { any }): number
			const count = #values
			if count > U16_MAX then
				Codecs.throwLengthError("Array", count, U16_MAX)
			end
			buffer.writeu16(bytes, offset, count)
			offset += 2
			for index = 1, count do
				offset = writeItem(bytes, offset, values[index])
			end
			return offset
		end,
	})
end

const function compareKeys(a: any, b: any): boolean
	const typeA = type(a)
	const typeB = type(b)
	if typeA ~= typeB then
		return typeA < typeB
	end
	return a < b
end

const function compileStruct(schema: { [any]: any }): Codec
	-- Fields go on the wire in sorted key order so both sides agree without sending the keys.
	const keys = {}
	for key in schema do
		table.insert(keys, key)
	end
	table.sort(keys, compareKeys)

	const fieldReaders: { Codecs.Read } = table.create(#keys) :: any
	const fieldWriters: { Codecs.Write } = table.create(#keys) :: any
	local cost: Cost = "nothing"
	local size: number? = 0
	local maxSize: number? = 0
	local usesInstances = false
	for index, key in keys do
		const field = compile(schema[key])
		fieldReaders[index] = field.read
		fieldWriters[index] = field.write
		if field.cost == "bytes" then
			cost = "bytes" :: Cost
		elseif field.cost == "instances" and cost == "nothing" then
			cost = "instances" :: Cost
		end
		size = if size and field.size then size + field.size else nil
		maxSize = if maxSize and field.maxSize then maxSize + field.maxSize else nil
		usesInstances = usesInstances or field.usesInstances
	end

	return Codecs.codec({
		read = function(bytes: buffer, offset: number): ({ [any]: any }, number)
			const value = {}
			for index, readField in fieldReaders do
				value[keys[index]], offset = readField(bytes, offset)
			end
			return value, offset
		end,
		write = function(bytes: buffer, offset: number, value: { [any]: any }): number
			for index, writeField in fieldWriters do
				offset = writeField(bytes, offset, value[keys[index]])
			end
			return offset
		end,
		size = size,
		maxSize = maxSize,
		cost = cost,
		usesInstances = usesInstances,
	})
end

function compile(schema: any): Codec
	if Codecs.isCodec(schema) then
		return schema
	elseif type(schema) ~= "table" then
		error(`Postal: unknown type {tostring(schema)}`, 0)
	elseif schema[1] ~= nil and next(schema, (next(schema))) == nil then
		return compileArray(schema[1])
	end
	return compileStruct(schema)
end

--[=[
	@within Postal
	@function CharacterSet
	@param characters string -- Every character the value may contain
	@return string

	A string of up to 255 characters from a set you choose. A smaller set takes
	fewer bits per character: 16 characters take 4 bits each, and 32 take 5. The
	set must be the same on the server and the clients.

	```lua
	local ServerCode = Postal("ServerCode", Postal.CharacterSet("0123456789ABCDEF"))
	ServerCode:Fire("7F3A")
	```
]=]
const function characterSet(characters: string): Codec
	return Codecs.characterSetCodec("CharacterSet", characters)
end

--[=[
	@within Postal
	@function Static
	@param values {T} -- Up to 255 values
	@return T

	A value from a fixed list, sent as one byte. The list must be the same on the
	server and the clients.

	```lua
	local Status = Postal("Status", Postal.Static({ "Ready", "Busy" }))
	Status:Fire("Ready")
	```
]=]
const function static(values: { any }): Codec
	return Codecs.staticCodec(values)
end

--[=[
	@within Postal
	@function Enum
	@param enum Enum
	@return EnumItem

	An item of one enum, sent as two bytes.

	```lua
	local Pressed = Postal("Pressed", Postal.Enum(Enum.KeyCode))
	```
]=]
const function enum(enumType: Enum): Codec
	return Codecs.enumCodec(enumType)
end

--[=[
	@within Postal
	@function Optional
	@param value T -- Any type, array or struct
	@return T?

	A value that may be `nil`. Costs one byte more than the value.

	```lua
	local Profile = Postal("Profile", {
		name = Postal.String,
		guild = Postal.Optional(Postal.String),
	})
	```
]=]
const function optional(schema: any): Codec
	const value = compile(schema)
	const readValue = value.read
	const writeValue = value.write
	return Codecs.codec({
		read = function(bytes: buffer, offset: number): (any, number)
			if buffer.readu8(bytes, offset) == 0 then
				return nil, offset + 1
			end
			return readValue(bytes, offset + 1)
		end,
		write = function(bytes: buffer, offset: number, item: any): number
			if item == nil then
				buffer.writeu8(bytes, offset, 0)
				return offset + 1
			end
			buffer.writeu8(bytes, offset, 1)
			return writeValue(bytes, offset + 1, item)
		end,
		maxSize = if value.maxSize ~= nil then 1 + value.maxSize else nil,
		usesInstances = value.usesInstances,
		source = { "Optional", schema } :: { any },
	})
end

const function isSameSchema(a: any, b: any): boolean
	if a == b then
		return true
	elseif type(a) ~= "table" or type(b) ~= "table" then
		return false
	elseif Codecs.isCodec(a) or Codecs.isCodec(b) then
		return Codecs.isCodec(a)
			and Codecs.isCodec(b)
			and a.source ~= nil
			and b.source ~= nil
			and isSameSchema(a.source, b.source)
	end
	for key, value in a do
		if not isSameSchema(value, b[key]) then
			return false
		end
	end
	for key in b do
		if a[key] == nil then
			return false
		end
	end
	return true
end

const function readNothing(_bytes: buffer, offset: number): number
	return offset
end

const function writeNothing(_bytes: buffer, offset: number): number
	return offset
end

const function compileParameters(...: any): Parameters
	const count = select("#", ...)
	const reads: { Codecs.Read } = table.create(count) :: any
	const writes: { Codecs.Write } = table.create(count) :: any
	local maxSize: number? = 0
	local usesInstances = false
	for index = 1, count do
		const parameter = compile((select(index, ...)))
		reads[index] = parameter.read
		writes[index] = parameter.write
		maxSize = if maxSize and parameter.maxSize then maxSize + parameter.maxSize else nil
		usesInstances = usesInstances or parameter.usesInstances
	end

	local read: ReadAll
	local write: WriteAll
	-- Fixed-arity closures skip packing arguments into a table on every send and receive.
	if count == 0 then
		read, write = readNothing, writeNothing
	elseif count == 1 then
		const read1 = reads[1]
		read = function(bytes: buffer, offset: number): (number, ...any)
			const value1, nextOffset = read1(bytes, offset)
			return nextOffset, value1
		end
		write = writes[1]
	elseif count == 2 then
		const read1, read2 = reads[1], reads[2]
		const write1, write2 = writes[1], writes[2]
		read = function(bytes: buffer, offset: number): (number, ...any)
			local value1, value2
			value1, offset = read1(bytes, offset)
			value2, offset = read2(bytes, offset)
			return offset, value1, value2
		end
		write = function(bytes: buffer, offset: number, value1: any, value2: any): number
			offset = write1(bytes, offset, value1)
			return write2(bytes, offset, value2)
		end
	elseif count == 3 then
		const read1, read2, read3 = reads[1], reads[2], reads[3]
		const write1, write2, write3 = writes[1], writes[2], writes[3]
		read = function(bytes: buffer, offset: number): (number, ...any)
			local value1, value2, value3
			value1, offset = read1(bytes, offset)
			value2, offset = read2(bytes, offset)
			value3, offset = read3(bytes, offset)
			return offset, value1, value2, value3
		end
		write = function(bytes: buffer, offset: number, value1: any, value2: any, value3: any): number
			offset = write1(bytes, offset, value1)
			offset = write2(bytes, offset, value2)
			return write3(bytes, offset, value3)
		end
	else
		read = function(bytes: buffer, offset: number): (number, ...any)
			const values = table.create(count)
			for index, readValue in reads do
				values[index], offset = readValue(bytes, offset)
			end
			return offset, table.unpack(values, 1, count)
		end
		write = function(bytes: buffer, offset: number, ...: any): number
			const values = { ... }
			for index, writeValue in writes do
				offset = writeValue(bytes, offset, values[index])
			end
			return offset
		end
	end

	return {
		read = read,
		write = write,
		count = count,
		reserve = if maxSize and maxSize <= MAX_RESERVED_BYTES then maxSize else nil,
		usesInstances = usesInstances,
		readOne = if count == 1 then reads[1] else nil,
	}
end

const types = Codecs.byName :: any
types.CharacterSet = characterSet
types.Static = static
types.Enum = enum
types.Optional = optional

const Serializer = {
	types = types :: Types,
	isSameSchema = isSameSchema,
	compile = compile,
	compileParameters = compileParameters,
}

return Serializer
