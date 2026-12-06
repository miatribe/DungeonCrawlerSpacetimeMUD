# Milestone 0: GDScript SDK spike

Result: **flametime/Godot-SpacetimeDB-SDK works.** The client uses the same vendored copy as QwenWorld. A thread-less web export, served locally, connected to a local `spacetime start`, called a reducer and received the row insert and update. It also passed a subscription filtered by `map_id`, a reconnect with our own token, and a refused bad token. The plaught-armor SDK was assessed from its docs only and wasn't run.

**Recommendation:** use flametime, vendored byte-for-byte from QwenWorld's copy (commit `f6c59d7`). Pin **SpacetimeDB 2.11** (CLI and server 2.11.0, `SpacetimeDB.Runtime` 2.11.0). Build reconnect and token refresh ourselves in a thin `Net` adapter, as QwenWorld does.

## What was built

| Path | What |
| --- | --- |
| `spikes/sdk-server/` | C# module `sdk-spike`. Table `PlayerPos` (`Accessor = "PlayerPos"`, PK `Identity`, BTree index on `MapId`, `X`, `Y`, `Updated`). Reducer `SetPos(mapId, x, y)` inserts or updates the caller's row. `StdbModule.csproj` is copied from QwenWorld (see the notes below). |
| `spikes/sdk/` | Godot 4.7 project, Compatibility renderer. `addons/SpacetimeDB` is copied unmodified from `QwenWorld/addons/SpacetimeDB`. `main.gd` is a scripted test that prints `SPIKE ok/FAIL` lines and ends with `SPIKE PASS`. |
| `spikes/sdk/tools/codegen_cli.gd` | Headless binding generation (the SDK only ships the editor dock) |
| `spikes/sdk/export_presets.cfg` | `Web` preset, `variant/thread_support=false`, excludes `codegen/`, `ui/`, `tools/` |

### Reproduce

```powershell
$S = "$env:LOCALAPPDATA\SpacetimeDB\spacetime.exe"
$G = "C:\Users\Tribe\Documents\Godot\Engine\Godot_v4.7.2-stable_win64.exe\Godot_v4.7.2-stable_win64_console.exe"
& $S start --listen-addr 127.0.0.1:3000 --data-dir <scratch dir>        # separate terminal
& $S publish -s local sdk-spike -p spikes\sdk-server --yes
curl.exe -s "http://127.0.0.1:3000/v1/database/sdk-spike/schema?version=10" -o schema.json
& $G --headless --path spikes\sdk --import
& $G --headless --path spikes\sdk --script res://tools/codegen_cli.gd -- schema.json sdk-spike
& $G --headless --path spikes\sdk --import                              # picks up the new class_names
& $G --headless --path spikes\sdk                                       # desktop run
& $G --headless --path spikes\sdk --export-release "Web" export/web/index.html
python -m http.server 8770 --bind 127.0.0.1 --directory spikes\sdk\export\web
# open http://127.0.0.1:8770/index.html and read the console for SPIKE lines
```

### Web run (2026-12-06, Godot 4.7.2 web template, `threads=false`)

| Step | Result |
| --- | --- |
| Anonymous connect (SDK fetches a token from `/v1/identity`) | ok |
| `subscribe(["SELECT * FROM player_pos WHERE map_id = 7"])` → `applied` | ok, only map 7 rows arrived (rows from other maps never showed up) |
| `reducers.set_pos(7,1,1)` → `on_insert` for own row | ok |
| `reducers.set_pos(7,2,2)` → `on_update(old, new)` | ok |
| `disconnect_db(true)` → cache cleared, `on_delete` for each cached row, then `disconnected` | ok |
| `connect_db` with a bad token | refused. On web only `disconnected` fires. On desktop, `connection_error(-1, "Abnormal closure")` fires as well |
| `connect_db` with the earlier token | ok, same identity, resubscribed, own row back in the cache |
| `reducers.set_pos(8,0,0)` → row leaves the `map_id = 7` view | ok, `on_delete` fired and the row is gone from the cache |
| Final | `SPIKE PASS (0 failures)`. The desktop headless run also passed. |

## The three questions

| | flametime (tested) | plaught-armor 3.0.0 (docs only) |
| --- | --- | --- |
| **Subscription filtered by `MapId`** | **Yes**, as an SQL string: `"SELECT * FROM player_pos WHERE map_id = %d"`. There are no bind parameters. SpacetimeDB 2.x subscriptions are SQL text, so we build the string ourselves (safe because `MapId` is an int). To switch maps: `subscribe` to the new map, then `unsubscribe` the old one. `SpacetimeDBSubscription.unsubscribe()` exists. | Same SQL strings, plus a `SpacetimeDBQuery.table(..).where(..)` builder that escapes values. Nicer, but the same capability. |
| **Our own auth token** | **Yes.** Set `options.token = <id_token>`, `one_time_token = true`, and `save_token = false` on the client node before `connect_db` (QwenWorld found that `connect_db` doesn't copy `save_token`). On web the token goes in the WS URL as `?token=` because browsers can't set an `Authorization` header. Desktop uses the header. `nodes/spacetime_auth` does the SpacetimeAuth OIDC token-endpoint exchange (`exchange(grant_type, fields, client_id)`), and `util/jwt_helper.gd` decodes `exp`. QwenWorld runs this in production with Discord JWTs on maincloud. | Yes: `options.token` plus a SpacetimeAuth node. |
| **Reconnect after the token expires** | **Not built in.** There's no auto-reconnect, backoff or token-provider hook, and `reconnect_db()` just reuses the old token. Our code has to: (1) on `disconnected`, check `exp` with `jwt_helper` and refresh the SpacetimeAuth token if needed; (2) **`call_deferred`** `connect_db(HOST, DB, options_with_new_token)` (see the gotcha below); (3) resubscribe in `connected`. The spike checked that a refused token surfaces and that a reconnect with a fresh token works and keeps the identity. Not verified: whether SpacetimeDB drops a live socket when the JWT's `exp` passes. As far as I know it validates only at connect, so expiry matters at the next reconnect. | Claimed built in: `auto_reconnect` with backoff and jitter, `reconnecting/reconnected/reconnect_failed` signals, automatic resubscribe, and a store-page-only `token_provider` for a fresh token before reconnect (not in the repo docs). Not tested. |

## Why flametime over plaught-armor

- **Proven here.** QwenWorld already ships the same copy on web and maincloud with SpacetimeDB 2.11, and this spike re-proved it against a local server.
- plaught-armor 3.0.0 (2026-11-26, 291.7 KB, MIT) is a hard fork of flametime, built with AI assistance. The Godot asset store marks 3.0.0 as **unstable**, and it has 10 stars and one review. Its extras (auto-reconnect, query builder, `token_provider`) are things we'd otherwise write, about 100 lines in our adapter. They don't justify depending on an unstable release we haven't tested. Revisit it if reconnect handling grows painful. Its API is nearly the same as flametime's, so switching later is cheap.
- Before switching, you'd want to download plaught-armor and run this same `main.gd` against it. You chose not to download it during this spike.

## Gotchas found (carry into `client/`)

1. **Don't call `connect_db` inside the `disconnected` handler.** The connection emits `disconnected` while `_is_connected` is still true, so the call is silently ignored ("Already connected or connecting"). Use `call_deferred`.
2. **`db` is null until the first `connect_db`.** Register `on_insert/on_update/on_delete` in `connected`. The SDK dedupes listeners, so re-registering after a reconnect is safe.
3. **`disconnect_db(true)` fires `on_delete` for every cached row.** Game code must not treat those as real despawns. Check a "disconnecting" flag.
4. **Web reports a refused token only as `disconnected`.** Treat "disconnected while connecting" as an auth or network failure.
5. **The web export logs a harmless parse error.** `core_types/module_config.gd` references `SpacetimeParsedSchema` from the excluded `codegen/` folder. The runtime never loads it, and QwenWorld has the same error. Excluding `core_types/module_config.gd` and `plugin_config.gd` too would remove it.
6. **On web the token is in the WebSocket URL.** It can show up in proxy and server logs. That's acceptable for SpacetimeAuth ID tokens with a short `exp`. A stricter fix would exchange the token at `/v1/identity/websocket-token` for a short-lived one, which means patching the addon.
7. **Codegen only runs from the editor dock.** `spikes/sdk/tools/codegen_cli.gd` runs it headless from a schema JSON (`/v1/database/<db>/schema?version=10`). Copy it into `client/tools/` for the importer pipeline. Bindings name tables and columns in snake_case (`player_pos`, `map_id`), and reducers too (`set_pos`). SQL uses the same names.
8. **Every table needs a primary key**, or the SDK's local cache doesn't store its rows (only insert and delete callbacks fire).
9. **Server build:** spacetime CLI 2.11 publishes with `-f net10.0`, so a `net8.0`-only csproj fails (`NETSDK1005`). Use QwenWorld's `StdbModule.csproj` (`net8.0;net10.0` plus the ILCompiler.LLVM items) and `global.json` (SDK 10.0.100). `[Table(Accessor = "...")]` builds fine on `SpacetimeDB.Runtime` 2.11.0.

## Version pin

- **SpacetimeDB server and CLI: 2.11.0** (installed locally; QwenWorld's maincloud module also targets 2.11)
- **`SpacetimeDB.Runtime`: 2.11.0.** Pin it exactly in `server/StdbModule.csproj` rather than `2.11.*`.
- **Client SDK: flametime commit `f6c59d7068e5dacbde0559906746d0a6c5933ffb`**, vendored unmodified. Its `plugin.cfg` says 0.3.2, so cite the commit, not that version. Upstream claims SpacetimeDB 2.3.0+, and codegen fetches schema `version=10`.
- Before moving to 2.17 (available), re-run this spike first.
