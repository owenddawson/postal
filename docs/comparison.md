# Comparison

Postal has been measured against [Packet v1.7](https://devforum.roblox.com/t/packet-networking-library/3573907), which it is based on, and [Sera](https://github.com/MadStudioRoblox/Sera), a fast schema serializer. It has not been measured against ByteNet, Blink, Zap, Red or plain RemoteEvents, so this page makes no claim about those.

## Benchmarks

All times are median microseconds per call. Lower is better.

### Serialize

| Values | Packet v1.7 | Postal | Speedup |
| --- | --: | --: | --: |
| `NumberU8` and `String` | 0.90 | 0.30 | 3.0x |
| `Vector3F24` and `CFrameF24U8` | 2.05 | 1.12 | 1.8x |
| `Boolean1` | 1.04 | 0.22 | 4.7x |
| `Characters`, 30 characters | 4.29 | 2.49 | 1.7x |
| Struct: `String`, `NumberU16`, `Vector3F32` | 1.05 | 0.40 | 2.6x |
| Array of 100 `NumberU16` | 5.25 | 3.41 | 1.5x |
| `Any` table | 2.52 | 2.00 | 1.3x |

### Deserialize

| Values | Packet v1.7 | Postal | Speedup |
| --- | --: | --: | --: |
| `NumberU8` and `String` | 0.50 | 0.18 | 2.7x |
| `Vector3F24` and `CFrameF24U8` | 1.76 | 0.95 | 1.9x |
| `Boolean1` | 1.02 | 0.17 | 6.0x |
| `Characters`, 30 characters | 3.10 | 2.41 | 1.3x |
| Struct: `String`, `NumberU16`, `Vector3F32` | 0.95 | 0.45 | 2.1x |
| Array of 100 `NumberU16` | 5.51 | 4.53 | 1.2x |
| `Any` table | 2.28 | 1.77 | 1.3x |

### With Sera

Sera handles flat dictionaries, so this test uses one: an entity with 8 fields (id, health, position, velocity, name, alive, team and color). All three libraries write the same 41 bytes.

| Library | Serialize | Deserialize |
| --- | --: | --: |
| Postal | 0.79 | 1.16 |
| Sera | 0.76 | 1.04 |
| Packet v1.7 | 1.57 | 1.99 |

Sera was slightly faster here: about 4% to serialize and 12% to deserialize. In earlier runs the two were level.

### How this was measured

- December 2026, Roblox Studio 0.750, on the server during Play, on a Ryzen 7 7800X3D with other programs running.
- Each result is the median of 101 samples. A sample times 100 to 500 calls in a row, and the libraries take turns so that background load affects them equally.
- The tables show the second of two server runs. Most results differed by less than 10% between them. The largest difference was Packet's `NumberU8` and `String` serialize, which took 1.21 in the first run.
- Packet and Sera were unmodified.

These numbers cover `Serialize` and `Deserialize` only, not network traffic or a whole frame of a live game. Expect different absolute times on your hardware. If networking cost matters to your game, profile it there.

### Where the speed comes from

- Packets with a known maximum size reserve their space once instead of checking for room on every write.
- Codecs pass the buffer offset along as an argument instead of updating shared state.
- Packets that cannot hold Instances skip the work of tracking them.
- Every module on the hot path is marked `--!native`, so the server can compile it to machine code.

## Features

| | Postal | Packet v1.7 | Sera |
| --- | --- | --- | --- |
| Purpose | Networking | Networking | Serialization only |
| Batches packets | Yes | Yes | No |
| Requests with replies | Yes | Yes | No |
| Typed optional values and per-packet static lists | Yes | No | No |
| Arrays, nesting, `Any`, Instances | Yes | Yes | No |
| Over-long strings and buffers | Throw | Corrupt the rest of the batch | |
| Array and buffer lengths checked before allocating | Yes | No | |
| Client rate limits | Data, packets and running requests | Data | |

## Which to choose

**Postal** suits a game that wants typed events and requests with small packets and server-side checks.

**Sera** suits you if you already have your own networking and only need to serialize flat dictionaries quickly.

**Packet v1.7** still makes sense if you have buffers saved with it, since Postal cannot read them.

**Plain RemoteEvents** are enough for a game that sends little data. They need no schema and no dependency.

## Moving from Packet v1.7

The API has the same names, so most code works after you change the `require`. Check these differences:

- The wire format is different. The server and clients must both use Postal, and buffers saved with Packet's `Serialize` cannot be read.
- There are no config lists to edit. Replace `Static1` to `Static3` with `Postal.Static(values)`, `EnumItem` with `Postal.Enum(enum)`, and a custom `Characters` list with `Postal.CharacterSet(characters)`. See [types](types.md#optional-values-lists-and-sets).
- Sending a value that is missing from a static list throws. In Packet it arrived as `nil`.
- A string or buffer that is too long for its type throws.
- Creating more than 256 packets throws.
- Reusing a packet name with different types throws. In Packet it silently kept the first types.
- Connecting to `OnServerEvent` on a client, or `OnClientEvent` on the server, throws with a message that says which to use.
