--!strict
const ReplicatedStorage = game:GetService("ReplicatedStorage")
const ServerStorage = game:GetService("ServerStorage")

const RunUnitTest = require(ServerStorage.UnitTest.RunUnitTest)
const Signal = require(ReplicatedStorage.Postal.Signal)

return function(t: RunUnitTest.Context)
	const expect = t.expect

	t.test("Connect receives every fire with its arguments", function()
		const signal: Signal.Signal<number, string> = Signal.new()
		const received = {}
		signal:Connect(function(number, text)
			table.insert(received, `{number}:{text}`)
		end)
		signal:Fire(1, "x")
		signal:Fire(2, "y")
		task.wait()
		expect.equal(table.concat(received, ","), "1:x,2:y")
	end)

	t.test("Once fires a single time", function()
		const signal: Signal.Signal<> = Signal.new()
		local count = 0
		const connection = signal:Once(function()
			count += 1
		end)
		signal:Fire()
		signal:Fire()
		task.wait()
		expect.equal(count, 1)
		expect.equal(connection.Connected, false)
	end)

	t.test("disconnecting cancels calls that have not run yet", function()
		const signal: Signal.Signal<> = Signal.new()
		local count = 0
		local connection: Signal.Connection
		connection = signal:Connect(function()
			count += 1
			connection:Disconnect()
		end)
		const once = signal:Once(function()
			count += 10
		end)
		signal:Fire()
		signal:Fire()
		once:Disconnect()
		task.wait()
		expect.equal(count, 1)
	end)

	t.test("Wait returns the fired arguments", function()
		const signal: Signal.Signal<string, number?, number> = Signal.new()
		task.defer(function()
			signal:Fire("a", nil, 3)
		end)
		const first, second, third = signal:Wait()
		expect.equal(first, "a")
		expect.equal(second, nil)
		expect.equal(third, 3)
	end)

	t.test("disconnecting twice keeps other connections", function()
		const signal: Signal.Signal<> = Signal.new()
		const fired = {}
		const first = signal:Connect(function()
			table.insert(fired, "first")
		end)
		const second = signal:Connect(function()
			table.insert(fired, "second")
		end)
		const third = signal:Connect(function()
			table.insert(fired, "third")
		end)
		second:Disconnect()
		first:Disconnect()
		second:Disconnect()
		signal:Fire()
		task.wait()
		third:Disconnect()
		signal:Fire()
		task.wait()
		expect.equal(table.concat(fired, ","), "third")
	end)
end
