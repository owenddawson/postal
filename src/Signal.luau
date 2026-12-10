--!strict
--!native
--!optimize 2

const ThreadPool = require(script.Parent.ThreadPool)

export type Connection = {
	Connected: boolean,
	Disconnect: (self: Connection) -> (),
}

export type Signal<T... = ()> = {
	Connect: (self: Signal<T...>, callback: (T...) -> ()) -> Connection,
	Once: (self: Signal<T...>, callback: (T...) -> ()) -> Connection,
	Wait: (self: Signal<T...>) -> T...,
	Fire: (self: Signal<T...>, T...) -> (),
}

-- A signal is the sentinel of a circular doubly linked list of its connections.
type Node = {
	previous: Node,
	next: Node,
	Connected: boolean,
	isOnce: boolean,
	-- Set only by Disconnect. Connected is also false for a Once callback that is still waiting to run.
	isCancelled: boolean,
	callback: ((...any) -> ())?,
	thread: thread?,
}

--[=[
	@class Connection

	Returned by `Signal:Connect` and `Signal:Once`.
]=]

--[=[
	@within Connection
	@prop Connected boolean
	@readonly
]=]

const ConnectionMethods = {}
ConnectionMethods.__index = ConnectionMethods

--[=[
	@class Signal

	The type of `OnServerEvent` and `OnClientEvent`. Callbacks are deferred, like
	Roblox's default signal behavior.
]=]
const SignalMethods = {}
SignalMethods.__index = SignalMethods

const function link(signal: Node, isOnce: boolean, callback: ((...any) -> ())?, thread: thread?): Node
	const node: Node = setmetatable({
		previous = signal.previous,
		next = signal,
		Connected = true,
		isOnce = isOnce,
		isCancelled = false,
		callback = callback,
		thread = thread,
	}, ConnectionMethods) :: any
	signal.previous.next = node
	signal.previous = node
	return node
end

-- Leaves node.next intact so Fire can keep walking past a node it just removed.
const function unlink(node: Node)
	node.Connected = false
	node.previous.next = node.next
	node.next.previous = node.previous
end

--[=[
	@within Connection
	@method Disconnect

	Stops the callback from being called again, including for events that have
	already fired but not reached it yet.
]=]
function ConnectionMethods.Disconnect(self: Node)
	self.isCancelled = true
	-- Unlinking twice would splice stale neighbours back in and silently drop other connections.
	if self.Connected then
		unlink(self)
	end
end

--[=[
	@within Signal
	@method Connect
	@param callback (T...) -> ()
	@return Connection

	Calls the callback every time the signal fires.

	```lua
	Packets.Chat.OnClientEvent:Connect(function(message)
		print(message)
	end)
	```
]=]
function SignalMethods.Connect(self: Node, callback: (...any) -> ()): Connection
	return link(self, false, callback, nil) :: any
end

--[=[
	@within Signal
	@method Once
	@param callback (T...) -> ()
	@return Connection

	Calls the callback the next time the signal fires, then disconnects.
]=]
function SignalMethods.Once(self: Node, callback: (...any) -> ()): Connection
	return link(self, true, callback, nil) :: any
end

--[=[
	@within Signal
	@method Wait
	@yields
	@return T...

	Yields until the signal fires and returns its values.
]=]
function SignalMethods.Wait(self: Node): ...any
	link(self, true, nil, coroutine.running())
	return coroutine.yield()
end

const function runUnlessCancelled(node: Node, callback: (...any) -> (), ...: any)
	if not node.isCancelled then
		callback(...)
	end
end

function SignalMethods.Fire(self: Node, ...: any)
	-- Callbacks are deferred, so nothing modifies the list while this loop walks it.
	local node = self.next
	while node ~= self do
		const callback = node.callback
		if callback ~= nil then
			ThreadPool.defer(runUnlessCancelled, node, callback, ...)
		else
			task.defer(node.thread :: thread, ...)
		end
		if node.isOnce then
			unlink(node)
		end
		node = node.next
	end
end

const Signal = {}

function Signal.new<T...>(): Signal<T...>
	const signal = setmetatable({}, SignalMethods) :: any
	signal.previous = signal
	signal.next = signal
	return signal
end

return Signal
