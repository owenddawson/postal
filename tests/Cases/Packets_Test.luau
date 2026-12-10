--!strict
const ReplicatedStorage = game:GetService("ReplicatedStorage")
const ServerStorage = game:GetService("ServerStorage")

const Postal = require(ReplicatedStorage.Postal)
const RunUnitTest = require(ServerStorage.UnitTest.RunUnitTest)

return function(t: RunUnitTest.Context)
	const expect = t.expect
	const create = Postal :: any

	const function createProfile(status: string): any
		return create("PacketsProfile", {
			name = Postal.String,
			tags = { Postal.Optional(Postal.String) },
			status = Postal.Static({ "Ready", status }),
		}, Postal.Enum(Enum.KeyCode))
	end

	t.test("reusing a name with the same types returns the same packet", function()
		const packet = createProfile("Busy")
		expect.equal(createProfile("Busy"), packet)
		expect.equal(create("PacketsProfile"), packet)
	end)

	t.test("reusing a name with different types throws", function()
		createProfile("Busy")
		expect.throws(function()
			createProfile("Away")
		end, "already exists with different types")
		expect.throws(function()
			create("PacketsProfile", Postal.String)
		end, "already exists with different types")
	end)

	t.test("changing a response throws", function()
		const packet = create("PacketsReply"):Response(Postal.String)
		expect.equal(packet:Response(Postal.String), packet)
		expect.throws(function()
			packet:Response(Postal.NumberU8)
		end, "already has a response with different types")
	end)

	t.test("a name Roblox does not allow throws", function()
		expect.throws(function()
			create("Two words")
		end, '"Two words" is not a valid name')
	end)

	t.test("the other side's event explains itself", function()
		expect.throws(function()
			create("PacketsEvent").OnClientEvent:Connect(print)
		end, "use OnServerEvent on the server")
	end)

	t.test("TryFireClient needs a response", function()
		expect.throws(function()
			create("PacketsEvent"):TryFireClient(nil)
		end, "has no response to wait for")
		expect.throws(function()
			create("PacketsReply"):TryFire()
		end, "use TryFireClient on the server")
	end)
end
