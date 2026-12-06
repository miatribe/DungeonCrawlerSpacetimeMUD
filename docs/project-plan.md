# Dungeon Crawler MMO: Project Plan

Dec 5, 2026 · @Tribe

A first-person, grid-based multiplayer dungeon crawler: a Godot 4 client in GDScript (web build), a SpacetimeDB backend in C#, and maps made in DCMM. Steps take time instead of being instant, so players and enemies follow the same real-time movement rules.

## Stack and key decisions

| Area | Decision |
| --- | --- |
| Client | Godot 4, GDScript only, web export (Compatibility renderer) |
| Backend | SpacetimeDB 2.x, C# server module |
| Client SDK | Community GDScript SDK (the official Godot SDK is C# and can't export to web) |
| Maps | DCMM, "JSON (DCMM runtime)" export, schema v1 |
| View | First-person, grid-based, 4 facings |
| Movement | Real-time steps with a per-action cooldown; enemies follow the same rule |
| Server maps | All shared (hub, dungeons); no server-side instances for now |
| Tutorial | Solo, runs fully on the client; nothing earned there comes from the client |
| Death | Return to the hub's start cell |
| Auth | Discord or GitHub via SpacetimeAuth (itch.io dropped for now) |
| Social | Global chat; unique player names |
| Progression | Levels with an exponential XP curve |

## Architecture

&#91;embedded content: system architecture · client, auth, server, map pipeline\]

The client and the importer read the same DCMM file, so collision on the server matches what players see. Every gameplay action goes through a reducer, and players see the results as row updates.

## Biggest risk: the GDScript client SDK

The official SpacetimeDB Godot SDK (added in 2.3) is C# and needs .NET Godot, which can't export to web. The project depends on a community GDScript SDK:

| SDK | Notes |
| --- | --- |
| [flametime/Godot-SpacetimeDB-SDK](https://relatedrepos.com/gh/flametime/Godot-SpacetimeDB-SDK) | Unofficial, pure GDScript, the most established |
| [plaught-armor spacetimedb sdk](https://store.godotengine.org/asset/plaught-armor/spacetimedb-sdk/) | Pure GDScript, Godot 4.7, says it exports to web; new, no reviews |

The spike (milestone 0) is a web export that connects to a local SpacetimeDB, calls a reducer and gets a row update back. It also checks:

- [ ] Parameterized subscriptions (filter by `MapId`)
- [ ] Supplying our own auth token (SpacetimeAuth ID token)
- [ ] Reconnect behavior when the token expires

Once it works, lock the SpacetimeDB server version to whatever the chosen SDK supports. Server code uses 2.x syntax: `Accessor`, not `Name`, on `[SpacetimeDB.Table]`.

## Maps: DCMM format and import pipeline

Each map is one DCMM JSON file, and the client and server both read it, so they always use identical geometry. The `.glb` export isn't used: doors, secret walls and hatches change state at runtime, and a static mesh can't show that.

| JSON key | Contents | Used for |
| --- | --- | --- |
| `map` | id, name, bounds, `start` cell + facing, default materials, `onLoad` event | Spawn point, hub return point |
| `levels` | Floors indexed by `z` | Multi-level maps |
| `cells` | `pos {x,y,z}`, `surfaces` (material per face + up/down), `onEnter`/`onExit`, `tags`, `data` | Rendering, triggers |
| `edges` | `from`, `to`, `dir`, `type` (opening, door, portcullis, secretWall, ladder, hatch, pit, grate…), `state`, optional `id` | Collision, doors |
| `connectionTypes` | Per state: `passable`, `blocksSight`, `transitions` | Collision rules |
| `props` | Levers, chests, plates, signs, torches: state, `onUse`, `params` | Interactables, spawners |
| `events`, `flags` | Conditions + actions scripting | Map logic |
| `customTypes` | Our own actions/conditions (e.g. `spawnMonster`) | Extensions |

**Collision rule (client and server):** `canMove(cell, dir)` is true when an edge exists in that direction and its type's current state is `passable`. No edge means a wall. Ladders, hatches and pits are edges with `dir: up/down`.

**Pipeline:**

1. Design the map in DCMM and export JSON
2. The client ships the JSON and builds the level from it (one quad per surface, materials from the material ids)
3. An importer script validates the JSON and calls an owner-only `AdminLoadMap(...)` reducer (`spacetime call`) with cells, edges, props and spawners
4. The server rejects maps that use event actions it doesn't support

**Enemy spawns:** DCMM has no spawner concept built in. Add a custom `spawner` prop type with params such as `{monster: "rat", respawnSec: 30, aggro: 5}`. The importer turns these into `SpawnPoint` rows.

## Server data model

All server maps are shared, so players simply carry a `MapId`; there is no instance table. Clients subscribe only to rows for their current map, plus chat.

| Table | Key fields | Notes |
| --- | --- | --- |
| `Player` | `Identity` (PK), `Name`, `NameLower` (unique), `Level`, `TotalXp` (ulong), `MapId`, `X`, `Y`, `Z`, `Facing`, `MoveStartedAt`, `NextActionAt`, `Hp`, `TutorialDone`, `LastChatAt` | `NameLower` makes names unique regardless of case |
| `MapDef` / `MapCell` / `MapEdge` / `MapProp` | Static geometry, edges, props, `start` cell + facing | Imported from DCMM |
| `EdgeState` | `MapId`, `EdgeKey`, `State` | Doors, portcullises, secret walls everyone sees |
| `PropState` | `MapId`, `PropId`, `State` | Levers, chests, torches |
| `MapFlag` / `PlayerFlag` | Flag name + value | DCMM flags, split by scope |
| `SpawnPoint` | `MapId`, cell, monster type, `RespawnSec`, `Aggro` | From `spawner` props |
| `Enemy` | `Id`, `MapId` (indexed), `TypeId`, `X`, `Y`, `Z`, `Facing`, `Hp`, `MoveStartedAt`, `NextActionAt`, `TargetId?`, `State` | Same movement fields as `Player` |
| `ChatMessage` | `Id` (autoinc), `SenderName`, `Text`, `SentAt` | Sender name copied onto each message |
| `EnemyTick` | Scheduled table, \~100–200 ms interval | Runs the AI |
| `CleanupTick` | Scheduled, \~60 s | Prunes old chat, handles respawns |

On a map change the client drops its old subscriptions and subscribes to the new map's `Enemy`, `Player`, `EdgeState` and `PropState` rows.

## Movement and enemies

Players and enemies follow one rule: one action per cooldown, every action checked by the server.

**Move request:**

1. The client sends `RequestMove(dir)` with an absolute direction
2. The server checks `now >= NextActionAt - grace` (\~50 ms), that `canMove` is true, and that no enemy is on the target tile
3. If it passes, the server sets `X,Y` to the destination right away (the tile is reserved), sets `MoveStartedAt = now`, and sets `NextActionAt = max(now, NextActionAt) + stepDuration`
4. Every client sees the row update and tweens the entity over `stepDuration`

**Details:**

- **Input buffering:** while a key is held, the client sends the next move when its tween is \~80% done. Because of the `max(...)`, sending early never makes anyone faster, so speed hacks don't work.
- **First-person controls:** forward, back, strafe left/right, turn left/right. The client converts these to an absolute direction before sending.
- **Facing matters on the server:** attacks hit the tile in front, and DCMM has a `playerFacing` condition. A `Turn(dir)` reducer has a short cooldown (\~150 ms); the client plays the turn animation immediately.
- **Attacks** use the same `NextActionAt` gate.
- **Players don't block players** in shared maps (no doorway griefing). Enemies do block. Other players are drawn as models or billboards tweened between cells, offset when two share a cell.
- Start server-authoritative with tweening; add client prediction only if it feels sluggish.

**Enemy AI:** each `EnemyTick`, loop over maps that have players, then over enemies whose `NextActionAt <= now`. Behavior goes idle → wander → chase (BFS toward the nearest player within aggro range) → attack when adjacent.

## Shared map state and events

In the hub and dungeons, door, prop and flag state lives on the server (`EdgeState`, `PropState`, `MapFlag`, `PlayerFlag`), and DCMM events run in a C# interpreter.

| DCMM concept | Rule on shared maps |
| --- | --- |
| Flags | Prefix convention: names starting `p.` are per-player (`PlayerFlag`); all others are per-map (`MapFlag`) |
| `once` events | Decide per event: once per map or once per player (same kind of convention) |
| `showMessage` | Sent only to the triggering player, via an event table |
| `teleport` | Moves only the triggering player |
| Unsupported actions | Importer/server rejects the map |

**Two interpreters:** GDScript for the tutorial, C# for shared maps. Keep the supported action set small and identical in both: `setFlag`, `addFlag`, `setPropState`, `setConnectionState`, `toggleConnectionState`, `showMessage`, `teleport`, `runEvent`, plus our custom `spawnMonster`.

## Tutorial, hub and death

New players go through a solo tutorial on the client, then join the shared hub; dying always sends a player back to the hub.

**Tutorial (client only):**

1. Log in, then pick a name; this creates the `Player` row with `TutorialDone = false`
2. If `TutorialDone` is false, the client loads the tutorial map locally (GDScript movement + GDScript event interpreter, no server calls)
3. At the end, the client calls `CompleteTutorial()`. The server sets the flag, places the player on the hub's `start` cell and facing, and grants a starting reward of an amount the server chooses

Skipping the tutorial by calling `CompleteTutorial` directly is harmless, because nothing earned in the tutorial comes from the client.

**Death:** when `Hp` reaches 0, one reducer sets `MapId = hub`, moves the player to the hub's start cell and facing, restores `Hp`, and adds a short respawn delay through `NextActionAt`. The client sees `MapId` change, swaps subscriptions and loads the hub. Death penalty is still undecided.

## Accounts and auth

Players log in with Discord or GitHub through SpacetimeAuth, so every login comes from one OIDC issuer. itch.io login is out of scope for now. No custom bridge or HTTP procedure is needed.

- **Login:** the client opens a SpacetimeAuth popup, the player picks Discord or GitHub, and the client gets an ID token. It connects to SpacetimeDB with that token. The game doesn't need to know which provider was used.
- **No anonymous connections:** every client arrives with a real JWT. `ClientConnected` throws if `ctx.SenderAuth.Jwt` is null or the issuer isn't SpacetimeAuth.
- **No Account/AccountIdentity layer for now:** a SpacetimeAuth login gives a stable `Identity`, so `Player` is keyed on `Identity`. Every gameplay reducer still checks that a `Player` row exists for `ctx.Sender`.

Providers: [SpacetimeAuth docs](https://spacetimedb.com/docs/core-concepts/authentication/spacetimeauth/) list Discord, GitHub, Google, Twitch, Kick, Steam and magic link. They don't say what it costs.

## Open question: one person, two logins

It's still unknown whether SpacetimeAuth merges a Discord login and a GitHub login into one user (e.g. by matching email). If it doesn't, one person using both providers gets **two separate characters**.

| Option | What it takes | When |
| --- | --- | --- |
| Accept it: clear login buttons, players pick one | Nothing | Launch default |
| Turn on SpacetimeAuth account linking, if it offers that | Project config only | If available |
| Build linking: bring back a small `Account` table + a one-time-code "link another login" flow | Server + UI work | Later, if players ask |

- [ ] Test merge behavior when setting up the SpacetimeAuth project
- [ ] Check SpacetimeAuth pricing and free-tier limits

## Auth in the build order

Auth is part of **build step 3**, together with player names and global chat. The token checks it depends on are part of the SDK spike (milestone 0).

## Names, chat and leveling

**Names:** a `SetName` reducer checks length (3–16), allowed characters, and uniqueness via `NameLower`.

**Chat:** a `SendChat` reducer with a length cap and a per-player rate limit (`LastChatAt`). Clients subscribe only to recent messages; `CleanupTick` prunes old ones.

**XP curve:** calculated only on the server. Store `TotalXp` as a `ulong`, and loop when awarding XP so one big kill can give several levels.

```latex
\text{xpToNext}(L) = \mathrm{round}\left(\text{base} \cdot \text{growth}^{L-1}\right)
```

| Level | base 100, growth 1.10 | base 100, growth 1.15 |
| --- | --- | --- |
| 1 → 2 | 100 | 100 |
| 10 → 11 | 236 | 352 |
| 20 → 21 | 612 | 1,423 |
| 50 → 51 | \~10,700 | \~94,200 |

Pure exponential growth eventually becomes a grind wall: scale enemy XP with depth or difficulty too, or set a level cap.

## Web build notes

- Use the Compatibility renderer, and connect to SpacetimeDB over `wss://`.
- Godot's threaded web export needs cross-origin isolation headers. The thread-less export avoids this and makes hosting (e.g. on itch.io) much easier.
- Do the SpacetimeAuth login in a popup (`window.open` via `JavaScriptBridge`), since the game may run inside an iframe.

## Build order

Milestones 1–2 give a playable single-player game before any backend work, and milestones 0–2 can run in parallel.

- [ ] **0. SDK spike:** GDScript SDK + web export talking to a local SpacetimeDB
- [ ] **1. DCMM loader (local):** render a level from JSON, `canMove`, first-person movement
- [ ] **2. Tutorial (local):** tutorial map + GDScript event interpreter
- [ ] **3. Accounts:** SpacetimeAuth login (Discord/GitHub), names, `TutorialDone`, global chat
- [ ] **4. Hub online:** importer + `AdminLoadMap`, server-authoritative movement, other players visible
- [ ] **5. Shared state:** door/prop/flag state + C# event interpreter
- [ ] **6. Enemies:** spawners, `EnemyTick`, chase AI
- [ ] **7. Progression:** combat, XP, level-ups, death returns to hub
- [ ] **8. Dungeons:** more maps and map transitions

## Open decisions

- [ ] Which GDScript SDK to use (decided by the spike)
- [ ] Death penalty, if any (e.g. losing progress toward the next level, never a whole level)
- [ ] Combat details: damage model, attack cooldowns, enemy types
- [ ] XP curve constants (base, growth) and whether to cap levels
- [ ] Flag-scope and `once` conventions, documented for map authors
- [ ] Step duration and turn cooldown values
- [ ] Whether SpacetimeAuth merges Discord and GitHub logins, and its pricing

## Sources

- [DCMM — Dungeon Crawler Map Maker](https://miatribe.github.io/DungeonCrawlerMapMaker/) (JSON export inspected 2026-12-05)
- [SpacetimeDB authentication](https://spacetimedb.com/docs/core-concepts/authentication)
- [SpacetimeAuth](https://spacetimedb.com/docs/core-concepts/authentication/spacetimeauth/)
- [SpacetimeDB schedule tables](https://spacetimedb.com/docs/tables/schedule-tables)
- [SpacetimeDB Godot tutorial](https://spacetimedb.com/docs/tutorials/godot)
- [flametime/Godot-SpacetimeDB-SDK](https://relatedrepos.com/gh/flametime/Godot-SpacetimeDB-SDK)
- [plaught-armor spacetimedb sdk](https://store.godotengine.org/asset/plaught-armor/spacetimedb-sdk/)
