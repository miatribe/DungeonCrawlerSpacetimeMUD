# Backlog

A running list of what to fix, change and add next. Seeded from a code review on 2026-12-07
(server 63/63 and client 2004/2004 checks passing at that point). Add your own notes from
play-testing under **Play-test notes** at the bottom; move items up into a section once they're
understood.

## Bugs and risks (from review)

- [x] **Chat BBCode injection.** [game_ui.gd:270](../client/scripts/ui/game_ui.gd#L270) escapes with
  `xml_escape()`, which doesn't touch `[`, and the chat log has `bbcode_enabled`. A player can
  send `[font_size=200]`, `[color=…]` or fake `[b]Name[/b]:` lines to spoof others. Escape `[` as
  `[lb]` (names are already restricted, so only the text needs it).
- [x] **Everyone's private messages are readable.** `PlayerMessage` is `Public = true`
  ([Tables.cs:63](../server/Module/Tables.cs#L63)); the client only *chooses* to filter by `owner`.
  Any client can `SELECT * FROM player_message`. Same for full `Player` rows (XP, kill/death
  counts, timing fields). Use SpacetimeDB 2.x views / row-level filtering, or make it private and
  expose a per-sender view.
- [x] **Map reload leaves delayed events behind.** `AdminLoadMap` calls `ClearMap`
  ([Admin.cs:231](../server/Module/Admin.cs#L231)), which doesn't delete `DelayedEvent` rows for the
  map (only `AdminUnloadMap` does). A pending `runEvent` with `delayMs` will then fire against the
  freshly imported map. Move that loop into `ClearMap`. Also clear the map's `CombatEvent` rows there.
- [x] **`heal` has no limit.** [World.cs:264](../server/Module/World.cs#L264): a usable prop with
  `heal` can be spammed every 250 ms in combat. Decide on a cooldown (per player, per prop) or make
  it a one-shot through `once`.
- [x] **Enemies have no leash.** Chasing enemies follow you anywhere within `MaxPath` and never
  return to their spawner, so they pile up at doors/portals and drift around the map over time.
  Add a home cell + max distance, and walk back when the target is lost.

Done 2026-12-07:
- Chat escapes `[` as `[lb]` (`GameUi.bbcode_escape`, tested).
- `player_message` has a row-level security filter (`owner = :sender`); `Player` rows stay public
  because other clients need them to draw you. Decide later whether XP/kills/deaths should be hidden.
- `ClearMap` now also drops the map's `DelayedEvent` and `CombatEvent` rows.
- `heal` takes `cooldownSec` (default 60, 0 = none), per player and shared by all heal sources;
  new `healReady` condition. Hub heals use 0; the crypt altar uses 60.
- Spawner enemies are leashed (`EnemyAi.LeashFor`: max(8, 2×aggro)). Past it they walk home,
  ignore players, heal to full and reset their aggro; unreachable home = teleport back. Wandering
  stays within half the leash. Enemies from `spawnMonster` events aren't leashed (no home).

## Cleanups

- [ ] `PlayerAt` ([World.cs:53](../server/Module/World.cs#L53)) is unused. Either delete it or use it:
  right now players can stand on each other's cell (intended? decide and write it down).
- [x] `CanMoveIgnoringOccupants` ([Actions.cs:216](../server/Module/Actions.cs#L216)) only forwards
  to `CanMove`; inline it.
- [ ] `AdminLoadMap` uses `!` on `Monsters.Find(...)` ([Admin.cs:168](../server/Module/Admin.cs#L168)).
  Safe today because `Problems()` validates spawners first, but a `?? throw` with a message is cheap.
- [ ] Enemy tick cost: `EnemyAt` scans every enemy on the map and is called from `Occupied` inside the
  BFS, so each enemy's think is O(cells × enemies). Fine at the current sizes; build a per-tick
  occupancy set before maps get big or busy.
- [ ] The E2E test leaves bot players (`Ann12345` etc.) in the local DB. Add a cleanup step or an
  owner-only `admin_delete_player`.

## Before going public

- [ ] SpacetimeAuth client id (see [status.md](status.md) "Needs you") and `admin_configure_auth true`.
- [ ] `allow_dev_login` is `true` in [config/online.json](../client/config/online.json); a public build
  should ship with it `false` (the server refuses anyway once auth is on, but the button shouldn't show).
- [ ] Pick hosting (maincloud vs self-hosted) and a static host for the web build.
- [ ] Reconnect on drop instead of going back to the login screen; use `refresh_token`.
- [ ] Release (not debug) web export; install `wasm-opt` so `spacetime publish` optimises the module.

## Gameplay and content

- [ ] Real models/animations for players and monsters (currently labelled boxes); draw `spawner` props.
- [ ] Sound.
- [ ] Redraw `hub` and `crypt` in DCMM (keep the map ids and custom types; see status.md).
- [ ] Monster roster only scales to ~level 6; max level is 50. More content or a lower cap.
- [ ] Death penalty (currently none beyond the walk back).
- [ ] Items / loot / equipment (damage and HP are purely level-based right now).
- [ ] Client-side prediction to hide the ~(RTT − 60 ms) gap between chained steps.

## Play-test notes

<!-- Add notes here as you play. Rough is fine. -->

-
