# Postal

Postal is a typed networking library for Roblox. You declare what each packet carries, and Postal packs every packet sent in a frame into one buffer per destination and sends it over a single RemoteEvent.

## Installation

Add Postal to the dependencies in your `wally.toml`:

```toml
[dependencies]
Postal = "owenddawson/postal@^0.1.0"
```

Then run:

```sh
wally install
```

Not using Wally? See [other ways to install](docs/intro.md#without-wally).

### Requirements

Roblox and Studio need nothing extra. Postal's source uses `const`, which older Luau tools cannot read, so if you work outside Studio, update yours. Postal is checked with luau-lsp 1.70.1, StyLua 2.6.0 and selene 0.33.0.

## Example

```luau
local Postal = require(ReplicatedStorage.Packages.Postal)

local Packets = {
	Chat = Postal("Chat", Postal.String),
	Buy = Postal("Buy", Postal.NumberU16):Response(Postal.Boolean8),
}
```

```luau
-- Client
Packets.Chat:Fire("hello")
local bought = Packets.Buy:Fire(42) -- yields until the server replies
```

## Why Postal

- **Fast.** In Roblox Studio, Postal serialized and deserialized 1.2 to 6 times as fast as Packet v1.7, and came close to Sera, a dedicated serializer. See the [comparison](docs/comparison.md) for the numbers and how they were measured.
- **Small.** More than 40 wire types let you pick how many bytes each value costs.
- **Typed.** Arguments, handlers and responses get their types from the packet's declaration.
- **Checked.** The server validates what clients send and limits how much each player can send. See [limits and security](docs/limits-and-security.md).
- **Familiar.** Packets use Roblox's own names: `Fire`, `FireClient`, `OnServerEvent`, `OnServerInvoke`.

Postal sends everything reliably and in order for each destination. It does not use UnreliableRemoteEvent, so it is not the right tool for data you would rather drop than deliver late.

## Documentation

- [Getting started](docs/intro.md): install Postal and send your first packet
- [Packets](docs/packets.md): events, requests, signals and saving data
- [Types](docs/types.md): every wire type and its size
- [Limits and security](docs/limits-and-security.md): hard limits, rate limits and what the server checks
- [Comparison](docs/comparison.md): benchmarks and differences from Packet and Sera
- [Contributing](CONTRIBUTING.md): how to report a bug, run the tests and send a change

## Credits

Postal began as a fork of [Packet](https://devforum.roblox.com/t/packet-networking-library/3573907) by Suphi Kaner. Its codecs pass buffer offsets the way [Sera](https://github.com/MadStudioRoblox/Sera) by loleris does.

Postal is available under the [MIT License](LICENSE.md).
