--!strict
const ReplicatedStorage = game:GetService("ReplicatedStorage")
const ServerStorage = game:GetService("ServerStorage")

const Postal = require(ReplicatedStorage.Postal)
const RunUnitTest = require(ServerStorage.UnitTest.RunUnitTest)

const INTEGER_RANGES: { [string]: { number } } = {
	NumberS8 = { -128, 127 },
	NumberS16 = { -32768, 32767 },
	NumberS24 = { -8388608, 8388607 },
	NumberS32 = { -2147483648, 2147483647 },
	NumberU8 = { 0, 255 },
	NumberU16 = { 0, 65535 },
	NumberU24 = { 0, 16777215 },
	NumberU32 = { 0, 4294967295 },
}

local packetCount = 0

const function createPacket(...: any): any
	packetCount += 1
	return (Postal :: any)(`Types{packetCount}`, ...)
end

const function roundTrip(schema: any, value: any): any
	const packet = createPacket(schema)
	return packet:Deserialize(packet:Serialize(value))
end

return function(t: RunUnitTest.Context)
	const expect = t.expect

	t.test("a static list sends one byte and rejects other values", function()
		const packet = createPacket(Postal.Static({ "Ready", "Busy" }))
		const serialized = packet:Serialize("Busy")
		expect.equal(buffer.len(serialized), 1)
		expect.equal(packet:Deserialize(serialized), "Busy")
		expect.throws(function()
			packet:Serialize("Gone")
		end, "Gone is not listed in Static")
		expect.throws(function()
			packet:Serialize(nil)
		end, "nil is not listed in Static")
		for _, index in { 0, 3 } do
			expect.throws(function()
				packet:Deserialize(buffer.fromstring(string.char(index)))
			end, `Static has no value {index}`)
		end
	end)

	t.test("an enum sends two bytes and rejects other enums", function()
		const packet = createPacket(Postal.Enum(Enum.KeyCode))
		const serialized = packet:Serialize(Enum.KeyCode.A)
		expect.equal(buffer.len(serialized), 2)
		expect.equal(packet:Deserialize(serialized), Enum.KeyCode.A)
		expect.throws(function()
			packet:Serialize(Enum.Material.Wood)
		end, "is not an item of")
		expect.throws(function()
			packet:Deserialize(buffer.fromstring("\255\255"))
		end, "has no item with the value 65535")
	end)

	t.test("an optional carries nil or its value", function()
		expect.equal(roundTrip(Postal.Optional(Postal.NumberU8), nil), nil)
		expect.equal(roundTrip(Postal.Optional(Postal.NumberU8), 0), 0)
		expect.equal(roundTrip(Postal.Optional(Postal.Boolean8), false), false)
		expect.equal(roundTrip(Postal.Optional(Postal.Instance), ReplicatedStorage), ReplicatedStorage)
		expect.equal(roundTrip(Postal.Optional({ Postal.String }), { "a", "b" })[2], "b")

		const schema = { name = Postal.String, guild = Postal.Optional(Postal.String) }
		expect.equal(roundTrip(schema, { name = "a" }).guild, nil)
		expect.equal(roundTrip(schema, { name = "a", guild = "b" }).guild, "b")

		const packet = createPacket(Postal.Optional(Postal.NumberU8), Postal.NumberU8)
		const first, second = packet:Deserialize(packet:Serialize(nil, 5))
		expect.equal(first, nil)
		expect.equal(second, 5)
	end)

	t.test("integers round-trip at both ends of their range", function()
		for name, range in INTEGER_RANGES do
			for _, value in range do
				expect.equal(roundTrip((Postal :: any)[name], value), value)
			end
		end
	end)

	t.test("small floats handle rounding, overflow and tiny values", function()
		expect.equal(roundTrip(Postal.NumberF16, 1.9996), 2)
		expect.equal(roundTrip(Postal.NumberF16, 65504), 65504)
		expect.equal(roundTrip(Postal.NumberF16, 70000), math.huge)
		expect.near(roundTrip(Postal.NumberF24, 1e-12), 1e-12, 2 ^ -48)
		expect.equal(1 / roundTrip(Postal.NumberF24, -0), -math.huge)
	end)

	t.test("over-long strings and buffers throw", function()
		expect.equal(#roundTrip(Postal.String, string.rep("a", 255)), 255)
		expect.throws(function()
			roundTrip(Postal.String, string.rep("a", 256))
		end, "String length 256 exceeds the maximum of 255")
		expect.throws(function()
			roundTrip(Postal.Buffer, buffer.create(256))
		end, "Buffer length 256")
	end)

	t.test("arrays and structs nest", function()
		const packet = createPacket({ { name = Postal.String, scores = { Postal.NumberU8 } } }, Postal.NumberU8)
		const players, trailing = packet:Deserialize(packet:Serialize({ { name = "Ada", scores = { 1, 2 } } }, 42))
		expect.equal(players[1].name, "Ada")
		expect.equal(players[1].scores[2], 2)
		expect.equal(trailing, 42)
	end)

	t.test("a struct can mix index 1 with named fields", function()
		const decoded = roundTrip({ [1] = Postal.NumberU8, label = Postal.String }, { [1] = 7, label = "keep" })
		expect.equal(decoded[1], 7)
		expect.equal(decoded.label, "keep")
	end)

	t.test("CFrames keep their position and rotation", function()
		const value = CFrame.fromEulerAnglesXYZ(-0.5, 1, 2) + Vector3.new(1, 2, 3)
		const decoded = roundTrip(Postal.CFrameF32U16, value)
		expect.equal(decoded.Position, value.Position)
		expect.near(decoded.LookVector:Dot(value.LookVector), 1, 1e-4)
	end)

	t.test("a character set packs its characters and rejects others", function()
		expect.equal(roundTrip(Postal.Characters, "Hello World 2026."), "Hello World 2026.")
		expect.throws(function()
			roundTrip(Postal.Characters, "hi!")
		end, '"!" is not in Characters')

		const packet = createPacket(Postal.CharacterSet("0123456789ABCDEF"))
		const serialized = packet:Serialize("7F3A")
		expect.equal(buffer.len(serialized), 1 + 2)
		expect.equal(packet:Deserialize(serialized), "7F3A")
		expect.equal(roundTrip(Postal.CharacterSet("a"), "aaa"), "aaa")
		expect.throws(function()
			packet:Serialize("G")
		end, '"G" is not in CharacterSet')
		expect.throws(function()
			Postal.CharacterSet("")
		end, "needs at least one character")
	end)

	t.test("Any carries every enum item", function()
		const packet = createPacket(Postal.Any)
		for _, enum in Enum:GetEnums() do
			for _, item in enum:GetEnumItems() do
				expect.equal(packet:Deserialize(packet:Serialize(item)), item)
			end
		end
	end)

	t.test("an enum with values over two bytes throws", function()
		expect.throws(function()
			Postal.Enum(Enum.ReservedHighlightId)
		end, "has values too large to send")
	end)

	t.test("Any keeps every value exactly", function()
		const long = string.rep("x", 1000)
		const decoded = roundTrip(Postal.Any, {
			negative = -300,
			large = 2 ^ 40,
			decimal = 0.1,
			long = long,
			nested = { list = { 1, 2, 3 } },
		})
		expect.equal(decoded.negative, -300)
		expect.equal(decoded.large, 2 ^ 40)
		expect.equal(decoded.decimal, 0.1)
		expect.equal(decoded.long, long)
		expect.equal(decoded.nested.list[3], 3)
		expect.throws(function()
			roundTrip(Postal.Any, function() end)
		end, "cannot send a value of type function as Any")
	end)

	t.test("a nil Instance keeps later instances in place", function()
		const part = Instance.new("Part")
		const packet = createPacket(Postal.Instance, Postal.Instance)
		const first, second = packet:Deserialize(packet:Serialize(nil, part))
		expect.equal(first, nil)
		expect.equal(second, part)
	end)

	t.test("forged lengths are rejected", function()
		const forged = buffer.create(2)
		buffer.writeu16(forged, 0, 60000)
		expect.throws(function()
			createPacket(Postal.BufferLong):Deserialize(forged)
		end, "buffer length exceeds the remaining data")
		expect.throws(function()
			createPacket({ Postal.NumberU8 }):Deserialize(forged)
		end, "array length 60000 exceeds the remaining data")
	end)
end
