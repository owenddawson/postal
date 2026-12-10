--!strict
-- Buffers saved with Serialize stay readable across versions only while these bytes do not change.

const ReplicatedStorage = game:GetService("ReplicatedStorage")
const ServerStorage = game:GetService("ServerStorage")

const Postal = require(ReplicatedStorage.Postal)
const RunUnitTest = require(ServerStorage.UnitTest.RunUnitTest)

type Case = { name: string, bytes: string, schema: { any }, values: { any } }

const OPTIONAL_STATUS = Postal.Optional(Postal.Static({ "Ready", "Busy" }))

const CASES: { Case } = {
	{
		name = "integers",
		bytes = "fbd4fe90ee7e006cca88c860ea0024f400286bee",
		schema = {
			Postal.NumberS8,
			Postal.NumberS16,
			Postal.NumberS24,
			Postal.NumberS32,
			Postal.NumberU8,
			Postal.NumberU16,
			Postal.NumberU24,
			Postal.NumberU32,
		},
		values = { -5, -300, -70000, -2000000000, 200, 60000, 16000000, 4000000000 },
	},
	{
		name = "floats",
		bytes = "003e0888496952cdcccc3d182d4454fb210940",
		schema = { Postal.NumberF16, Postal.NumberF16, Postal.NumberF24, Postal.NumberF32, Postal.NumberF64 },
		values = { 1.5, -0.000123, 1234.5678, 0.1, math.pi },
	},
	{
		name = "packed",
		bytes = "c3018dc7",
		schema = { Postal.NumberU4, Postal.Boolean8, Postal.Boolean1, Postal.BooleanNumber },
		values = {
			{ 3, 12 },
			true,
			{ true, false, true, true, false, false, false, true },
			{ Boolean = true, Number = 99 },
		},
	},
	{
		name = "strings",
		bytes = "0568656c6c6f04006c6f6e6705930b2c01026162030078797a",
		schema = { Postal.String, Postal.StringLong, Postal.Characters, Postal.Buffer, Postal.BufferLong },
		values = { "hello", "long", "Hi 9.", buffer.fromstring("ab"), buffer.fromstring("xyz") },
	},
	{
		name = "datatypes",
		bytes = "0ac81e1500bc02f4fff401040006ff2c010000803f0000004000004040000080400000003f0000104100000000000000000000000000000040000080400000c040",
		schema = {
			Postal.Color3,
			Postal.BrickColor,
			Postal.UDim,
			Postal.UDim2,
			Postal.Rect,
			Postal.NumberRange,
			Postal.Region3,
		},
		values = {
			Color3.fromRGB(10, 200, 30),
			BrickColor.new(21),
			UDim.new(0.7, -12),
			UDim2.new(0.5, 4, -0.25, 300),
			Rect.new(1, 2, 3, 4),
			NumberRange.new(0.5, 9),
			Region3.new(Vector3.new(0, 0, 0), Vector3.new(2, 4, 6)),
		},
	},
	{
		name = "vectors",
		bytes = "0300fcff00803e0020d1cdcccc3d000000400100feff2c0100a0448d00000000c1cdcccc3dcdcc4c3e9a99993e",
		schema = {
			Postal.Vector2S16,
			Postal.Vector2F24,
			Postal.Vector2F32,
			Postal.Vector3S16,
			Postal.Vector3F24,
			Postal.Vector3F32,
		},
		values = {
			Vector2.new(3, -4),
			Vector2.new(1.25, -800),
			Vector2.new(0.1, 2),
			Vector3.new(1, -2, 300),
			Vector3.new(10.5, 1e-12, -3),
			Vector3.new(0.1, 0.2, 0.3),
		},
	},
	{
		name = "cframes",
		bytes = "14d75100003e000040000041f61f86000020c10000003f0000c642be28be28be28cdcccc3dcdcc4c3e9a99993e",
		schema = { Postal.CFrameF24U8, Postal.CFrameF32U8, Postal.CFrameF32U16 },
		values = {
			CFrame.fromEulerAnglesXYZ(0.5, -1, 2) + Vector3.new(1, 2, 3),
			CFrame.fromEulerAnglesXYZ(-0.25, 0.75, -3) + Vector3.new(-10, 0.5, 99),
			CFrame.fromEulerAnglesXYZ(1, 1, 1) + Vector3.new(0.1, 0.2, 0.3),
		},
	},
	{
		name = "sequences and lists",
		bytes = "020000450038ff004000000200ff0000ff0000ff6100010200",
		schema = {
			Postal.NumberSequence,
			Postal.ColorSequence,
			Postal.Enum(Enum.KeyCode),
			OPTIONAL_STATUS,
			OPTIONAL_STATUS,
		},
		values = {
			NumberSequence.new({
				NumberSequenceKeypoint.new(0, 5, 0.5),
				NumberSequenceKeypoint.new(1, 2),
			}),
			ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.new(1, 0, 0)),
				ColorSequenceKeypoint.new(1, Color3.new(0, 0, 1)),
			}),
			Enum.KeyCode.A,
			"Busy",
			nil,
		},
	},
	{
		name = "enum in any",
		bytes = "1b074b6579436f646561000000",
		schema = { Postal.Any },
		values = { Enum.KeyCode.A },
	},
	{
		name = "any",
		bytes = "0507022c01077011010a0000000000007042090000003f0a9a9999999999b93f0b0268691c0501050105020b016105030e010504160000803f000000400000404000",
		schema = {
			Postal.Any,
			Postal.Any,
			Postal.Any,
			Postal.Any,
			Postal.Any,
			Postal.Any,
			Postal.Any,
			Postal.Any,
		},
		values = {
			7,
			-300,
			70000,
			2 ^ 40,
			0.5,
			0.1,
			"hi",
			{ 1, "a", true, Vector3.new(1, 2, 3) },
		},
	},
	{
		name = "struct and array",
		bytes = "010268690503000100020003000300010001000002000203",
		schema = {
			{ b = Postal.NumberU8, a = Postal.String, [2] = Postal.Boolean8 },
			{ Postal.NumberU16 },
			{ { Postal.NumberU8 } },
		},
		values = { { b = 5, a = "hi", [2] = true }, { 1, 2, 3 }, { { 1 }, {}, { 2, 3 } } },
	},
}

const function toHex(value: buffer): string
	const parts = table.create(buffer.len(value))
	for index = 0, buffer.len(value) - 1 do
		parts[index + 1] = string.format("%02x", buffer.readu8(value, index))
	end
	return table.concat(parts)
end

return function(t: RunUnitTest.Context)
	for index, case in CASES do
		t.test(case.name, function()
			const packet = (Postal :: any)(`Wire{index}`, table.unpack(case.schema))
			const serialized = packet:Serialize(table.unpack(case.values, 1, #case.schema))
			t.expect.equal(toHex(serialized), case.bytes)
		end)
	end
end
