# Getting started

## Requirements

Roblox and Studio need nothing extra. Postal's source uses `const`, which older Luau tools cannot read, so if you work outside Studio, update yours. Postal is checked with luau-lsp 1.70.1, StyLua 2.6.0 and selene 0.33.0. Earlier versions may work but are untested.

Your own code does not have to use `const`.

## Install with Wally

[Wally](https://wally.run/) is a package manager for Roblox. Add Postal to the dependencies in your `wally.toml`:

```toml
[dependencies]
Postal = "owenddawson/postal@^0.1.0"
```

Then run:

```sh
wally install
```

Wally puts Postal in a `Packages` folder. Sync that folder into ReplicatedStorage, so that the server and the clients can both require it, by adding it to your Rojo project:

```json
"ReplicatedStorage": {
	"Packages": {
		"$path": "Packages"
	}
}
```

Wally replaces the folder's contents when it installs, so do not edit Postal there. You do not need to: [static lists, enums and character sets](types.md#optional-values-lists-and-sets) are declared in your own code.

## Without Wally

**Rojo:** copy the `src` folder into your project as `Postal`.

**Studio:** clone this repository, build a model with Rojo, and insert it into ReplicatedStorage:

```sh
rojo build -o Postal.rbxm
```

The examples below use the Wally path. Change the `require` if you put Postal somewhere else.

## Declare your packets

Create every packet in one module that the server and the clients both require.

```lua
-- ReplicatedStorage/Packets.luau
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Postal = require(ReplicatedStorage.Packages.Postal)

local Packets = {
	Chat = Postal("Chat", Postal.String),
	Move = Postal("Move", Postal.Vector3F24, Postal.NumberU8),
	Buy = Postal("Buy", Postal.NumberU16):Response(Postal.Boolean8),
}

return Packets
```

The first argument is the packet's name. The rest are the [types](types.md) of the values it carries. `Response` adds the types of the reply, which turns the packet into a request.

Require this module when the server starts. The server gives each packet its id, and a client cannot fire a packet until the server has created it.

## Use them on the server

```lua
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Packets = require(ReplicatedStorage.Packets)

Packets.Chat.OnServerEvent:Connect(function(player, message)
	Packets.Chat:Fire(`{player.Name}: {message}`) -- every client
end)

Packets.Move.OnServerEvent:Connect(function(player, position, speed)
	Packets.Move:FireClient(player, position, speed) -- one client
end)

Packets.Buy.OnServerInvoke = function(player, itemId)
	return itemId < 100
end
```

## Use them on a client

```lua
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Packets = require(ReplicatedStorage.Packets)

Packets.Chat.OnClientEvent:Connect(print)
Packets.Chat:Fire("hello")

local bought = Packets.Buy:Fire(42)
```

Next, read about [packets](packets.md) in full or look up a [type](types.md).
