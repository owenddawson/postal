# Types

Pick the smallest type that fits your values. Sizes are in bytes.

## Numbers

| Type | Range | Bytes |
| --- | --- | --: |
| `NumberU8` | 0 to 255 | 1 |
| `NumberU16` | 0 to 65,535 | 2 |
| `NumberU24` | 0 to 16,777,215 | 3 |
| `NumberU32` | 0 to 4,294,967,295 | 4 |
| `NumberS8` | -128 to 127 | 1 |
| `NumberS16` | -32,768 to 32,767 | 2 |
| `NumberS24` | -8,388,608 to 8,388,607 | 3 |
| `NumberS32` | -2,147,483,648 to 2,147,483,647 | 4 |

Integer types do not check their range. A value outside it wraps around and arrives as a different number.

| Type | Exact integers up to | Largest value | Bytes |
| --- | --- | --- | --: |
| `NumberF16` | +/-2,048 | 65,504 | 2 |
| `NumberF24` | +/-262,144 | 4,294,950,912 | 3 |
| `NumberF32` | +/-16,777,216 | about 3.4e38 | 4 |
| `NumberF64` | +/-2^53 | about 1.8e308 | 8 |

Float types round to the nearest value they can hold. F16 and F24 turn values past their largest into infinity.

## Packed values

| Type | Value | Bytes |
| --- | --- | --: |
| `Boolean8` | boolean | 1 |
| `Boolean1` | `{ boolean }` with 8 entries | 1 |
| `NumberU4` | `{ number, number }`, each 0 to 15 | 1 |
| `BooleanNumber` | `{ Boolean: boolean, Number: number }`, number 0 to 127 | 1 |

## Strings and buffers

| Type | Value | Bytes |
| --- | --- | --: |
| `String` | up to 255 bytes | 1 + length |
| `StringLong` | up to 65,535 bytes | 2 + length |
| `Characters` | up to 255 characters from letters, digits, space and `.` | 1 + 6 bits per character |
| `Buffer` | up to 255 bytes | 1 + length |
| `BufferLong` | up to 65,535 bytes | 2 + length |

A value over its limit throws.

## Optional values, lists and sets

These are functions. Call them where you declare a packet, or once at the top of the module if several packets share the result.

| Type | Value | Bytes |
| --- | --- | --: |
| `Optional(type)` | `nil`, or a value of any type, array or struct | 1, or 1 + value |
| `Static(values)` | one of up to 255 values you list | 1 |
| `Enum(enum)` | an item of that enum | 2 |
| `CharacterSet(characters)` | a string of up to 255 characters from your set | 1 + the packed characters |

```lua
local Profile = Postal("Profile", {
	name = Postal.String,
	guild = Postal.Optional(Postal.String),
	status = Postal.Static({ "Ready", "Busy" }),
	key = Postal.Enum(Enum.KeyCode),
	code = Postal.CharacterSet("0123456789ABCDEF"),
})
```

A character set costs fewer bits per character the smaller it is: 16 characters take 4 bits each, 32 take 5 and 64 take 6.

Other types do not accept `nil`, except `Instance`, `Any` and `Nil`. The boolean types send `nil` as `false`. Do not put `nil` inside an array, even with `Optional`, because Luau cannot tell where such an array ends.

Both sides must use the same list or set in the same order, which happens by itself when they require the same packets module. Sending a value that is not in it throws. If you have saved buffers, only add to the end of a list or set, and do not let a set grow past a power of two, such as 16 or 32, because that changes the bits each character takes.

## Roblox types

| Type | Precision | Bytes |
| --- | --- | --: |
| `Vector2S16`, `Vector3S16` | rounded to whole numbers | 4, 6 |
| `Vector2F24`, `Vector3F24` | F24 per axis | 6, 9 |
| `Vector2F32`, `Vector3F32` | F32 per axis | 8, 12 |
| `CFrameF24U8` | F24 position, angles within 0.7 degrees | 12 |
| `CFrameF32U8` | F32 position, angles within 0.7 degrees | 15 |
| `CFrameF32U16` | F32 position, angles within 0.003 degrees | 18 |
| `Color3` | 8 bits per channel, clamped to 0 to 1 | 3 |
| `BrickColor` | exact | 2 |
| `UDim`, `UDim2` | scale to 0.001 between -32.768 and 32.767, offset as S16 | 4, 8 |
| `Rect` | F32 | 16 |
| `NumberRange` | F32 | 8 |
| `Region3` | F32 | 24 |
| `NumberSequence` | F16 values and envelopes, 8-bit times | 1 + 5 per keypoint |
| `ColorSequence` | 8 bits per channel, 8-bit times | 1 + 4 per keypoint |
| `Instance` | an Instance or `nil` | 0, sent beside the buffer |

CFrames are sent as three Euler angles. The angle error above is per angle.

An `Instance` arrives as `nil` if the receiver cannot see it, for example because it has not streamed in.

## Any value

| Type | Value | Bytes |
| --- | --- | --: |
| `Any` | a value of most types on this page, or a table of them | 1 + value |
| `Nil` | `nil` | 0 |

`Any` writes the type beside each value, so it costs more bytes and more time than a declared type. Numbers and strings arrive exactly as sent: integers use the fewest bytes that fit, and decimals use F32 only when it holds them exactly. Other types use the codecs above: `Vector3` as `Vector3F32`, `CFrame` as `CFrameF32U16`, and enum items as the enum's name and a 4-byte value. If you know the enum, `Enum(enum)` is much smaller.

The server cannot know what a client put in an `Any`, so check the value's type before using it.
