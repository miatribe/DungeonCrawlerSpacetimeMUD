# SpacetimeDB SDK notes

## Versions

- **SpacetimeDB server and CLI: 2.11.0.** `SpacetimeDB.Runtime` is pinned to exactly 2.11.0 in `server/StdbModule.csproj`.
- **Client SDK:** flametime/Godot-SpacetimeDB-SDK at commit `f6c59d7068e5dacbde0559906746d0a6c5933ffb`, copied unmodified into `client/addons/SpacetimeDB`.
  - Its `plugin.cfg` says 0.3.2, so cite the commit, not that version.
  - Codegen fetches schema `version=10`.
- Before upgrading SpacetimeDB, run the client tests and `client/tests/e2e_online.tscn` against the new version.

## Gotchas

1. **Register table listeners in `connected`.** `db` is null until the first `connect_db`. Re-registering after a reconnect is safe, because the SDK skips duplicate listeners.
2. **Don't call `connect_db` inside the `disconnected` handler.** The SDK still thinks it's connected at that point and ignores the call. Use `call_deferred`.
3. **`disconnect_db(true)` fires `on_delete` for every cached row.** Don't treat those as real despawns.
4. **On web, a refused token shows up only as `disconnected`.** Treat "disconnected while connecting" as an auth or network failure.
5. **Overlapping subscriptions aren't reference-counted.** If two queries return the same row, unsubscribing one removes the row from the cache. For that reason the per-map player query excludes your own identity, which the base subscription already covers.
6. **Every table needs a primary key**, or the local cache doesn't store its rows. Only the insert and delete callbacks fire.
7. **Identity literals in SQL are `0x<hex>`.** The SDK's identity `hex_encode()` matches what the CLI shows.
8. **There is no auto-reconnect or token refresh.** `reconnect_db()` reuses the old token, so both have to be built in `Net`. Neither is built yet.
9. **On web, the token travels in the WebSocket URL** (`?token=`), so it can show up in proxy logs. Tokens don't expire, so serve the game and database over `https`/`wss`.
10. **The web export logs a harmless parse error** about `SpacetimeParsedSchema`, because `core_types/module_config.gd` refers to the excluded `codegen/` folder.
11. **Codegen only runs from the editor dock.** `client/tools/codegen_cli.gd` runs it headless instead; the README has the command.
12. **The server must build for `net10.0`.** The CLI publishes with `-f net10.0`, so the csproj targets `net8.0;net10.0`, and `global.json` pins SDK 10.0.100.
13. **`connect_db` with an empty token reuses the previous one.** `options.token` only overwrites the client's `_token` when it's non-empty, so `Net` sets `client._token` itself before connecting as a new identity.
