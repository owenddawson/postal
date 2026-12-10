# Packets

## Creating a packet

```lua
local packet = Postal(name, ...types)
```

The name identifies the packet on both sides, so it must match. Postal stores it as an attribute name, which rules out spaces. Use letters, numbers and underscores, keep it to 100 characters, and do not start it with `RBX`. A name Roblox does not allow throws.

Calling `Postal` again with the same name returns the existing packet. You can leave the types out to look a packet up by name. Giving different types throws.

A type can also be an array or a struct:

```lua
Postal("Scores", { Postal.NumberU16 }) -- array of up to 65,535 items
Postal("Profile", { name = Postal.String, level = Postal.NumberU8 }) -- struct
Postal("Party", { { name = Postal.String, level = Postal.NumberU8 } }) -- array of structs
```

A table with exactly one item, at index 1, is an array. Any other table is a struct.

## Events

| Member | Side | Does |
| --- | --- | --- |
| `packet:Fire(...)` | Client | Sends to the server |
| `packet:Fire(...)` | Server | Sends to every client |
| `packet:FireClient(player, ...)` | Server | Sends to one client |
| `packet.OnServerEvent` | Server | Fires with the player, then the values |
| `packet.OnClientEvent` | Client | Fires with the values |

Connecting to `OnServerEvent` on a client, or `OnClientEvent` on the server, throws, because it would never fire.

`Fire` writes the packet into the current batch. The server sends its batches every Heartbeat; clients send at most 60 times per second.

If a value cannot be written, such as a string that is too long for its type, the call throws and the rest of the batch is unaffected.

## Requests

Calling `Response` on a packet makes it a request. `Fire` and `FireClient` then yield until the other side replies.

```lua
local Buy = Postal("Buy", Postal.NumberU16):Response(Postal.Boolean8)

-- Server
Buy.OnServerInvoke = function(player, itemId)
	return itemId < 100
end

-- Client
local bought = Buy:Fire(42)
```

The server can ask a client the same way, with `OnClientInvoke` on the client and `FireClient` on the server. A request cannot be broadcast, so calling `Fire` on one from the server throws.

If no reply arrives in time, the call returns `packet.ResponseTimeoutValue` (default `nil`) after `packet.ResponseTimeout` seconds (default 10). You can set both on each packet. If the player leaves, the server's pending requests to them return the timeout value right away.

### Telling a timeout from a reply

`Fire` returns only the reply, so a `nil` could be a timeout. `TryFire` returns whether a reply came first, then the reply:

```lua
local success, bought = Buy:TryFire(42)
if not success then
	warn("The server did not reply")
end
```

On the server, use `TryFireClient(player, ...)`. Both exist only on packets with a response. They still throw if you use them wrongly, such as sending a value that does not fit its type.

## Signals

`OnServerEvent` and `OnClientEvent` support `Connect`, `Once` and `Wait`. Connections have `Disconnect` and `Connected`. Handlers run deferred, like Roblox's default signal behavior, and disconnecting also cancels calls that have not run yet.

## Saving data

`Serialize` turns values into a buffer without sending them, and `Deserialize` turns them back. This works for anything that takes a buffer, such as a DataStore.

```lua
local serialized, instances = packet:Serialize(...)
local first, second = packet:Deserialize(serialized, instances)
```

`instances` is a list when the values contain Instances and `nil` otherwise. Instances cannot be saved to a DataStore.

A buffer stores no type information, so it can only be read by a packet with the same types. Changing a saved packet's types makes its old buffers unreadable. So does removing or reordering entries in the [static lists and character sets](types.md#optional-values-lists-and-sets) it uses.

## Order and delivery

- An event that arrives before anything is connected is dropped. Roblox would queue it, but Postal does not. Connect your handlers as soon as the client starts, and have the client ask for its first data with a request.
- Packets to the same destination arrive in the order they were fired.
- On the server, `Fire` and `FireClient` go into separate batches, so their order relative to each other is not kept within a frame.
- Everything goes through one reliable RemoteEvent.
