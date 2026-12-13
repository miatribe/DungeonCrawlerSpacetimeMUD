# Dungeon Crawler Spacetime MUD

First-person, grid-based multiplayer dungeon crawler: Godot 4 (GDScript, web) client,
SpacetimeDB (C#) server, maps from DCMM. See [docs/project-plan.md](docs/project-plan.md);
where things stand is in [docs/status.md](docs/status.md).

| Folder | What |
| --- | --- |
| `client/` | Godot 4.8 project (Compatibility renderer, web export preset `Web`) |
| `client/maps/` | DCMM runtime JSON exports (`dcmm-map` v1). The server imports the shared ones |
| `client/tests/maps/` | Sample DCMM maps used only by tests and the offline viewer (not exported) |
| `server/` | SpacetimeDB 2.11 C# module: `Rules/` (pure, unit-tested) and `Module/` (tables, reducers) |
| `server-tests/` | `dotnet run` unit tests for `server/Rules` |
| `tools/` | Map generators (`gen_tutorial_map.py`, `gen_world_maps.py`, `mapgen.py`), `import_map.py`, and `check_thin_walls.py` (touching cells with no connection) |
| `tools/monsters/` | Blender scripts that build the monster models into `client/assets/monsters/*.glb` (see below) |
| `docs/` | Plan, status, DCMM export format, SDK notes |

## Client layout

- `scripts/game.gd` (main scene `scenes/game.tscn`): login → name → solo tutorial → shared maps
- `scripts/net/net.gd`: autoload `Net`. Connection, subscriptions, reducer calls
- `scripts/net/login_store.gd`: the token this device keeps, and login codes (8 digits, shown once to a new character)
- `scripts/world/online_world.gd`: shared map. Requests become reducers; rows become motion and map state
- `scripts/world/local_world.gd` + `scripts/dcmm/dcmm_events.gd`: the client-only tutorial world and event interpreter
- `scripts/world/actors_layer.gd`: other players (boxes) and monsters (animated models; `LOOKS` maps each enemy type to a model, tint and size)
- `tests/monster_preview.tscn`: the monster models in the crypt hall, playing through their animations
- `scripts/ui/game_ui.gd`: login, name, HUD bars, message log, chat
- `scripts/main.gd` (`scenes/main.tscn`): the offline map harness (Tab cycles maps)

## Monster models

Slime, bat and goblin are built by Python scripts run inside Blender (5.0): each makes a
rigged mesh with `idle`, `move`, `attack`, `hit` and `die` animations. Materials named
`Body`, `BodyDark` and `BodyLight` are tinted per enemy type in the client.

```
blender -b --factory-startup --python tools/monsters/build.py -- [slime bat goblin] [--preview] [--closeup]
```

`--preview` renders a contact sheet per monster (a row per animation) to `tools/monsters/previews/`.

## Run locally

Controls: WASD move/strafe, Q/E turn, Space use, F attack, Enter chat (Esc cancels).

```powershell
$S = "$env:LOCALAPPDATA\SpacetimeDB\spacetime.exe"
& $S start --listen-addr 127.0.0.1:3000                     # separate terminal
& $S publish -s local dungeon -p server --yes
python tools/import_map.py client/maps/hub.json client/maps/crypt.json
godot --path client                                         # then "New character"
```

Logging in: anyone can connect. A new character gets an 8-digit login code once it has a name; the client also keeps the connection token, so the same device logs straight back in. Entering the code (on the login screen, or `--code=12345678`) trades it for that token. `/code` in chat shows your code again.

The server keeps maps as database rows, imported from the same `client/maps/*.json` the client draws. Re-import a map after editing it; that resets its doors, flags and monsters. To remove one (players on it go to the hub):

```powershell
& $S call -s local dungeon admin_unload_map crypt
```

Tests:

```powershell
cd server-tests; dotnet run                                              # server rules
godot --headless --path client --script res://tests/run_tests.gd         # client rules + tutorial
godot --headless --path client res://tests/e2e_online.tscn               # two bots against the local server
```

Scripted smoke run with a screenshot (F/B/L/R move, `<` `>` turn, U use, X attack):

```powershell
godot --path client -- --account=user://bot.txt --name=Bot1 "--tutorial-walk=<FU>FRFFFUFFFFR>U<BBLL<U>FFRFF<FF>FF" "--walk=FFF" --screenshot=shot.png
```

After changing server tables or reducers, regenerate the client bindings:

```powershell
curl.exe -s "http://127.0.0.1:3000/v1/database/dungeon/schema?version=10" -o schema.json
godot --headless --path client --script res://tools/codegen_cli.gd -- schema.json dungeon
```
