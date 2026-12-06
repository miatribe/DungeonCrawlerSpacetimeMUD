# Dungeon Crawler Spacetime

First-person, grid-based multiplayer dungeon crawler: Godot 4 (GDScript, web) client,
SpacetimeDB (C#) server, maps from DCMM. See [docs/project-plan.md](docs/project-plan.md).

| Folder | What |
| --- | --- |
| `client/` | Godot 4.7 project (Compatibility renderer) |
| `client/maps/` | DCMM runtime JSON exports (`dcmm-map` v1) |
| `server/` | SpacetimeDB C# module (milestone 3+) |
| `tools/` | `gen_tutorial_map.py` (writes `client/maps/tutorial.json`); map importer later (milestone 4) |
| `docs/` | Plan and the DCMM export format reference |

## Client layout

- `scripts/dcmm/dcmm_map.gd` — `DcmmMap`: parse + validate an export, `can_move`, live edge/prop state
- `scripts/dcmm/dcmm_level_builder.gd` — geometry: one quad per surface batched per material; doors, gates, hatches, ladders, secret walls, props
- `scripts/world/move_rules.gd` — step/turn/use durations and the `NextActionAt` gate (mirror in C# on the server)
- `scripts/dcmm/dcmm_events.gd` — `DcmmEvents`: GDScript event interpreter (conditions, actions, `once`, delayed `runEvent`), semantics from DCMM's `runtime.ts`. `SUPPORTED_ACTIONS` is the list the C# server interpreter must match
- `scripts/world/local_world.gd` — client-only "server" for the solo tutorial: `request_move` / `request_turn` / `request_use` / `teleport`, following DCMM's movement and use rules
- `scripts/player/` — first-person view (interpolates `MoveStartedAt` → `NextActionAt`) and input
- `scripts/main.gd` — local play harness: map, logic, HUD and message log. Custom action `completeTutorial` is stubbed until milestone 3

## Run

Controls: WASD move/strafe, Q/E or arrows turn, Space use, Tab next map. The tutorial loads first.

```powershell
# tests (from client/)
godot --headless --script res://tests/run_tests.gd
# screenshot after scripted inputs (F/B/L/R move, < > turn, U use)
godot --path . -- --map=res://maps/keep-of-echoes.json --walk="FUF" --screenshot=shot.png
# regenerate the tutorial map (from the repo root)
python tools/gen_tutorial_map.py
```
