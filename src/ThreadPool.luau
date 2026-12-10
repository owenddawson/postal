--!strict
--!native
--!optimize 2

const freeThreads: { thread } = {}

-- A callback that yields or errors keeps its thread, so the pool never holds a busy one.
const function runAndRelease(callback: (...any) -> (), ...: any)
	callback(...)
	table.insert(freeThreads, coroutine.running())
end

const function waitForWorkAsync()
	while true do
		runAndRelease(coroutine.yield())
	end
end

const function takeThread(): thread
	return table.remove(freeThreads) or task.spawn(waitForWorkAsync)
end

const ThreadPool = {}

function ThreadPool.defer(callback: (...any) -> (), ...: any): thread
	return task.defer(takeThread(), callback, ...)
end

function ThreadPool.delay(seconds: number, callback: (...any) -> (), ...: any): thread
	return task.delay(seconds, takeThread(), callback, ...)
end

return ThreadPool
