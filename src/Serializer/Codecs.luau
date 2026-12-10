--!strict
--!native
--!optimize 2

-- The wire types and the helpers they call stay in one module because Luau only inlines functions within a module.

export type Cursor = {
	buffer: buffer,
	length: number,
	offset: number,
	instances: { any },
	instanceCount: number,
}

-- The minimum one value of a type consumes. Arrays use it to reject lengths the remaining data cannot hold.
export type Cost = "bytes" | "instances" | "nothing"

export type Read = (bytes: buffer, offset: number) -> (any, number)
export type Write = (bytes: buffer, offset: number, value: any) -> number

export type Codec = {
	read: Read,
	write: Write,
	-- Bytes every value takes, or nil when it depends on the value.
	size: number?,
	-- The most bytes a value can take, or nil when there is no practical limit.
	maxSize: number?,
	cost: Cost,
	-- Whether a value can hold Instances, which travel in a list beside the buffer.
	usesInstances: boolean,
	-- What a codec built by a function such as Optional was made from, so two of them can be compared.
	source: { any }?,
}

const U8_MAX = 255
const U16_MAX = 65535
const U24_MAX = 16777215
const U32_MAX = 4294967295
const S24_OFFSET = 8388608
const ANGLE_U8_SCALE = 256 / (2 * math.pi)
const ANGLE_U16_SCALE = 65536 / (2 * math.pi)
const UDIM_SCALE_STEPS = 1000
const INITIAL_BUFFER_LENGTH = 128
-- Stops a runaway write from growing a batch forever.
const MAX_BUFFER_LENGTH = 2 ^ 26

local instances: { any } = {}
local instanceCount = 0
-- The highest instance slot a read may claim. math.huge when the data is trusted.
local instanceLimit = math.huge
-- Metamethods on a value can run code while it is being written, and that code could start another write or read that
-- shares this state. A write that finds this count changed when it finishes refuses its result. A flag would stay
-- set after a write that threw, and block every later write.
local operation = 0

const function throwNested(): never
	error("Postal: cannot send, Serialize or Deserialize a packet while a value is being written", 0)
end

const function createCursor(): Cursor
	return {
		buffer = buffer.create(INITIAL_BUFFER_LENGTH),
		length = INITIAL_BUFFER_LENGTH,
		offset = 0,
		instances = {},
		instanceCount = 0,
	}
end

const function grow(cursor: Cursor, requiredLength: number)
	if requiredLength > MAX_BUFFER_LENGTH then
		error(`Postal: a batch cannot grow past {MAX_BUFFER_LENGTH} bytes`, 0)
	end
	const newLength = math.max(cursor.length * 2, requiredLength)
	const grown = buffer.create(newLength)
	buffer.copy(grown, 0, cursor.buffer, 0, cursor.offset)
	cursor.buffer = grown
	cursor.length = newLength
end

const function isOutOfBounds(message: any): boolean
	return type(message) == "string" and string.find(message, "buffer access out of bounds", 1, true) ~= nil
end

const function writeHeader(bytes: buffer, offset: number, packetId: number?, requestId: number?)
	if packetId == nil then
		return
	end
	buffer.writeu8(bytes, offset, packetId)
	if requestId ~= nil then
		buffer.writeu16(bytes, offset + 1, requestId)
	end
end

-- `reserve` is the most bytes the payload can take. Without it, the write runs under pcall and retries into a bigger
-- buffer when it runs out of room. The cursor only moves once the whole packet is written, so a write that throws
-- leaves the batch as it was.
const function writePacket(
	cursor: Cursor,
	reserve: number?,
	packetId: number?,
	requestId: number?,
	write: (bytes: buffer, offset: number, ...any) -> number,
	...: any
)
	const headerSize = if packetId == nil then 0 elseif requestId == nil then 1 else 3
	operation += 1
	const current = operation
	instances = cursor.instances
	const startOffset = cursor.offset
	const startInstanceCount = cursor.instanceCount

	if reserve ~= nil then
		const requiredLength = startOffset + headerSize + reserve
		if requiredLength > cursor.length then
			grow(cursor, requiredLength)
		end
		const bytes = cursor.buffer
		writeHeader(bytes, startOffset, packetId, requestId)
		instanceCount = startInstanceCount
		const written = write(bytes, startOffset + headerSize, ...)
		if operation ~= current then
			-- The nested write overlapped this one, so neither packet survives.
			cursor.offset = startOffset
			cursor.instanceCount = startInstanceCount
			throwNested()
		end
		cursor.offset = written
		cursor.instanceCount = instanceCount
		return
	end

	while true do
		const requiredLength = cursor.offset + headerSize
		if requiredLength > cursor.length then
			grow(cursor, requiredLength)
		end
		const bytes = cursor.buffer
		const offset = cursor.offset
		writeHeader(bytes, offset, packetId, requestId)
		instanceCount = cursor.instanceCount
		const success, result = pcall(write, bytes, offset + headerSize, ...)
		if operation ~= current then
			cursor.offset = startOffset
			cursor.instanceCount = startInstanceCount
			throwNested()
		elseif success then
			cursor.offset = result
			cursor.instanceCount = instanceCount
			return
		elseif not isOutOfBounds(result) then
			error(result, 0)
		end
		grow(cursor, cursor.length * 2)
	end
end

const function truncate(cursor: Cursor): (buffer, { Instance }?)
	const truncated = buffer.create(cursor.offset)
	buffer.copy(truncated, 0, cursor.buffer, 0, cursor.offset)
	const list = cursor.instances
	const count = cursor.instanceCount
	-- A write that threw may have left entries past the count; they must not be sent or kept alive.
	if list[count + 1] ~= nil then
		for index = count + 1, #list do
			list[index] = nil
		end
	end
	return truncated, if count > 0 then list else nil
end

const function serialize(
	cursor: Cursor,
	reserve: number?,
	write: (bytes: buffer, offset: number, ...any) -> number,
	...: any
): (buffer, { Instance }?)
	cursor.offset = 0
	cursor.instanceCount = 0
	writePacket(cursor, reserve, nil, nil, write, ...)
	return truncate(cursor)
end

local scratch = buffer.create(INITIAL_BUFFER_LENGTH)

const function copyScratch(length: number): buffer
	const result = buffer.create(length)
	buffer.copy(result, 0, scratch, 0, length)
	return result
end

-- Serialize for packets that cannot hold instances. Skipping the cursor matters: its bookkeeping costs more than the
-- encoding itself.
const function serializePlain(
	reserve: number?,
	write: (bytes: buffer, offset: number, ...any) -> number,
	...: any
): buffer
	operation += 1
	const current = operation
	if reserve ~= nil then
		if reserve > buffer.len(scratch) then
			scratch = buffer.create(reserve)
		end
		const length = write(scratch, 0, ...)
		if operation ~= current then
			throwNested()
		end
		return copyScratch(length)
	end
	while true do
		const success, result = pcall(write, scratch, 0, ...)
		if operation ~= current then
			throwNested()
		elseif success then
			return copyScratch(result)
		elseif not isOutOfBounds(result) then
			error(result, 0)
		end
		const grownLength = buffer.len(scratch) * 2
		if grownLength > MAX_BUFFER_LENGTH then
			error(`Postal: a serialized value cannot exceed {MAX_BUFFER_LENGTH} bytes`, 0)
		end
		scratch = buffer.create(grownLength)
	end
end

-- Builds a Serialize method for packets with one parameter, no instances and a reserve. Stored on the packet itself,
-- it avoids the metatable lookup, varargs and retry of the shared method.
const function plainSerializer(reserve: number, write: Write): (self: any, value: any) -> buffer
	return function(_self: any, value: any): buffer
		operation += 1
		const current = operation
		if reserve > buffer.len(scratch) then
			scratch = buffer.create(reserve)
		end
		const length = write(scratch, 0, value)
		if operation ~= current then
			throwNested()
		end
		return copyScratch(length)
	end
end

const function beginRead(list: { any }, limit: number)
	operation += 1
	instances = list
	instanceCount = 0
	instanceLimit = limit
end

const function remainingInstances(): number
	return instanceLimit - instanceCount
end

const function throwLengthError(typeName: string, valueLength: number, maximum: number): never
	error(`Postal: {typeName} length {valueLength} exceeds the maximum of {maximum}`, 0)
end

-- IEEE 754 style float with subnormals, round to nearest, and overflow to infinity.
const function createFloat(
	exponentBits: number,
	mantissaBits: number
): ((bytes: buffer, offset: number) -> number, (
	bytes: buffer,
	offset: number,
	value: number
) -> ())
	const totalBits = 1 + exponentBits + mantissaBits
	const bias = 2 ^ (exponentBits - 1) - 1
	const maxExponent = 2 ^ exponentBits - 1
	const mantissaRange = 2 ^ mantissaBits
	const signBit = 2 ^ (exponentBits + mantissaBits)
	const infinityBits = maxExponent * mantissaRange
	const nanBits = infinityBits + 1
	const subnormalScale = 2 ^ (bias - 1 + mantissaBits)

	const function read(bytes: buffer, offset: number): number
		local bits = buffer.readbits(bytes, offset * 8, totalBits)
		local sign = 1
		if bits >= signBit then
			sign = -1
			bits -= signBit
		end
		const exponent = bits // mantissaRange
		const mantissa = bits - exponent * mantissaRange
		if exponent == 0 then
			return sign * mantissa / subnormalScale
		elseif exponent == maxExponent then
			return if mantissa == 0 then sign * math.huge else 0 / 0
		end
		return sign * math.ldexp(mantissaRange + mantissa, exponent - bias - mantissaBits)
	end

	const function write(bytes: buffer, offset: number, value: number)
		local bits
		if value ~= value then
			bits = nanBits
		elseif value == 0 then
			-- 1 / -0 is -inf, the only way to tell -0 from 0.
			bits = if 1 / value < 0 then signBit else 0
		else
			local sign = 0
			if value < 0 then
				sign = signBit
				value = -value
			end
			if value == math.huge then
				bits = infinityBits
			else
				const mantissa, exponent = math.frexp(value)
				const biasedExponent = exponent + bias - 1
				if biasedExponent <= 0 then
					bits = math.round(value * subnormalScale)
				else
					-- Rounding up a full mantissa carries into the exponent, which is the correct result.
					bits = math.round((biasedExponent + mantissa * 2 - 1) * mantissaRange)
				end
				bits = math.min(bits, infinityBits)
			end
			bits += sign
		end
		buffer.writebits(bytes, offset * 8, totalBits, bits)
	end

	return read, write
end

const readF16, writeF16 = createFloat(5, 10)
const readF24, writeF24 = createFloat(6, 17)

-- Angles wrap around a full turn, so negative angles land on the same steps as positive ones.
const function readAngleU8(bytes: buffer, offset: number): number
	return buffer.readu8(bytes, offset) / ANGLE_U8_SCALE
end

const function writeAngleU8(bytes: buffer, offset: number, angle: number)
	buffer.writeu8(bytes, offset, math.round(angle * ANGLE_U8_SCALE) % 256)
end

const function readAngleU16(bytes: buffer, offset: number): number
	return buffer.readu16(bytes, offset) / ANGLE_U16_SCALE
end

const function writeAngleU16(bytes: buffer, offset: number, angle: number)
	buffer.writeu16(bytes, offset, math.round(angle * ANGLE_U16_SCALE) % 65536)
end

-- A value from 0 to 1 in one byte.
const function readUnit(bytes: buffer, offset: number): number
	return buffer.readu8(bytes, offset) / U8_MAX
end

const function writeUnit(bytes: buffer, offset: number, value: number)
	buffer.writeu8(bytes, offset, math.round(math.clamp(value, 0, 1) * U8_MAX))
end

const function readColor(bytes: buffer, offset: number): Color3
	return Color3.fromRGB(
		buffer.readu8(bytes, offset),
		buffer.readu8(bytes, offset + 1),
		buffer.readu8(bytes, offset + 2)
	)
end

const function writeColor(bytes: buffer, offset: number, color: Color3)
	writeUnit(bytes, offset, color.R)
	writeUnit(bytes, offset + 1, color.G)
	writeUnit(bytes, offset + 2, color.B)
end

const function readUDimScale(bytes: buffer, offset: number): number
	return buffer.readi16(bytes, offset) / UDIM_SCALE_STEPS
end

const function writeUDimScale(bytes: buffer, offset: number, scale: number)
	-- Scale is a float32, so 0.7 arrives as 0.69999998; rounding keeps it at 0.7.
	buffer.writei16(bytes, offset, math.round(scale * UDIM_SCALE_STEPS))
end

const codecSet: { [Codec]: true } = {}
const byName: { [string]: Codec } = {}

const function codec(definition: {
	read: Read,
	write: Write,
	size: number?,
	maxSize: number?,
	cost: Cost?,
	usesInstances: boolean?,
	source: { any }?,
}): Codec
	const created: Codec = {
		read = definition.read,
		write = definition.write,
		size = definition.size,
		maxSize = definition.maxSize or definition.size,
		cost = definition.cost or "bytes",
		usesInstances = definition.usesInstances == true,
		source = definition.source,
	}
	codecSet[created] = true
	return created
end

const function isCodec(value: any): boolean
	return codecSet[value] == true
end

byName.Nil = codec({
	read = function(_bytes: buffer, offset: number): (nil, number)
		return nil, offset
	end,
	write = function(_bytes: buffer, offset: number, _value: nil): number
		return offset
	end,
	size = 0,
	cost = "nothing",
})

byName.NumberS8 = codec({
	read = function(bytes: buffer, offset: number): (number, number)
		return buffer.readi8(bytes, offset), offset + 1
	end,
	write = function(bytes: buffer, offset: number, value: number): number
		buffer.writei8(bytes, offset, value)
		return offset + 1
	end,
	size = 1,
})

byName.NumberS16 = codec({
	read = function(bytes: buffer, offset: number): (number, number)
		return buffer.readi16(bytes, offset), offset + 2
	end,
	write = function(bytes: buffer, offset: number, value: number): number
		buffer.writei16(bytes, offset, value)
		return offset + 2
	end,
	size = 2,
})

byName.NumberS24 = codec({
	read = function(bytes: buffer, offset: number): (number, number)
		return buffer.readbits(bytes, offset * 8, 24) - S24_OFFSET, offset + 3
	end,
	write = function(bytes: buffer, offset: number, value: number): number
		buffer.writebits(bytes, offset * 8, 24, value + S24_OFFSET)
		return offset + 3
	end,
	size = 3,
})

byName.NumberS32 = codec({
	read = function(bytes: buffer, offset: number): (number, number)
		return buffer.readi32(bytes, offset), offset + 4
	end,
	write = function(bytes: buffer, offset: number, value: number): number
		buffer.writei32(bytes, offset, value)
		return offset + 4
	end,
	size = 4,
})

byName.NumberU8 = codec({
	read = function(bytes: buffer, offset: number): (number, number)
		return buffer.readu8(bytes, offset), offset + 1
	end,
	write = function(bytes: buffer, offset: number, value: number): number
		buffer.writeu8(bytes, offset, value)
		return offset + 1
	end,
	size = 1,
})

byName.NumberU16 = codec({
	read = function(bytes: buffer, offset: number): (number, number)
		return buffer.readu16(bytes, offset), offset + 2
	end,
	write = function(bytes: buffer, offset: number, value: number): number
		buffer.writeu16(bytes, offset, value)
		return offset + 2
	end,
	size = 2,
})

byName.NumberU24 = codec({
	read = function(bytes: buffer, offset: number): (number, number)
		return buffer.readbits(bytes, offset * 8, 24), offset + 3
	end,
	write = function(bytes: buffer, offset: number, value: number): number
		buffer.writebits(bytes, offset * 8, 24, value)
		return offset + 3
	end,
	size = 3,
})

byName.NumberU32 = codec({
	read = function(bytes: buffer, offset: number): (number, number)
		return buffer.readu32(bytes, offset), offset + 4
	end,
	write = function(bytes: buffer, offset: number, value: number): number
		buffer.writeu32(bytes, offset, value)
		return offset + 4
	end,
	size = 4,
})

byName.NumberF16 = codec({
	read = function(bytes: buffer, offset: number): (number, number)
		return readF16(bytes, offset), offset + 2
	end,
	write = function(bytes: buffer, offset: number, value: number): number
		writeF16(bytes, offset, value)
		return offset + 2
	end,
	size = 2,
})

byName.NumberF24 = codec({
	read = function(bytes: buffer, offset: number): (number, number)
		return readF24(bytes, offset), offset + 3
	end,
	write = function(bytes: buffer, offset: number, value: number): number
		writeF24(bytes, offset, value)
		return offset + 3
	end,
	size = 3,
})

byName.NumberF32 = codec({
	read = function(bytes: buffer, offset: number): (number, number)
		return buffer.readf32(bytes, offset), offset + 4
	end,
	write = function(bytes: buffer, offset: number, value: number): number
		buffer.writef32(bytes, offset, value)
		return offset + 4
	end,
	size = 4,
})

byName.NumberF64 = codec({
	read = function(bytes: buffer, offset: number): (number, number)
		return buffer.readf64(bytes, offset), offset + 8
	end,
	write = function(bytes: buffer, offset: number, value: number): number
		buffer.writef64(bytes, offset, value)
		return offset + 8
	end,
	size = 8,
})

byName.String = codec({
	read = function(bytes: buffer, offset: number): (string, number)
		const length = buffer.readu8(bytes, offset)
		return buffer.readstring(bytes, offset + 1, length), offset + 1 + length
	end,
	write = function(bytes: buffer, offset: number, value: string): number
		const length = #value
		if length > U8_MAX then
			throwLengthError("String", length, U8_MAX)
		end
		buffer.writeu8(bytes, offset, length)
		buffer.writestring(bytes, offset + 1, value)
		return offset + 1 + length
	end,
	maxSize = 1 + U8_MAX,
})

byName.StringLong = codec({
	read = function(bytes: buffer, offset: number): (string, number)
		const length = buffer.readu16(bytes, offset)
		return buffer.readstring(bytes, offset + 2, length), offset + 2 + length
	end,
	write = function(bytes: buffer, offset: number, value: string): number
		const length = #value
		if length > U16_MAX then
			throwLengthError("StringLong", length, U16_MAX)
		end
		buffer.writeu16(bytes, offset, length)
		buffer.writestring(bytes, offset + 2, value)
		return offset + 2 + length
	end,
	maxSize = 2 + U16_MAX,
})

-- Checks first so a forged length cannot allocate up to 64 KB.
const function readBytes(bytes: buffer, offset: number, length: number): buffer
	if offset + length > buffer.len(bytes) then
		error("Postal: buffer length exceeds the remaining data", 0)
	end
	const value = buffer.create(length)
	buffer.copy(value, 0, bytes, offset, length)
	return value
end

byName.Buffer = codec({
	read = function(bytes: buffer, offset: number): (buffer, number)
		const length = buffer.readu8(bytes, offset)
		return readBytes(bytes, offset + 1, length), offset + 1 + length
	end,
	write = function(bytes: buffer, offset: number, value: buffer): number
		const length = buffer.len(value)
		if length > U8_MAX then
			throwLengthError("Buffer", length, U8_MAX)
		end
		buffer.writeu8(bytes, offset, length)
		buffer.copy(bytes, offset + 1, value)
		return offset + 1 + length
	end,
	maxSize = 1 + U8_MAX,
})

byName.BufferLong = codec({
	read = function(bytes: buffer, offset: number): (buffer, number)
		const length = buffer.readu16(bytes, offset)
		return readBytes(bytes, offset + 2, length), offset + 2 + length
	end,
	write = function(bytes: buffer, offset: number, value: buffer): number
		const length = buffer.len(value)
		if length > U16_MAX then
			throwLengthError("BufferLong", length, U16_MAX)
		end
		buffer.writeu16(bytes, offset, length)
		buffer.copy(bytes, offset + 2, value)
		return offset + 2 + length
	end,
	maxSize = 2 + U16_MAX,
})

byName.Instance = codec({
	read = function(_bytes: buffer, offset: number): (Instance?, number)
		instanceCount += 1
		const value = instances[instanceCount]
		-- The list comes straight from the remote, so on the server a client can put anything in it.
		return if typeof(value) == "Instance" then value else nil, offset
	end,
	write = function(_bytes: buffer, offset: number, value: Instance?): number
		instanceCount += 1
		-- A nil would leave a hole, and remotes may drop everything after a hole in an array.
		instances[instanceCount] = if value == nil then false else value
		return offset
	end,
	size = 0,
	cost = "instances",
	usesInstances = true,
})

byName.Boolean8 = codec({
	read = function(bytes: buffer, offset: number): (boolean, number)
		return buffer.readu8(bytes, offset) == 1, offset + 1
	end,
	write = function(bytes: buffer, offset: number, value: boolean): number
		buffer.writeu8(bytes, offset, if value then 1 else 0)
		return offset + 1
	end,
	size = 1,
})

-- The first flag is the lowest bit.
byName.Boolean1 = codec({
	read = function(bytes: buffer, offset: number): ({ boolean }, number)
		const flags = buffer.readu8(bytes, offset)
		return {
			bit32.btest(flags, 1),
			bit32.btest(flags, 2),
			bit32.btest(flags, 4),
			bit32.btest(flags, 8),
			bit32.btest(flags, 16),
			bit32.btest(flags, 32),
			bit32.btest(flags, 64),
			bit32.btest(flags, 128),
		},
			offset + 1
	end,
	write = function(bytes: buffer, offset: number, value: { boolean }): number
		buffer.writeu8(
			bytes,
			offset,
			(if value[1] then 1 else 0)
				+ (if value[2] then 2 else 0)
				+ (if value[3] then 4 else 0)
				+ (if value[4] then 8 else 0)
				+ (if value[5] then 16 else 0)
				+ (if value[6] then 32 else 0)
				+ (if value[7] then 64 else 0)
				+ (if value[8] then 128 else 0)
		)
		return offset + 1
	end,
	size = 1,
})

byName.NumberU4 = codec({
	read = function(bytes: buffer, offset: number): ({ number }, number)
		const packed = buffer.readu8(bytes, offset)
		return { packed % 16, packed // 16 }, offset + 1
	end,
	write = function(bytes: buffer, offset: number, value: { number }): number
		buffer.writeu8(bytes, offset, value[1] % 16 + value[2] % 16 * 16)
		return offset + 1
	end,
	size = 1,
})

byName.BooleanNumber = codec({
	read = function(bytes: buffer, offset: number): ({ Boolean: boolean, Number: number }, number)
		const packed = buffer.readu8(bytes, offset)
		return { Boolean = packed % 2 == 1, Number = packed // 2 }, offset + 1
	end,
	write = function(bytes: buffer, offset: number, value: { Boolean: boolean, Number: number }): number
		buffer.writeu8(bytes, offset, (if value.Boolean then 1 else 0) + value.Number % 128 * 2)
		return offset + 1
	end,
	size = 1,
})

byName.NumberRange = codec({
	read = function(bytes: buffer, offset: number): (NumberRange, number)
		return NumberRange.new(buffer.readf32(bytes, offset), buffer.readf32(bytes, offset + 4)), offset + 8
	end,
	write = function(bytes: buffer, offset: number, value: NumberRange): number
		buffer.writef32(bytes, offset, value.Min)
		buffer.writef32(bytes, offset + 4, value.Max)
		return offset + 8
	end,
	size = 8,
})

byName.BrickColor = codec({
	read = function(bytes: buffer, offset: number): (BrickColor, number)
		return BrickColor.new(buffer.readu16(bytes, offset)), offset + 2
	end,
	write = function(bytes: buffer, offset: number, value: BrickColor): number
		buffer.writeu16(bytes, offset, value.Number)
		return offset + 2
	end,
	size = 2,
})

byName.Color3 = codec({
	read = function(bytes: buffer, offset: number): (Color3, number)
		return readColor(bytes, offset), offset + 3
	end,
	write = function(bytes: buffer, offset: number, value: Color3): number
		writeColor(bytes, offset, value)
		return offset + 3
	end,
	size = 3,
})

byName.UDim = codec({
	read = function(bytes: buffer, offset: number): (UDim, number)
		return UDim.new(readUDimScale(bytes, offset), buffer.readi16(bytes, offset + 2)), offset + 4
	end,
	write = function(bytes: buffer, offset: number, value: UDim): number
		writeUDimScale(bytes, offset, value.Scale)
		buffer.writei16(bytes, offset + 2, value.Offset)
		return offset + 4
	end,
	size = 4,
})

byName.UDim2 = codec({
	read = function(bytes: buffer, offset: number): (UDim2, number)
		return UDim2.new(
			readUDimScale(bytes, offset),
			buffer.readi16(bytes, offset + 2),
			readUDimScale(bytes, offset + 4),
			buffer.readi16(bytes, offset + 6)
		),
			offset + 8
	end,
	write = function(bytes: buffer, offset: number, value: UDim2): number
		writeUDimScale(bytes, offset, value.X.Scale)
		buffer.writei16(bytes, offset + 2, value.X.Offset)
		writeUDimScale(bytes, offset + 4, value.Y.Scale)
		buffer.writei16(bytes, offset + 6, value.Y.Offset)
		return offset + 8
	end,
	size = 8,
})

byName.Rect = codec({
	read = function(bytes: buffer, offset: number): (Rect, number)
		return Rect.new(
			buffer.readf32(bytes, offset),
			buffer.readf32(bytes, offset + 4),
			buffer.readf32(bytes, offset + 8),
			buffer.readf32(bytes, offset + 12)
		),
			offset + 16
	end,
	write = function(bytes: buffer, offset: number, value: Rect): number
		buffer.writef32(bytes, offset, value.Min.X)
		buffer.writef32(bytes, offset + 4, value.Min.Y)
		buffer.writef32(bytes, offset + 8, value.Max.X)
		buffer.writef32(bytes, offset + 12, value.Max.Y)
		return offset + 16
	end,
	size = 16,
})

byName.Vector2S16 = codec({
	read = function(bytes: buffer, offset: number): (Vector2, number)
		return Vector2.new(buffer.readi16(bytes, offset), buffer.readi16(bytes, offset + 2)), offset + 4
	end,
	write = function(bytes: buffer, offset: number, value: Vector2): number
		buffer.writei16(bytes, offset, math.round(value.X))
		buffer.writei16(bytes, offset + 2, math.round(value.Y))
		return offset + 4
	end,
	size = 4,
})

byName.Vector2F24 = codec({
	read = function(bytes: buffer, offset: number): (Vector2, number)
		return Vector2.new(readF24(bytes, offset), readF24(bytes, offset + 3)), offset + 6
	end,
	write = function(bytes: buffer, offset: number, value: Vector2): number
		writeF24(bytes, offset, value.X)
		writeF24(bytes, offset + 3, value.Y)
		return offset + 6
	end,
	size = 6,
})

byName.Vector2F32 = codec({
	read = function(bytes: buffer, offset: number): (Vector2, number)
		return Vector2.new(buffer.readf32(bytes, offset), buffer.readf32(bytes, offset + 4)), offset + 8
	end,
	write = function(bytes: buffer, offset: number, value: Vector2): number
		buffer.writef32(bytes, offset, value.X)
		buffer.writef32(bytes, offset + 4, value.Y)
		return offset + 8
	end,
	size = 8,
})

byName.Vector3S16 = codec({
	read = function(bytes: buffer, offset: number): (Vector3, number)
		return Vector3.new(
			buffer.readi16(bytes, offset),
			buffer.readi16(bytes, offset + 2),
			buffer.readi16(bytes, offset + 4)
		),
			offset + 6
	end,
	write = function(bytes: buffer, offset: number, value: Vector3): number
		buffer.writei16(bytes, offset, math.round(value.X))
		buffer.writei16(bytes, offset + 2, math.round(value.Y))
		buffer.writei16(bytes, offset + 4, math.round(value.Z))
		return offset + 6
	end,
	size = 6,
})

byName.Vector3F24 = codec({
	read = function(bytes: buffer, offset: number): (Vector3, number)
		return Vector3.new(readF24(bytes, offset), readF24(bytes, offset + 3), readF24(bytes, offset + 6)), offset + 9
	end,
	write = function(bytes: buffer, offset: number, value: Vector3): number
		writeF24(bytes, offset, value.X)
		writeF24(bytes, offset + 3, value.Y)
		writeF24(bytes, offset + 6, value.Z)
		return offset + 9
	end,
	size = 9,
})

byName.Vector3F32 = codec({
	read = function(bytes: buffer, offset: number): (Vector3, number)
		return Vector3.new(
			buffer.readf32(bytes, offset),
			buffer.readf32(bytes, offset + 4),
			buffer.readf32(bytes, offset + 8)
		),
			offset + 12
	end,
	write = function(bytes: buffer, offset: number, value: Vector3): number
		buffer.writef32(bytes, offset, value.X)
		buffer.writef32(bytes, offset + 4, value.Y)
		buffer.writef32(bytes, offset + 8, value.Z)
		return offset + 12
	end,
	size = 12,
})

byName.CFrameF24U8 = codec({
	read = function(bytes: buffer, offset: number): (CFrame, number)
		const rotation = CFrame.fromEulerAnglesXYZ(
			readAngleU8(bytes, offset),
			readAngleU8(bytes, offset + 1),
			readAngleU8(bytes, offset + 2)
		)
		const position = Vector3.new(readF24(bytes, offset + 3), readF24(bytes, offset + 6), readF24(bytes, offset + 9))
		return rotation + position, offset + 12
	end,
	write = function(bytes: buffer, offset: number, value: CFrame): number
		const x, y, z = value:ToEulerAnglesXYZ()
		writeAngleU8(bytes, offset, x)
		writeAngleU8(bytes, offset + 1, y)
		writeAngleU8(bytes, offset + 2, z)
		writeF24(bytes, offset + 3, value.X)
		writeF24(bytes, offset + 6, value.Y)
		writeF24(bytes, offset + 9, value.Z)
		return offset + 12
	end,
	size = 12,
})

byName.CFrameF32U8 = codec({
	read = function(bytes: buffer, offset: number): (CFrame, number)
		const rotation = CFrame.fromEulerAnglesXYZ(
			readAngleU8(bytes, offset),
			readAngleU8(bytes, offset + 1),
			readAngleU8(bytes, offset + 2)
		)
		const position = Vector3.new(
			buffer.readf32(bytes, offset + 3),
			buffer.readf32(bytes, offset + 7),
			buffer.readf32(bytes, offset + 11)
		)
		return rotation + position, offset + 15
	end,
	write = function(bytes: buffer, offset: number, value: CFrame): number
		const x, y, z = value:ToEulerAnglesXYZ()
		writeAngleU8(bytes, offset, x)
		writeAngleU8(bytes, offset + 1, y)
		writeAngleU8(bytes, offset + 2, z)
		buffer.writef32(bytes, offset + 3, value.X)
		buffer.writef32(bytes, offset + 7, value.Y)
		buffer.writef32(bytes, offset + 11, value.Z)
		return offset + 15
	end,
	size = 15,
})

byName.CFrameF32U16 = codec({
	read = function(bytes: buffer, offset: number): (CFrame, number)
		const rotation = CFrame.fromEulerAnglesXYZ(
			readAngleU16(bytes, offset),
			readAngleU16(bytes, offset + 2),
			readAngleU16(bytes, offset + 4)
		)
		const position = Vector3.new(
			buffer.readf32(bytes, offset + 6),
			buffer.readf32(bytes, offset + 10),
			buffer.readf32(bytes, offset + 14)
		)
		return rotation + position, offset + 18
	end,
	write = function(bytes: buffer, offset: number, value: CFrame): number
		const x, y, z = value:ToEulerAnglesXYZ()
		writeAngleU16(bytes, offset, x)
		writeAngleU16(bytes, offset + 2, y)
		writeAngleU16(bytes, offset + 4, z)
		buffer.writef32(bytes, offset + 6, value.X)
		buffer.writef32(bytes, offset + 10, value.Y)
		buffer.writef32(bytes, offset + 14, value.Z)
		return offset + 18
	end,
	size = 18,
})

byName.Region3 = codec({
	read = function(bytes: buffer, offset: number): (Region3, number)
		const minimum = Vector3.new(
			buffer.readf32(bytes, offset),
			buffer.readf32(bytes, offset + 4),
			buffer.readf32(bytes, offset + 8)
		)
		const maximum = Vector3.new(
			buffer.readf32(bytes, offset + 12),
			buffer.readf32(bytes, offset + 16),
			buffer.readf32(bytes, offset + 20)
		)
		return Region3.new(minimum, maximum), offset + 24
	end,
	write = function(bytes: buffer, offset: number, value: Region3): number
		const halfSize = value.Size / 2
		const minimum = value.CFrame.Position - halfSize
		const maximum = value.CFrame.Position + halfSize
		buffer.writef32(bytes, offset, minimum.X)
		buffer.writef32(bytes, offset + 4, minimum.Y)
		buffer.writef32(bytes, offset + 8, minimum.Z)
		buffer.writef32(bytes, offset + 12, maximum.X)
		buffer.writef32(bytes, offset + 16, maximum.Y)
		buffer.writef32(bytes, offset + 20, maximum.Z)
		return offset + 24
	end,
	size = 24,
})

-- Values and envelopes are F16 because they can fall outside 0 to 1, as particle sizes do.
byName.NumberSequence = codec({
	read = function(bytes: buffer, offset: number): (NumberSequence, number)
		const count = buffer.readu8(bytes, offset)
		offset += 1
		const keypoints: { NumberSequenceKeypoint } = table.create(count) :: any
		for index = 1, count do
			keypoints[index] = NumberSequenceKeypoint.new(
				readUnit(bytes, offset),
				readF16(bytes, offset + 1),
				readF16(bytes, offset + 3)
			)
			offset += 5
		end
		return NumberSequence.new(keypoints), offset
	end,
	write = function(bytes: buffer, offset: number, value: NumberSequence): number
		const keypoints = value.Keypoints
		buffer.writeu8(bytes, offset, #keypoints)
		offset += 1
		for _, keypoint in keypoints do
			writeUnit(bytes, offset, keypoint.Time)
			writeF16(bytes, offset + 1, keypoint.Value)
			writeF16(bytes, offset + 3, keypoint.Envelope)
			offset += 5
		end
		return offset
	end,
	maxSize = 1 + U8_MAX * 5,
})

byName.ColorSequence = codec({
	read = function(bytes: buffer, offset: number): (ColorSequence, number)
		const count = buffer.readu8(bytes, offset)
		offset += 1
		const keypoints: { ColorSequenceKeypoint } = table.create(count) :: any
		for index = 1, count do
			keypoints[index] = ColorSequenceKeypoint.new(readUnit(bytes, offset), readColor(bytes, offset + 1))
			offset += 4
		end
		return ColorSequence.new(keypoints), offset
	end,
	write = function(bytes: buffer, offset: number, value: ColorSequence): number
		const keypoints = value.Keypoints
		buffer.writeu8(bytes, offset, #keypoints)
		offset += 1
		for _, keypoint in keypoints do
			writeUnit(bytes, offset, keypoint.Time)
			writeColor(bytes, offset + 1, keypoint.Value)
			offset += 4
		end
		return offset
	end,
	maxSize = 1 + U8_MAX * 4,
})

const function characterSetCodec(setName: string, characters: string): Codec
	if characters == "" then
		error(`Postal: {setName} needs at least one character`, 0)
	end
	const characterList = string.split(characters, "")
	const codes: { [number]: number? } = {}
	for index, character in characterList do
		codes[string.byte(character)] = index - 1
	end
	local bits = 0
	while 2 ^ bits < #characterList do
		bits += 1
	end

	return codec({
		read = function(bytes: buffer, offset: number): (string, number)
			const count = buffer.readu8(bytes, offset)
			const parts = table.create(count)
			local bitOffset = (offset + 1) * 8
			for index = 1, count do
				parts[index] = characterList[buffer.readbits(bytes, bitOffset, bits) + 1] or ""
				bitOffset += bits
			end
			return table.concat(parts), offset + 1 + math.ceil(count * bits / 8)
		end,
		write = function(bytes: buffer, offset: number, value: string): number
			const count = #value
			if count > U8_MAX then
				throwLengthError(setName, count, U8_MAX)
			end
			const byteCount = math.ceil(count * bits / 8)
			buffer.writeu8(bytes, offset, count)
			-- Zero first so the unused bits of the last byte are always the same.
			buffer.fill(bytes, offset + 1, 0, byteCount)
			local bitOffset = (offset + 1) * 8
			for index = 1, count do
				const code = codes[string.byte(value, index)]
				if code == nil then
					error(`Postal: "{string.sub(value, index, index)}" is not in {setName}`, 0)
				end
				buffer.writebits(bytes, bitOffset, bits, code)
				bitOffset += bits
			end
			return offset + 1 + byteCount
		end,
		maxSize = 1 + math.ceil(U8_MAX * bits / 8),
		source = { "CharacterSet", characters } :: { any },
	})
end

byName.Characters = characterSetCodec("Characters", " .0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")

const function staticCodec(values: { any }): Codec
	if #values > U8_MAX then
		throwLengthError("Static", #values, U8_MAX)
	end
	const indices = {}
	for index, value in values do
		indices[value] = index
	end
	return codec({
		read = function(bytes: buffer, offset: number): (any, number)
			const index = buffer.readu8(bytes, offset)
			const value = values[index]
			if value == nil then
				error(`Postal: Static has no value {index}`, 0)
			end
			return value, offset + 1
		end,
		write = function(bytes: buffer, offset: number, value: any): number
			const index = if value == nil then nil else indices[value]
			if index == nil then
				error(`Postal: {tostring(value)} is not listed in Static`, 0)
			end
			buffer.writeu8(bytes, offset, index)
			return offset + 1
		end,
		size = 1,
		source = { "Static", values } :: { any },
	})
end

const function enumCodec(enum: Enum): Codec
	const itemsByValue: { [number]: EnumItem? } = {}
	for _, item in enum:GetEnumItems() do
		if item.Value > U16_MAX then
			error(`Postal: {enum} has values too large to send; use Any`, 0)
		end
		itemsByValue[item.Value] = item
	end
	return codec({
		read = function(bytes: buffer, offset: number): (EnumItem, number)
			const value = buffer.readu16(bytes, offset)
			const item = itemsByValue[value]
			if item == nil then
				error(`Postal: {enum} has no item with the value {value}`, 0)
			end
			return item, offset + 2
		end,
		write = function(bytes: buffer, offset: number, value: EnumItem): number
			if value.EnumType ~= enum then
				error(`Postal: {value} is not an item of {enum}`, 0)
			end
			buffer.writeu16(bytes, offset, value.Value)
			return offset + 2
		end,
		size = 2,
		source = { "Enum", enum } :: { any },
	})
end

-- An Any value is a tag byte, then the value. Tables nest and end with a nil tag.
const TAG_NIL = 0
const TAG_NEGATIVE_BASE = 0 -- tags 1 to 4 hold negative integers as U8/U16/U24/U32 magnitudes
const TAG_POSITIVE_BASE = 4 -- tags 5 to 8 hold positive integers the same way
const TAG_F32 = 9
const TAG_F64 = 10
const TAG_STRING = 11
const TAG_BUFFER = 12
const TAG_TABLE = 28
const TAG_STRING_LONG = 29
const TAG_BUFFER_LONG = 30

-- Readers start after the tag byte. Writers write the tag themselves.
const anyReaders: { [number]: Read } = {}
const anyWriters: { [string]: Write } = {}

-- Unknown keys fall through to these, so valid lookups pay nothing for the error messages.
setmetatable(anyReaders, {
	__index = function(_, tag: number): Read
		return function(): (any, number)
			error(`Postal: unknown Any tag {tag}`, 0)
		end
	end,
})

setmetatable(anyWriters, {
	__index = function(_, valueType: string): Write
		return function(): number
			error(`Postal: cannot send a value of type {valueType} as Any`, 0)
		end
	end,
})

const function tagged(tag: number, valueType: string, wireType: Codec)
	const writeValue = wireType.write
	anyReaders[tag] = wireType.read
	anyWriters[valueType] = function(bytes: buffer, offset: number, value: any): number
		buffer.writeu8(bytes, offset, tag)
		return writeValue(bytes, offset + 1, value)
	end
end

anyReaders[TAG_NIL] = function(_bytes: buffer, offset: number): (nil, number)
	return nil, offset
end

anyWriters["nil"] = function(bytes: buffer, offset: number, _value: nil): number
	buffer.writeu8(bytes, offset, TAG_NIL)
	return offset + 1
end

for size, wireType in { byName.NumberU8, byName.NumberU16, byName.NumberU24, byName.NumberU32 } do
	const read = wireType.read
	anyReaders[TAG_NEGATIVE_BASE + size] = function(bytes: buffer, offset: number): (number, number)
		const magnitude, nextOffset = read(bytes, offset)
		return -magnitude, nextOffset
	end
	anyReaders[TAG_POSITIVE_BASE + size] = read
end
anyReaders[TAG_F32] = byName.NumberF32.read
anyReaders[TAG_F64] = byName.NumberF64.read

-- Integers use the smallest size that fits. Other numbers use F32 only when it holds them exactly.
anyWriters.number = function(bytes: buffer, offset: number, value: number): number
	-- -0 is integral but needs the float path to keep its sign.
	if value % 1 == 0 and (value ~= 0 or 1 / value > 0) then
		const magnitude = math.abs(value)
		const tagBase = if value < 0 then TAG_NEGATIVE_BASE else TAG_POSITIVE_BASE
		if magnitude <= U8_MAX then
			buffer.writeu8(bytes, offset, tagBase + 1)
			buffer.writeu8(bytes, offset + 1, magnitude)
			return offset + 2
		elseif magnitude <= U16_MAX then
			buffer.writeu8(bytes, offset, tagBase + 2)
			buffer.writeu16(bytes, offset + 1, magnitude)
			return offset + 3
		elseif magnitude <= U24_MAX then
			buffer.writeu8(bytes, offset, tagBase + 3)
			buffer.writebits(bytes, (offset + 1) * 8, 24, magnitude)
			return offset + 4
		elseif magnitude <= U32_MAX then
			buffer.writeu8(bytes, offset, tagBase + 4)
			buffer.writeu32(bytes, offset + 1, magnitude)
			return offset + 5
		end
	else
		buffer.writef32(bytes, offset + 1, value)
		if buffer.readf32(bytes, offset + 1) == value then
			buffer.writeu8(bytes, offset, TAG_F32)
			return offset + 5
		end
	end
	buffer.writeu8(bytes, offset, TAG_F64)
	buffer.writef64(bytes, offset + 1, value)
	return offset + 9
end

const writeShortString = byName.String.write
const writeLongString = byName.StringLong.write
anyReaders[TAG_STRING] = byName.String.read
anyReaders[TAG_STRING_LONG] = byName.StringLong.read
anyWriters.string = function(bytes: buffer, offset: number, value: string): number
	if #value <= U8_MAX then
		buffer.writeu8(bytes, offset, TAG_STRING)
		return writeShortString(bytes, offset + 1, value)
	end
	buffer.writeu8(bytes, offset, TAG_STRING_LONG)
	return writeLongString(bytes, offset + 1, value)
end

const writeShortBuffer = byName.Buffer.write
const writeLongBuffer = byName.BufferLong.write
anyReaders[TAG_BUFFER] = byName.Buffer.read
anyReaders[TAG_BUFFER_LONG] = byName.BufferLong.read
anyWriters.buffer = function(bytes: buffer, offset: number, value: buffer): number
	if buffer.len(value) <= U8_MAX then
		buffer.writeu8(bytes, offset, TAG_BUFFER)
		return writeShortBuffer(bytes, offset + 1, value)
	end
	buffer.writeu8(bytes, offset, TAG_BUFFER_LONG)
	return writeLongBuffer(bytes, offset + 1, value)
end

tagged(13, "Instance", byName.Instance)
tagged(14, "boolean", byName.Boolean8)
tagged(15, "NumberRange", byName.NumberRange)
tagged(16, "BrickColor", byName.BrickColor)
tagged(17, "Color3", byName.Color3)
tagged(18, "UDim", byName.UDim)
tagged(19, "UDim2", byName.UDim2)
tagged(20, "Rect", byName.Rect)
tagged(21, "Vector2", byName.Vector2F32)
tagged(22, "Vector3", byName.Vector3F32)
tagged(23, "CFrame", byName.CFrameF32U16)
tagged(24, "Region3", byName.Region3)
tagged(25, "NumberSequence", byName.NumberSequence)
tagged(26, "ColorSequence", byName.ColorSequence)

-- Any enum can appear here, so its name is sent with the value.
const enumsByName: { [string]: Enum? } = {}
for _, enum in Enum:GetEnums() do
	enumsByName[tostring(enum)] = enum
end

tagged(
	27,
	"EnumItem",
	codec({
		read = function(bytes: buffer, offset: number): (EnumItem?, number)
			const name, nextOffset = byName.String.read(bytes, offset)
			const enum = enumsByName[name]
			-- Studio's type checker mistakes FromValue for an item of the enum, so the cast hides the call from it.
			const item = if enum == nil then nil else (enum :: any):FromValue(buffer.readu32(bytes, nextOffset))
			return item, nextOffset + 4
		end,
		write = function(bytes: buffer, offset: number, value: EnumItem): number
			const nextOffset = byName.String.write(bytes, offset, tostring(value.EnumType))
			buffer.writeu32(bytes, nextOffset, value.Value)
			return nextOffset + 4
		end,
	})
)

anyReaders[TAG_TABLE] = function(bytes: buffer, offset: number): ({ [any]: any }, number)
	const value = {}
	while true do
		const keyTag = buffer.readu8(bytes, offset)
		if keyTag == TAG_NIL then
			return value, offset + 1
		end
		local key, item
		key, offset = anyReaders[keyTag](bytes, offset + 1)
		item, offset = anyReaders[buffer.readu8(bytes, offset)](bytes, offset + 1)
		-- A key arrives as nil when it was an Instance this side cannot see, and NaN is never a valid key.
		if key ~= nil and key == key then
			value[key] = item
		end
	end
end

anyWriters.table = function(bytes: buffer, offset: number, value: { [any]: any }): number
	buffer.writeu8(bytes, offset, TAG_TABLE)
	offset += 1
	for key, item in value do
		offset = anyWriters[typeof(key)](bytes, offset, key)
		offset = anyWriters[typeof(item)](bytes, offset, item)
	end
	buffer.writeu8(bytes, offset, TAG_NIL)
	return offset + 1
end

byName.Any = codec({
	read = function(bytes: buffer, offset: number): (any, number)
		return anyReaders[buffer.readu8(bytes, offset)](bytes, offset + 1)
	end,
	write = function(bytes: buffer, offset: number, value: any): number
		return anyWriters[typeof(value)](bytes, offset, value)
	end,
	usesInstances = true,
})

const Codecs = {
	byName = byName,
	codec = codec,
	isCodec = isCodec,
	characterSetCodec = characterSetCodec,
	staticCodec = staticCodec,
	enumCodec = enumCodec,
	throwLengthError = throwLengthError,
	createCursor = createCursor,
	writePacket = writePacket,
	serialize = serialize,
	serializePlain = serializePlain,
	plainSerializer = plainSerializer,
	truncate = truncate,
	beginRead = beginRead,
	remainingInstances = remainingInstances,
}

return Codecs
