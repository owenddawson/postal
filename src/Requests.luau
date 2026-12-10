--!strict
--!native
--!optimize 2

const ThreadPool = require(script.Parent.ThreadPool)

export type Requester = {
	ResponseTimeout: number,
	ResponseTimeoutValue: any,
}

type PendingRequest = {
	thread: thread,
	timeout: thread,
	requester: Requester,
	reportsSuccess: boolean,
}

export type PendingRequests = {
	nextId: number,
	count: number,
	requests: { [number]: PendingRequest },
	-- When each recent id timed out. Its reply may still arrive.
	timedOut: { [number]: number? },
}

const MAX_PENDING_REQUESTS = 128
-- A request id is a U16: 15 bits of id and a top bit that marks the reply.
const ID_COUNT = 32768
-- A timed-out id is not reused for this long, so a late reply cannot answer a newer request.
const LATE_REPLY_SECONDS = 60
const RESPONSE_FLAG = 32768

const Requests = {
	RESPONSE_FLAG = RESPONSE_FLAG,
}

function Requests.new(): PendingRequests
	return {
		nextId = 0,
		count = 0,
		requests = {},
		timedOut = {},
	}
end

function Requests.allocateId(pending: PendingRequests): number
	if pending.count >= MAX_PENDING_REQUESTS then
		error(`Postal: cannot have more than {MAX_PENDING_REQUESTS} pending requests`, 0)
	end
	const requests = pending.requests
	const timedOut = pending.timedOut
	const recent = os.clock() - LATE_REPLY_SECONDS
	local id = pending.nextId
	for _ = 1, ID_COUNT do
		if requests[id] == nil and (timedOut[id] or recent) <= recent then
			break
		end
		id = (id + 1) % ID_COUNT
	end
	-- If every free id timed out recently, the loop above ends where it started. Take the next unused id anyway.
	while requests[id] ~= nil do
		id = (id + 1) % ID_COUNT
	end
	timedOut[id] = nil
	pending.nextId = (id + 1) % ID_COUNT
	return id
end

const function resumeWithoutReply(request: PendingRequest)
	if request.reportsSuccess then
		task.defer(request.thread, false)
	else
		task.defer(request.thread, request.requester.ResponseTimeoutValue)
	end
end

const function timeOut(pending: PendingRequests, id: number)
	const request = pending.requests[id]
	if request == nil then
		return
	end
	pending.requests[id] = nil
	pending.count -= 1
	pending.timedOut[id] = os.clock()
	resumeWithoutReply(request)
end

function Requests.awaitAsync(
	pending: PendingRequests,
	id: number,
	requester: Requester,
	reportsSuccess: boolean
): ...any
	pending.requests[id] = {
		thread = coroutine.running(),
		timeout = ThreadPool.delay(requester.ResponseTimeout, timeOut, pending, id),
		requester = requester,
		reportsSuccess = reportsSuccess,
	}
	pending.count += 1
	return coroutine.yield()
end

function Requests.resolve(pending: PendingRequests?, id: number, requester: Requester, ...: any): boolean
	if pending == nil then
		return false
	end
	const request = pending.requests[id]
	if request == nil then
		-- The late reply has come, so the id is safe to use again.
		pending.timedOut[id] = nil
		return false
	end
	if request.requester ~= requester then
		return false
	end
	pending.requests[id] = nil
	pending.count -= 1
	task.cancel(request.timeout)
	if request.reportsSuccess then
		task.defer(request.thread, true, ...)
	else
		task.defer(request.thread, ...)
	end
	return true
end

function Requests.settleAll(pending: PendingRequests)
	for id, request in pending.requests do
		pending.requests[id] = nil
		task.cancel(request.timeout)
		resumeWithoutReply(request)
	end
	pending.count = 0
end

return Requests
