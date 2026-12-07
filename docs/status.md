# Status (2026-12-06)

M0–M2 are in commit `1a072d0`, and M3–M8 (a first playable pass) are in `428cade`. Both are pushed to [miatribe/DungeonCrawlerSpacetimeMUD](https://github.com/miatribe/DungeonCrawlerSpacetimeMUD).

## What works, and how it was checked

| Milestone | State | Checked by |
| --- | --- | --- |
| M3 accounts | Unique names (case-insensitive), `TutorialDone`, tutorial reward (50 XP, once), global chat with a rate limit. SpacetimeAuth sign-in is written but untested (no client id yet). A dev login uses anonymous identities when the server's auth is off. | E2E, real client run |
| M4 hub online | The importer loads maps (`admin_load_map`, owner only, with a content hash); `admin_unload_map` removes one. Movement is server-authoritative with a cooldown. Other players are visible, and each map has its own subscription. | E2E, screenshot |
| M5 shared state | Doors, levers, gates and surfaces are shared through the `EdgeState`, `PropState` and `SurfaceState` tables. The C# event interpreter mirrors the GDScript one. | E2E (shrine door), server unit tests |
| M6 enemies | Spawners, a 150 ms enemy tick (it runs only on maps with online players), idle, wander and chase AI with breadth-first pathing, and respawns. | E2E, real client run |
| M7 progression | Melee combat (F), XP and level-ups (exponential curve), HP and XP bars, damage numbers. Death sends you to the hub at full HP after 3 s. | E2E (kill, XP, death), screenshot |
| M8 dungeons | `crypt` map: rats, a bat, skeletons, a goblin and a ghoul, a two-lever shared gate, a ladder down to the ossuary, and a portal back to the hub. Map changes swap subscriptions on the client. | E2E (portal), real client run |

Test results at the end of this session:

- `server-tests`: 63 checks pass.
- `client/tests/run_tests.gd`: 2004 checks pass.
- `client/tests/e2e_online.tscn`: **E2E PASS**. Two bots against the local server covered:
  - names, tutorial reward and the hub;
  - seeing each other, chat and the chat rate limit;
  - the cooldown, a bump, and the shared door;
  - the crypt portal and map-filtered rows;
  - killing a rat for XP, then dying and respawning on the hub.
- The real client ran the whole flow windowed with scripted input: login, name, the full tutorial, hub, crypt, and killing a rat.
- Web export (`client/builds/web`, threads off): it loads, connects, gets a dev identity and shows the name prompt. Keys typed by the automated browser didn't reach Godot's text box, so the web name entry and gameplay still need a try by hand.

## Needs you

1. **SpacetimeAuth client.** Create a client in the SpacetimeAuth dashboard with Discord and GitHub enabled.
   - Register two redirect URIs: `http://127.0.0.1:8077/callback` for desktop and the web game's page URL.
   - Put its `client_id` in `client/config/online.json` (`auth.client_id`).
   - On the server, run `admin_configure_auth true "client_xxx"`. More than one id is comma-separated.
   - Until then, the Sign in button is disabled and only Dev login works (when auth is off).
2. **Where to host:** maincloud or self-hosted. Set `server` and `database` in `config/online.json`, then publish and import the maps there.
3. **Design calls I made provisionally:**
   - Death penalty: none beyond the trip home.
   - Monster stats and the XP table: `server/Rules/Progression.cs`.
   - Max level: 50.
   - Shared-map rules:
     - `p.*` flags are per player.
     - Other flags and named events are per map.
     - Inline `once` is per player.
     - Messages and teleports reach only the player who triggered them.
4. **keep-of-echoes** uses custom `playSound` and `hasItem`, which the server rejects. Either implement them (items would be a new system) or drop them from that map.

## Known gaps and rough edges

- **Visuals:** monsters and players are coloured boxes with labels; there are no models, animations or sound. `spawner` props aren't drawn.
- **Motion:**
  - A step followed by a fall in one action shows as one motion.
  - Remote motion chains row durations, so a burst of updates can lag briefly before snapping.
- **Network:**
  - There's no automatic reconnect. If the connection drops, you return to the login screen.
  - Token refresh (`refresh_token`) isn't used yet.
  - With network latency, chained steps have a gap of about (RTT − 60 ms) between them. That's playable; client-side prediction could remove it later.
- **Map content:** the hub and crypt come from `tools/gen_world_maps.py`, not DCMM. Redraw them in DCMM, keeping the map ids, prop types (`spawner` params: `monster`, `respawnSec`, `aggro`) and custom types (`changeMap`, `spawnMonster`, `heal`, `minLevel`).
- **Local database:** the E2E test leaves bot players there (names like `Ann12345`).
- **Web build:** it logs a harmless `SpacetimeParsedSchema` parse error, as noted in `docs/sdk-notes.md`.

## Changing the server

After editing tables or reducers:

1. Run `spacetime publish -s local dungeon -p server`.
2. Regenerate the bindings (see the README).
3. Re-import the maps if their rows changed.

Map state (doors and so on) persists until the map is re-imported.
