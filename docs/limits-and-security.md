# Limits and security

## Hard limits

| Limit | Value |
| --- | --: |
| Packets per game | 256 |
| Pending requests per destination | 128 |
| Items in an array | 65,535 |
| Size of one batch | 64 MB |

Creating a 257th packet or sending a 129th pending request throws.

## Limits on clients

The server applies these to each player:

| Limit | Sustained | Burst |
| --- | --: | --: |
| Data | 480,000 bytes per second | 131,072 bytes |
| Packets | 6,000 per second | 2,000 |
| Running `OnServerInvoke` handlers | | 256 |
| Instance slots per remote call | | 4,096 |

Every remote call counts as at least 800 bytes. Anything over a limit is dropped, and a dropped request returns its timeout value on the client. The budgets refill continuously, so a short server hitch does not cause normal traffic to be dropped.

In Studio, the server warns when it drops something. On a live server it stays silent, because a client could otherwise flood your logs.

## What the server checks

- The remote's arguments must be a buffer and, optionally, a plain list of Instances.
- An `Instance` parameter only ever gives you an Instance or `nil`, whatever the client sent.
- Array and buffer lengths are checked against the data that is actually left before anything is allocated. A few bytes cannot claim to be a 65,535-item array.
- A batch that fails to decode is dropped from that point on. Packets decoded before it still arrive.

## What you still check

Postal guarantees the type and size of a value, not whether it makes sense. A client can send any number its type allows, including infinity and NaN for floats. Your handlers still need to check that the player is allowed to do what they ask, and that the values are reasonable.

```lua
Packets.Buy.OnServerInvoke = function(player, itemId)
	local item = Items[itemId]
	if item == nil then
		return false
	end
	return tryPurchase(player, item)
end
```

## Create packets before using them

Packets do not carry their length. If a client receives a packet it has not created yet, it cannot skip past it, so it warns and drops the rest of that batch. Create every packet in one shared module, as shown in [getting started](intro.md).
