# Contributing

Bug reports, fixes, new wire types and clearer docs are all welcome.

- **Found a bug?** Open an issue with the packet's declaration, what you sent and what arrived. If a client can use the bug to harm a server, say so in the title and leave out the exploit itself.
- **Want to add something?** Open an issue before you write much code, so we can agree on the approach.
- **Fixing something small?** Send a pull request.

A pull request should pass the checks and tests below, and add a test for anything it fixes or adds. Keep existing packet declarations and calls working, along with the types Luau infers for them.

## Setup

The tools are pinned in `aftman.toml`. Install them with [Aftman](https://github.com/LPGhatguy/aftman):

```sh
aftman install
```

## Layout

```text
src/
  init.luau            public API, batching, receiving and rate limits
  Requests.luau        request ids, timeouts and replies
  Signal.luau          connections
  ThreadPool.luau      reused coroutines for callbacks
  Serializer/
    init.luau          turns type declarations into readers and writers
    Codecs.luau        the buffer and every wire type
tests/
  RunUnitTest.luau     test runner
  Cases/               one module per area
```

`Codecs.luau` is long on purpose. Luau only inlines functions within one module, and splitting the helpers out made serializing slower.

## Checks

```sh
stylua --check .
selene .
```

GitHub runs both on every pull request. The tests need Studio, so run those yourself.

`luau_buffer.yml` tells selene about `buffer.readbits` and `buffer.writebits`, which its bundled Roblox library does not know yet.

## Tests

The tests run inside Studio:

1. Build the test place with `rojo build test.project.json -o PostalTests.rbxl` and open it.
2. Start Play.
3. Run this in the command bar, with the server selected:

```luau
require(game.ServerStorage.UnitTest.RunUnitTest)()
```

Pass part of a module's name to run only that module, such as `("Types")`.

`WireFormat_Test` checks the exact bytes of every type. If an existing case fails, your change breaks buffers that people have already saved.

## Adding a wire type

1. Add the codec to `src/Serializer/Codecs.luau` as `byName.YourType`. Set `size` if every value takes the same number of bytes, or `maxSize` if only the maximum is known. Neither may be too small, because Postal reserves that much space and then writes without checking for room.
2. Add it to `Types` in `src/Serializer/init.luau`, typed as the value it carries.
3. Add its exact bytes to `tests/Cases/WireFormat_Test.luau`.
4. Add a row to `docs/types.md`.

Treat everything a codec reads as if an exploiter wrote it. Check a length against the remaining data before you allocate for it.

## API reference

Public functions have [Moonwave](https://eryn.io/moonwave/) doc comments (`--[=[ ]=]`). Everything else uses plain `--` comments, and only where the code needs a reason. To preview the reference and these pages as a site, run:

```sh
npx moonwave dev
```

A new page in `docs/` also needs an entry in `.moonwave/sidebars.js`.

## Releasing

1. Raise `version` in `wally.toml`, following [semantic versioning](https://semver.org/). A change to the wire format makes saved buffers unreadable, so treat it as breaking.
2. Run the checks and tests above.
3. Run `wally package --list` and check that only `src`, the licence and the two project files are listed.
4. Run `wally login`, then `wally publish`. The scope in the package name must be your GitHub username.
5. Run `npx moonwave build --publish` to update the website. It pushes the built site to the `gh-pages` branch.
