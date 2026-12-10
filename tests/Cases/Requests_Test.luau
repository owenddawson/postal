--!strict
const ReplicatedStorage = game:GetService("ReplicatedStorage")
const ServerStorage = game:GetService("ServerStorage")

const Requests = require(ReplicatedStorage.Postal.Requests)
const RunUnitTest = require(ServerStorage.UnitTest.RunUnitTest)

return function(t: RunUnitTest.Context)
	const expect = t.expect

	t.test("a reply wakes the request that is waiting on it", function()
		const pending = Requests.new()
		const requester = { ResponseTimeout = 1, ResponseTimeoutValue = "timed out" }
		const id = Requests.allocateId(pending)
		task.defer(function()
			Requests.resolve(pending, id, requester, "reply")
		end)
		expect.equal(Requests.awaitAsync(pending, id, requester, false), "reply")
		expect.equal(pending.count, 0)
	end)

	t.test("a request that reports success tells a reply from a timeout", function()
		const pending = Requests.new()
		const requester = { ResponseTimeout = 0.05, ResponseTimeoutValue = "timed out" }
		const answered = Requests.allocateId(pending)
		task.defer(function()
			Requests.resolve(pending, answered, requester, nil)
		end)
		const success, reply = Requests.awaitAsync(pending, answered, requester, true)
		expect.equal(success, true)
		expect.equal(reply, nil)

		const ignored = Requests.allocateId(pending)
		expect.equal(select("#", Requests.awaitAsync(pending, ignored, requester, true)), 1)

		const abandoned = Requests.allocateId(pending)
		task.defer(Requests.settleAll, pending)
		expect.equal((Requests.awaitAsync(pending, abandoned, requester, true)), false)
	end)

	t.test("a reply for a different packet is ignored", function()
		const pending = Requests.new()
		const requester = { ResponseTimeout = 0.1, ResponseTimeoutValue = "timed out" }
		const other = { ResponseTimeout = 0.1, ResponseTimeoutValue = nil }
		const id = Requests.allocateId(pending)
		task.defer(function()
			Requests.resolve(pending, id, other, "reply")
		end)
		expect.equal(Requests.awaitAsync(pending, id, requester, false), "timed out")
	end)

	t.test("a timed-out id is not reused while its reply may still arrive", function()
		const pending = Requests.new()
		const requester = { ResponseTimeout = 0.05, ResponseTimeoutValue = "timed out" }
		const id = Requests.allocateId(pending)
		expect.equal(Requests.awaitAsync(pending, id, requester, false), "timed out")
		for _ = 1, 32768 do
			expect.equal(Requests.allocateId(pending) == id, false)
		end
		expect.equal(Requests.resolve(pending, id, requester, "late"), false)
	end)
end
