--!strict
--!native
--!optimize 2

const Players = game:GetService("Players")
const RunService = game:GetService("RunService")

const Codecs = require(script.Serializer.Codecs)
const Requests = require(script.Requests)
const Serializer = require(script.Serializer)
const Signal = require(script.Signal)
const ThreadPool = require(script.ThreadPool)

export type Signal<T... = ()> = Signal.Signal<T...>
export type Connection = Signal.Connection
export type Types = Serializer.Types

export type Packet<A... = (), B... = ()> = {
	Name: string,
	ResponseTimeout: number,
	ResponseTimeoutValue: any,
	OnServerEvent: Signal<(Player, A...)>,
	OnClientEvent: Signal<A...>,
	OnServerInvoke: ((player: Player, A...) -> B...)?,
	OnClientInvoke: ((A...) -> B...)?,
	Fire: (self: Packet<A..., B...>, A...) -> B...,
	FireClient: (self: Packet<A..., B...>, player: Player, A...) -> B...,
	TryFire: (self: Packet<A..., B...>, A...) -> (boolean, B...),
	TryFireClient: (self: Packet<A..., B...>, player: Player, A...) -> (boolean, B...),
	Serialize: (self: Packet<A..., B...>, A...) -> (buffer, { Instance }?),
	Deserialize: (self: Packet<A..., B...>, serialized: buffer, instances: { Instance }?) -> A...,
}

-- A packet without a reply, until Response gives it one.
export type Event<A... = ()> = {
	Name: string,
	ResponseTimeout: number,
	ResponseTimeoutValue: any,
	OnServerEvent: Signal<(Player, A...)>,
	OnClientEvent: Signal<A...>,
	Response: <B...>(self: Event<A...>, B...) -> Packet<A..., B...>,
	Fire: (self: Event<A...>, A...) -> (),
	FireClient: (self: Event<A...>, player: Player, A...) -> (),
	Serialize: (self: Event<A...>, A...) -> (buffer, { Instance }?),
	Deserialize: (self: Event<A...>, serialized: buffer, instances: { Instance }?) -> A...,
}

-- The function comes first because the old type solver only calls the first member of an intersection.
type Postal = (<A...>(name: string, A...) -> Event<A...>) & Types

type Cursor = Codecs.Cursor
type PendingRequests = Requests.PendingRequests

type PacketState = {
	Name: string,
	id: number?,
	schema: { any },
	responseSchema: { any }?,
	read: Serializer.ReadAll,
	write: Serializer.WriteAll,
	reserve: number?,
	usesInstances: boolean,
	-- Shadows PacketMethods.Serialize on packets that qualify for Codecs.plainSerializer.
	Serialize: ((self: any, value: any) -> buffer)?,
	readOne: ((bytes: buffer, offset: number) -> (any, number))?,
	responseRead: Serializer.ReadAll?,
	responseWrite: Serializer.WriteAll?,
	responseReserve: number?,
	ResponseTimeout: number,
	ResponseTimeoutValue: any,
	OnServerEvent: Signal<...any>,
	OnClientEvent: Signal<...any>,
	OnServerInvoke: ((Player, ...any) -> ...any)?,
	OnClientInvoke: ((...any) -> ...any)?,
}

type Allowance = {
	bytes: number,
	packets: number,
	refilled: number,
	requestsInFlight: number,
}

-- Packet ids are sent as a U8.
const MAX_PACKETS = 256
const DEFAULT_RESPONSE_TIMEOUT = 10
-- Client to server limits, per player. Budgets refill continuously up to their burst.
const BYTES_PER_SECOND = 480_000
const BYTE_BURST = 131_072
const MIN_BYTES_PER_EVENT = 800
const PACKETS_PER_SECOND = 6_000
const PACKET_BURST = 2_000
const MAX_REQUESTS_IN_FLIGHT = 256
const MAX_INSTANCES_PER_EVENT = 4096
const CLIENT_SEND_INTERVAL = 1 / 60
const RESPONSE_FLAG = Requests.RESPONSE_FLAG

const isServer = RunService:IsServer()
const isStudio = RunService:IsStudio()
-- Kept out of live server logs so exploiters cannot flood them.
const warnsAboutRemoteData = isStudio or not isServer

const remoteEvent = if isServer then Instance.new("RemoteEvent") else script:WaitForChild("RemoteEvent") :: RemoteEvent

--[=[
	@class Packet

	A message that can be sent between the server and the clients.
]=]

--[=[
	@within Packet
	@prop Name string
	@readonly
]=]

--[=[
	@within Packet
	@prop ResponseTimeout number

	Seconds to wait for a reply. The default is 10.
]=]

--[=[
	@within Packet
	@prop ResponseTimeoutValue any

	Returned when no reply arrives in time. The default is `nil`.
]=]

--[=[
	@within Packet
	@prop OnServerEvent Signal<Player, T...>
	@server

	Fires with the player and the values when a client sends the packet.
]=]

--[=[
	@within Packet
	@prop OnClientEvent Signal<T...>
	@client

	Fires with the values when the server sends the packet.
]=]

--[=[
	@within Packet
	@prop OnServerInvoke ((player: Player, T...) -> ...any)?
	@server

	Answers requests from clients. Only for packets with a response.
]=]

--[=[
	@within Packet
	@prop OnClientInvoke ((T...) -> ...any)?
	@client

	Answers requests from the server. Only for packets with a response.
]=]

const PacketMethods = {}
PacketMethods.__index = PacketMethods

const packets: { [string | number]: PacketState? } = {}
local packetCount = 0
-- Holds broadcasts on the server, and packets to the server on a client.
const outgoingCursor = Codecs.createCursor()
const serializeCursor = Codecs.createCursor()
const NO_INSTANCES: { any } = table.freeze({} :: { any })
const playerCursors: { [Player]: Cursor } = {}
const playerRequests: { [Player]: PendingRequests? } = {}
const requestsToServer = Requests.new()
const allowances: { [Player]: Allowance? } = {}
-- Packets the batch being decoded may still deliver. Shared rather than returned, so the count survives a batch
-- that fails part way.
local packetBudget = 0

const function getPlayerCursor(player: Player): Cursor
	const existing = playerCursors[player]
	if existing ~= nil then
		return existing
	end
	const cursor = Codecs.createCursor()
	playerCursors[player] = cursor
	return cursor
end

const function getPlayerRequests(player: Player): PendingRequests
	const existing = playerRequests[player]
	if existing ~= nil then
		return existing
	end
	const pending = Requests.new()
	playerRequests[player] = pending
	return pending
end

const function send(player: Player?, ...: any)
	if not isServer then
		remoteEvent:FireServer(...)
	elseif player ~= nil then
		remoteEvent:FireClient(player, ...)
	else
		remoteEvent:FireAllClients(...)
	end
end

const function sendBatch(cursor: Cursor, player: Player?)
	const batch, instances = Codecs.truncate(cursor)
	-- Reset first so a send that throws drops this batch instead of growing it every frame.
	cursor.offset = 0
	cursor.instanceCount = 0
	if instances == nil then
		send(player, batch)
		return
	end
	send(player, batch, instances)
	-- Remotes serialize their arguments immediately, so the list can be reused straight away.
	table.clear(instances)
end

const function forgetPlayer(player: Player)
	playerCursors[player] = nil
	allowances[player] = nil
	const pending = playerRequests[player]
	if pending ~= nil then
		playerRequests[player] = nil
		Requests.settleAll(pending)
	end
end

const function flushServer()
	if outgoingCursor.offset > 0 then
		sendBatch(outgoingCursor, nil)
	end
	for player, cursor in playerCursors do
		if player.Parent == nil then
			-- Catches packets queued after forgetPlayer ran, such as from a later PlayerRemoving handler.
			forgetPlayer(player)
		elseif cursor.offset > 0 then
			sendBatch(cursor, player)
		end
	end
end

const function flushClient()
	if outgoingCursor.offset > 0 then
		sendBatch(outgoingCursor, nil)
	end
end

const function requestAsync(
	packet: PacketState,
	cursor: Cursor,
	pending: PendingRequests,
	reportsSuccess: boolean,
	...: any
): ...any
	const requestId = Requests.allocateId(pending)
	Codecs.writePacket(cursor, packet.reserve, packet.id, requestId, packet.write, ...)
	return Requests.awaitAsync(pending, requestId, packet, reportsSuccess)
end

const function sendResponse(player: Player?, packet: PacketState, requestId: number, ...: any)
	local cursor = outgoingCursor
	if player ~= nil then
		if player.Parent == nil then
			return
		end
		cursor = getPlayerCursor(player)
	end
	const write = packet.responseWrite :: Serializer.WriteAll
	Codecs.writePacket(cursor, packet.responseReserve, packet.id, requestId + RESPONSE_FLAG, write, ...)
end

const function releaseRequestSlot(player: Player)
	const allowance = allowances[player]
	if allowance ~= nil then
		allowance.requestsInFlight -= 1
	end
end

const function finishServerResponse(packet: PacketState, player: Player, requestId: number, success: boolean, ...: any)
	releaseRequestSlot(player)
	if not success then
		-- Reports the handler's error like any other script error.
		task.spawn(error, (...), 0)
		return
	end
	sendResponse(player, packet, requestId, ...)
end

const function respond(packet: PacketState, player: Player?, requestId: number, ...: any)
	if player == nil then
		const handler = packet.OnClientInvoke
		if handler == nil then
			warn(`Postal: "{packet.Name}" has no OnClientInvoke; discarding the request`)
			return
		end
		sendResponse(nil, packet, requestId, handler(...))
		return
	end

	const handler = packet.OnServerInvoke
	if handler == nil then
		releaseRequestSlot(player)
		if isStudio then
			warn(`Postal: "{packet.Name}" has no OnServerInvoke; discarding the request`)
		end
		return
	end
	-- Cast because debug.traceback is overloaded, which the type solver cannot match to xpcall's handler.
	finishServerResponse(
		packet,
		player,
		requestId,
		xpcall(handler, debug.traceback :: (message: any) -> string, player, ...)
	)
end

-- Packet readers return the next offset, then the packet's values. The functions below take those as arguments and
-- hand the offset back, so no table is built per packet.
const function fireServerEvent(packet: PacketState, player: Player, nextOffset: number, ...: any): number
	packet.OnServerEvent:Fire(player, ...)
	return nextOffset
end

const function fireClientEvent(packet: PacketState, nextOffset: number, ...: any): number
	packet.OnClientEvent:Fire(...)
	return nextOffset
end

const function respondLater(
	packet: PacketState,
	player: Player?,
	requestId: number,
	nextOffset: number,
	...: any
): number
	ThreadPool.defer(respond, packet, player, requestId, ...)
	return nextOffset
end

const function resolveReply(
	packet: PacketState,
	player: Player?,
	requestId: number,
	nextOffset: number,
	...: any
): number
	const pending = if player then playerRequests[player] else requestsToServer
	if not Requests.resolve(pending, requestId, packet, ...) and warnsAboutRemoteData then
		warn(`Postal: discarding a reply to "{packet.Name}" with no matching request (it may have timed out)`)
	end
	return nextOffset
end

const function receive(player: Player?, received: buffer, instances: { any }, instanceLimit: number)
	Codecs.beginRead(instances, instanceLimit)
	const length = buffer.len(received)
	local offset = 0

	-- Everything below defers user code, so nothing else reads instances until this loop ends.
	while offset < length do
		if player ~= nil then
			packetBudget -= 1
			if packetBudget < 0 then
				packetBudget = 0
				if isStudio then
					warn(`Postal: {player.Name} sent too many packets; dropping the rest of their batch`)
				end
				return
			end
		end
		const packetId = buffer.readu8(received, offset)
		offset += 1
		const packet = packets[packetId]
		if packet == nil then
			-- Packets carry no length, so the rest of the batch cannot be skipped safely.
			if warnsAboutRemoteData then
				warn(`Postal: received unknown packet id {packetId}; create every packet on both sides before use`)
			end
			return
		end

		const responseRead = packet.responseRead
		if responseRead == nil then
			if player ~= nil then
				offset = fireServerEvent(packet, player, packet.read(received, offset))
			else
				offset = fireClientEvent(packet, packet.read(received, offset))
			end
			continue
		end

		const requestId = buffer.readu16(received, offset)
		offset += 2
		if requestId < RESPONSE_FLAG then
			if player ~= nil then
				const allowance = allowances[player]
				assert(allowance ~= nil, "Postal: receiveFromClient creates the allowance")
				if allowance.requestsInFlight >= MAX_REQUESTS_IN_FLIGHT then
					-- Still read the parameters so the rest of the batch stays in step.
					offset = (packet.read(received, offset))
					if isStudio then
						warn(`Postal: {player.Name} has too many requests waiting; dropping "{packet.Name}"`)
					end
					continue
				end
				allowance.requestsInFlight += 1
			end
			offset = respondLater(packet, player, requestId, packet.read(received, offset))
		else
			offset = resolveReply(packet, player, requestId - RESPONSE_FLAG, responseRead(received, offset))
		end
	end
end

-- Instances the server cannot see arrive as nil, so the list can have holes and its length is not reliable.
const function isInstanceList(instances: { [any]: any }): boolean
	local count = 0
	for index in instances do
		count += 1
		if count > MAX_INSTANCES_PER_EVENT then
			return false
		end
		if type(index) ~= "number" or index < 1 or index > MAX_INSTANCES_PER_EVENT or index % 1 ~= 0 then
			return false
		end
	end
	return true
end

-- Nil for a player who already left, since an allowance stored now would never be removed.
const function getAllowance(player: Player): Allowance?
	const now = os.clock()
	local allowance = allowances[player]
	if allowance == nil then
		if player.Parent == nil then
			return nil
		end
		allowance = { bytes = BYTE_BURST, packets = PACKET_BURST, refilled = now, requestsInFlight = 0 }
		allowances[player] = allowance
		return allowance
	end
	const elapsed = now - allowance.refilled
	allowance.bytes = math.min(BYTE_BURST, allowance.bytes + elapsed * BYTES_PER_SECOND)
	allowance.packets = math.min(PACKET_BURST, allowance.packets + elapsed * PACKETS_PER_SECOND)
	allowance.refilled = now
	return allowance
end

const function receiveFromClient(player: Player, received: any, instances: any)
	if typeof(received) ~= "buffer" then
		return
	end
	-- Charged before any other work, so even rejected messages count.
	const allowance = getAllowance(player)
	if allowance == nil then
		return
	end
	const cost = math.max(buffer.len(received), MIN_BYTES_PER_EVENT)
	if cost > allowance.bytes then
		if isStudio then
			warn(`Postal: {player.Name} exceeded the data limit; dropping their events`)
		end
		return
	end
	allowance.bytes -= cost

	local instanceLimit = 0
	if instances ~= nil then
		if type(instances) ~= "table" or not isInstanceList(instances) then
			return
		end
		instanceLimit = MAX_INSTANCES_PER_EVENT
	end

	packetBudget = math.floor(allowance.packets)
	-- Cast because pcall's type has no slot for the error message when the callback returns nothing.
	const success, message = (pcall :: any)(receive, player, received, instances or NO_INSTANCES, instanceLimit)
	allowance.packets = packetBudget
	if not success and isStudio then
		warn(`Postal: dropped malformed data from {player.Name}: {message}`)
	end
end

--[=[
	@within Packet
	@method Response
	@param ... T -- The types of the reply
	@return Packet

	Makes the packet expect a reply. `Fire` on a client and `FireClient` on the
	server then yield until the other side replies.

	```lua
	local Buy = Postal("Buy", Postal.NumberU16):Response(Postal.Boolean8)
	```
]=]
function PacketMethods.Response(self: PacketState, ...: any): PacketState
	const schema = { ... }
	if self.responseSchema ~= nil then
		if not Serializer.isSameSchema(self.responseSchema, schema) then
			error(`Postal: "{self.Name}" already has a response with different types`, 2)
		end
		return self
	end
	const response = Serializer.compileParameters(...)
	self.responseSchema = schema
	self.responseRead = response.read
	self.responseWrite = response.write
	self.responseReserve = response.reserve
	return self
end

--[=[
	@within Packet
	@method Fire
	@param ... T -- The values to send
	@return ...any -- The reply, if the packet has a response

	Sends the packet to the server, or from the server to every client.

	On a client, a packet with a response yields until the server replies. If no
	reply arrives within `ResponseTimeout` seconds, it returns
	`ResponseTimeoutValue`. On the server, use `FireClient` for these packets.

	```lua
	Packets.Chat:Fire("hello")
	local bought = Packets.Buy:Fire(42)
	```
]=]
function PacketMethods.Fire(self: PacketState, ...: any): ...any
	if self.id == nil then
		error(`Postal: "{self.Name}" has not been created on the server`, 2)
	end
	if self.responseWrite == nil then
		Codecs.writePacket(outgoingCursor, self.reserve, self.id, nil, self.write, ...)
		return
	end
	if isServer then
		error(`Postal: "{self.Name}" expects a response; use FireClient(player, ...) on the server`, 2)
	end
	return requestAsync(self, outgoingCursor, requestsToServer, false, ...)
end

--[=[
	@within Packet
	@method FireClient
	@server
	@param player Player
	@param ... T -- The values to send
	@return ...any -- The reply, if the packet has a response

	Sends the packet to one client. A packet with a response yields until that
	client replies, times out or leaves.

	```lua
	Packets.Chat:FireClient(player, "welcome")
	```
]=]
function PacketMethods.FireClient(self: PacketState, player: Player, ...: any): ...any
	if not isServer then
		error("Postal: FireClient can only be called on the server", 2)
	end
	if player.Parent == nil then
		if self.responseWrite == nil then
			return
		end
		return self.ResponseTimeoutValue
	end
	const cursor = getPlayerCursor(player)
	if self.responseWrite == nil then
		Codecs.writePacket(cursor, self.reserve, self.id, nil, self.write, ...)
		return
	end
	return requestAsync(self, cursor, getPlayerRequests(player), false, ...)
end

--[=[
	@within Packet
	@method TryFire
	@client
	@yields
	@param ... T -- The values to send
	@return boolean -- Whether the server replied in time
	@return ...any -- The reply, if it did

	Like `Fire`, but tells a timeout apart from a reply. Only for packets with a
	response.

	```lua
	local success, bought = Packets.Buy:TryFire(42)
	if not success then
		warn("The server did not reply")
	end
	```
]=]
function PacketMethods.TryFire(self: PacketState, ...: any): (boolean, ...any)
	if isServer then
		error("Postal: TryFire can only be called on a client; use TryFireClient on the server", 2)
	elseif self.responseWrite == nil then
		error(`Postal: "{self.Name}" has no response to wait for; use Fire`, 2)
	elseif self.id == nil then
		error(`Postal: "{self.Name}" has not been created on the server`, 2)
	end
	return requestAsync(self, outgoingCursor, requestsToServer, true, ...)
end

--[=[
	@within Packet
	@method TryFireClient
	@server
	@yields
	@param player Player
	@param ... T -- The values to send
	@return boolean -- Whether the client replied in time
	@return ...any -- The reply, if it did

	Like `FireClient`, but returns `false` if the client times out or leaves. Only
	for packets with a response.
]=]
function PacketMethods.TryFireClient(self: PacketState, player: Player, ...: any): (boolean, ...any)
	if not isServer then
		error("Postal: TryFireClient can only be called on the server", 2)
	elseif self.responseWrite == nil then
		error(`Postal: "{self.Name}" has no response to wait for; use FireClient`, 2)
	elseif player.Parent == nil then
		return false
	end
	return requestAsync(self, getPlayerCursor(player), getPlayerRequests(player), true, ...)
end

--[=[
	@within Packet
	@method Serialize
	@param ... T -- The values to write
	@return buffer
	@return {Instance}? -- The Instances in the values, if there are any

	Writes the values into a buffer without sending them, such as for saving to a
	DataStore.

	```lua
	local serialized, instances = packet:Serialize("hello")
	```
]=]
function PacketMethods.Serialize(self: PacketState, first: any, ...: any): (buffer, { Instance }?)
	if not self.usesInstances then
		return Codecs.serializePlain(self.reserve, self.write, first, ...), nil
	end
	const cursor = serializeCursor
	const serialized, instances = Codecs.serialize(cursor, self.reserve, self.write, first, ...)
	if instances == nil then
		return serialized, nil
	end
	-- The caller keeps the list, so it gets a copy and the scratch list is cleared for reuse.
	const count = cursor.instanceCount
	const copy: { Instance } = table.create(count) :: any
	table.move(instances, 1, count, 1, copy)
	table.clear(instances)
	return serialized, copy
end

--[=[
	@within Packet
	@method Deserialize
	@param serialized buffer
	@param instances {Instance}? -- The list that Serialize returned, if any
	@return ...T

	Reads the values back from a buffer. The packet must have the same types as the
	one that wrote it.

	```lua
	local message = packet:Deserialize(serialized, instances)
	```
]=]
function PacketMethods.Deserialize(self: PacketState, serialized: buffer, instances: { Instance }?): ...any
	if not self.usesInstances then
		const readOne = self.readOne
		if readOne ~= nil then
			-- Parenthesized so only the value comes back, not the offset after it.
			return (readOne(serialized, 0))
		end
		return select(2, self.read(serialized, 0))
	end
	Codecs.beginRead(instances or NO_INSTANCES, math.huge)
	return select(2, self.read(serialized, 0))
end

const function throwWrongSide(): never
	if isServer then
		error("Postal: OnClientEvent only fires on clients; use OnServerEvent on the server", 2)
	end
	error("Postal: OnServerEvent only fires on the server; use OnClientEvent on a client", 2)
end

const wrongSideSignal: Signal<...any> = {
	Connect = throwWrongSide,
	Once = throwWrongSide,
	Wait = throwWrongSide,
	Fire = throwWrongSide,
} :: any

const function createPacket(_: any, name: string, ...: any): any
	const schema = { ... }
	const existing = packets[name]
	if existing ~= nil then
		-- A name on its own looks the packet up.
		if #schema > 0 and not Serializer.isSameSchema(existing.schema, schema) then
			error(`Postal: "{name}" already exists with different types`, 2)
		end
		return existing :: any
	end

	const packet: PacketState = setmetatable({}, PacketMethods) :: any
	packet.Name = name
	packet.schema = schema
	const parameters = Serializer.compileParameters(...)
	packet.read = parameters.read
	packet.write = parameters.write
	packet.reserve = parameters.reserve
	if parameters.count == 1 and parameters.reserve ~= nil and not parameters.usesInstances then
		packet.Serialize = Codecs.plainSerializer(parameters.reserve, parameters.write)
	end
	packet.usesInstances = parameters.usesInstances
	packet.readOne = parameters.readOne
	packet.ResponseTimeout = DEFAULT_RESPONSE_TIMEOUT

	if isServer then
		if packetCount >= MAX_PACKETS then
			error(`Postal: cannot create more than {MAX_PACKETS} packets`, 2)
		end
		const isValidName = pcall(function()
			remoteEvent:SetAttribute(name, packetCount)
		end)
		if not isValidName then
			error(`Postal: "{name}" is not a valid name; use up to 100 letters, numbers and underscores`, 2)
		end
		packet.id = packetCount
		packet.OnServerEvent = Signal.new()
		packet.OnClientEvent = wrongSideSignal
		packets[packetCount] = packet
		packetCount += 1
	else
		const id = remoteEvent:GetAttribute(name) :: number?
		packet.id = id
		packet.OnClientEvent = Signal.new()
		packet.OnServerEvent = wrongSideSignal
		if id ~= nil then
			packets[id] = packet
		end
	end
	packets[name] = packet
	return packet :: any
end

if isServer then
	remoteEvent.Parent = script
	remoteEvent.OnServerEvent:Connect(receiveFromClient)

	Players.PlayerRemoving:Connect(forgetPlayer)

	RunService.Heartbeat:Connect(function()
		ThreadPool.defer(flushServer)
	end)
else
	remoteEvent.OnClientEvent:Connect(function(received: buffer, instances: { Instance }?)
		receive(nil, received, instances or NO_INSTANCES, math.huge)
	end)

	-- Ids are assigned on the server, so a packet created here first learns its id once the attribute arrives.
	remoteEvent.AttributeChanged:Connect(function(name: string)
		const packet = packets[name]
		if packet == nil then
			return
		end
		if packet.id ~= nil then
			packets[packet.id] = nil
		end
		const id = remoteEvent:GetAttribute(name) :: number?
		packet.id = id
		if id ~= nil then
			packets[id] = packet
		end
	end)

	local elapsed = 0
	RunService.Heartbeat:Connect(function(deltaTime: number)
		elapsed += deltaTime
		if elapsed >= CLIENT_SEND_INTERVAL then
			elapsed %= CLIENT_SEND_INTERVAL
			ThreadPool.defer(flushClient)
		end
	end)
end

--[=[
	@class Postal

	Creates typed packets and holds every wire type, such as `Postal.String`.

	Call it with a name and the types of the values the packet carries. Calling it
	again with the same name returns the existing packet, and throws if the types
	are different.

	```lua
	local Postal = require(ReplicatedStorage.Packages.Postal)

	local Packets = {
		Chat = Postal("Chat", Postal.String),
		Buy = Postal("Buy", Postal.NumberU16):Response(Postal.Boolean8),
	}
	```

	Create every packet in one module that the server and the clients both require.
	Names cannot contain spaces.
]=]
const Postal = (setmetatable(Serializer.types, { __call = createPacket }) :: any) :: Postal

return Postal
