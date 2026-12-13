using System.Text.Json.Nodes;
using DungeonRules;

// Console tests for server/Rules. Exit code 1 on any failure.
int checks = 0, failures = 0;
void Check(bool ok, string what)
{
    checks++;
    if (!ok) { failures++; Console.Error.WriteLine("FAIL: " + what); }
}

string repo = FindRepo();
string MapPath(string name) => File.Exists(Path.Combine(repo, "client", "maps", name + ".json"))
    ? Path.Combine(repo, "client", "maps", name + ".json")
    : Path.Combine(repo, "client", "tests", "maps", name + ".json");  // test-only sample maps

// --- Grid ---------------------------------------------------------------------------
Check(Grid.EdgeKey(3, 2, 2, 0, Grid.East) == Grid.EdgeKey(3, 3, 2, 0, Grid.West), "edge key same from both sides (E/W)");
Check(Grid.EdgeKey(3, 2, 2, 0, Grid.South) == Grid.EdgeKey(3, 2, 3, 0, Grid.North), "edge key same from both sides (S/N)");
Check(Grid.EdgeKey(3, 2, 2, 0, Grid.Up) == Grid.EdgeKey(3, 2, 2, 1, Grid.Down), "edge key same from both sides (U/D)");
Check(Grid.EdgeKey(3, 2, 2, 0, Grid.East) != Grid.EdgeKey(3, 2, 2, 0, Grid.South), "different sides differ");
Check(Grid.CellKey(1, 0, 0, -16) != Grid.CellKey(1, 0, 0, 15), "z sign kept");
Check(Grid.CellKey(1, 5, 5, 0) != Grid.CellKey(2, 5, 5, 0), "map id kept");
Check(Grid.EdgeKeyString(4, 1, 0, Grid.West) == "3,1,0:east", "edge key string canonical");
Check(Grid.Turn(Grid.North, -1) == Grid.West && Grid.Turn(Grid.West, 1) == Grid.North, "turning wraps");

// --- Timing -------------------------------------------------------------------------
Check(!MoveRules.CanAct(1000, 1300) && MoveRules.CanAct(1240, 1300), "queue window");
Check(MoveRules.NextActionAfter(1240, 1300, 300) == 1600, "early action gains nothing");

// --- Progression (plan table: base 100, growth 1.10) -----------------------------------
Check(Progression.XpToNext(1) == 100, "xp 1->2 = 100");
Check(Progression.XpToNext(10) == 236, $"xp 10->11 = 236 (got {Progression.XpToNext(10)})");
Check(Progression.XpToNext(20) == 612, $"xp 20->21 = 612 (got {Progression.XpToNext(20)})");
Check(Progression.LevelFor(0) == 1 && Progression.LevelFor(99) == 1 && Progression.LevelFor(100) == 2, "level thresholds");
Check(Progression.LevelFor(Progression.XpForLevel(7)) == 7, "XpForLevel / LevelFor agree");
Check(Progression.LevelFor(Progression.XpForLevel(5) + 10_000) > 5, "one big award gives several levels");
Check(Progression.LevelFor(ulong.MaxValue / 2) == Progression.MaxLevel, "level cap");
Check(Progression.TutorialRewardXp < Progression.XpToNext(1), "tutorial reward stays under a level");
var slime = Monsters.Find("slime")!;
Check(Progression.KillXp(slime, 1) == slime.Xp && Progression.KillXp(slime, 20) < slime.Xp, "kill XP decays when out-levelled");

// --- Names and chat ----------------------------------------------------------------
Check(Names.Problem("Ab") is not null && Names.Problem("Abc") is null, "name length");
Check(Names.Problem("1abc") is not null && Names.Problem("a b c") is not null && Names.Problem("Zed_the-2") is null, "name characters");
Check(Names.Problem(new string('a', 17)) is not null, "name max");
Check(ChatRules.Clean(" hi\u0007 there \n") == "hi there", "chat strips control characters");

// --- Flag values ---------------------------------------------------------------------
foreach (var v in new object?[] { true, false, 5L, -3L, 1.5, "text:with|stuff" })
    Check(Equals(EventRunner.Decode(EventRunner.Encode(v)), v), $"flag encode round trip {v}");
Check(EventRunner.Compare(3L, ">", 2.0) && EventRunner.Compare(3L, "==", 3.0), "numeric compare across int/float");
Check(!EventRunner.Compare("abc", ">", 1L) && !EventRunner.Compare(true, "==", 1L), "mixed types don't compare");
Check(EventRunner.Normalize(JsonNode.Parse("2.0")) is long, "whole JSON numbers are ints");

// --- DCMM parsing ------------------------------------------------------------------
foreach (var name in new[] { "tutorial", "doors-levers-levels", "keep-of-echoes", "trap-gauntlet", "hub", "crypt" })
{
    var m = DcmmMapData.Parse(File.ReadAllText(MapPath(name)));
    Check(m.Cells.Count > 0 && m.Edges.Count > 0, $"{name} parses");
    var problems = m.Problems();
    if (name == "tutorial")
        Check(problems.Count == 1 && problems[0].Contains("completeTutorial"), $"tutorial: only the client-only custom action is unsupported ({string.Join("; ", problems)})");
    else if (name == "keep-of-echoes")
        // Uses engine-specific custom types (playSound, hasItem) the server doesn't implement.
        Check(problems.Count > 0 && problems.All(p => p.Contains("custom")), $"keep: only custom types rejected ({string.Join("; ", problems)})");
    else
        Check(problems.Count == 0, $"{name}: importable ({string.Join("; ", problems)})");
}
foreach (var (bad, why) in new[] {
    ("[]", "not an object"), ("{\"format\":\"dcmm-map\",\"schemaVersion\":2}", "schema"),
    ("{\"format\":\"x\",\"schemaVersion\":1}", "format") })
{
    try { DcmmMapData.Parse(bad); Check(false, $"rejects {why}"); }
    catch (FormatException) { Check(true, $"rejects {why}"); }
}

// --- Event interpreter against the tutorial's lever/gate logic -----------------------
{
    var m = DcmmMapData.Parse(File.ReadAllText(MapPath("tutorial")));
    var host = new FakeHost(m);
    var run = new EventRunner(host);
    run.Run("pullLeverB");
    Check(host.Props["lever_b"] == "on" && host.EdgeById("gate") == "closed", "one lever: gate stays closed");
    Check(host.Messages.Last().Contains("mechanism waits"), "one lever message");
    run.Run("pullLeverA");
    Check(host.EdgeById("gate") == "open", "both levers open the gate");
    Check(Equals(host.MapFlags["gate_openings"], 1L), "addFlag counted");
    run.Run("pullLeverA");
    Check(host.EdgeById("gate") == "closed", "lever back closes the gate");
    run.Run("bumpGate");
    Check(host.Messages.Last().Contains("closed again"), "flag-gated bump text");
    // once (named, per map) vs inline (per player)
    run.Run("finish");
    run.Run("finish");
    Check(host.Customs.Count(c => c == "completeTutorial") == 1, "once event runs once");
    Check(host.Fired.Contains("map|finish"), "named event fired per map");
    var hint = m.Cells.First(c => c.X == 4 && c.Y == 1).OnEnter!;
    run.RunRef(hint, "cell:4,1,0:onEnter");
    run.RunRef(hint, "cell:4,1,0:onEnter");
    Check(host.Messages.Count(t => t.Contains("A door blocks")) == 1 && host.Fired.Contains("player|cell:4,1,0:onEnter"), "inline once is per player");
    // depth guard
    host.ExtraEvents["loop"] = JsonNode.Parse("{\"actions\":[{\"type\":\"addFlag\",\"name\":\"n\",\"amount\":1},{\"type\":\"runEvent\",\"event\":\"loop\"}]}")!.AsObject();
    run.Run("loop");
    Check(Equals(host.MapFlags["n"], (long)EventRunner.MaxDepth + 1), "runEvent recursion stops at max depth");
    // p.-scoped flags go to the player
    run.RunRef("{\"actions\":[{\"type\":\"setFlag\",\"name\":\"p.key\",\"value\":true}]}", "x");
    Check(host.PlayerFlags.ContainsKey("p.key") && !host.MapFlags.ContainsKey("p.key"), "p. flags are per player");
}

// --- Enemy AI ------------------------------------------------------------------------
{
    // A 6x3 room with a wall segment: open everywhere except between (2,0)-(2,1) and (2,1)-(2,2) columns.
    var walls = new HashSet<(int, int, byte)>();
    void Wall(int x, int y, byte d)
    {
        walls.Add((x, y, d));
        var (dx, dy, _) = Grid.Delta(d);
        walls.Add((x + dx, y + dy, Grid.Opposite(d)));
    }
    // Vertical wall between x=2 and x=3 for y=0..1; gap at y=2.
    Wall(2, 0, Grid.East);
    Wall(2, 1, Grid.East);
    bool InRoom(int x, int y) => x >= 0 && x < 6 && y >= 0 && y < 3;
    bool Open(int x, int y, int z, byte d)
    {
        var (dx, dy, _) = Grid.Delta(d);
        return InRoom(x + dx, y + dy) && !walls.Contains((x, y, d));
    }
    var players = new List<EnemyAi.Target> { new(1, 4, 0, 0) };
    var rng = new Random(1);
    // At (2,0) the wall is east, so the only way round is south through the gap.
    var d1 = EnemyAi.Decide(2, 0, 0, Grid.North, 8, players, Open, Open, rng);
    Check(d1.Kind == EnemyAi.Kind.Step && d1.Dir == Grid.South, $"chases around the wall (got {d1.Kind} {d1.Dir})");
    var d2 = EnemyAi.Decide(3, 0, 0, Grid.North, 8, players, Open, Open, rng);
    Check(d2.Kind == EnemyAi.Kind.Turn && d2.Dir == Grid.East, "turns to face an adjacent player");
    var d3 = EnemyAi.Decide(3, 0, 0, Grid.East, 8, players, Open, Open, rng);
    Check(d3.Kind == EnemyAi.Kind.Attack, "attacks when facing");
    var d4 = EnemyAi.Decide(2, 0, 0, Grid.East, 8, new List<EnemyAi.Target> { new(1, 3, 0, 0) }, Open, Open, rng);
    Check(d4.Kind == EnemyAi.Kind.Step, "doesn't attack through a wall");
    var d5 = EnemyAi.Decide(0, 0, 0, Grid.East, 2, players, Open, Open, rng);
    Check(d5.NewState != EnemyAi.Chase, "ignores players outside aggro range");

    // Leash: a long open corridor, home at x=0, leash 4.
    bool Corridor(int x, int y, int z, byte d)
    {
        var (dx, dy, _) = Grid.Delta(d);
        return dy == 0 && x + dx >= 0 && x + dx < 30;
    }
    var home = new EnemyAi.Home(0, 0, 0, 4);
    var far = new List<EnemyAi.Target> { new(1, 7, 0, 0) };
    var l1 = EnemyAi.Decide(4, 0, 0, Grid.East, 8, far, Corridor, Corridor, rng, home, EnemyAi.Chase);
    Check(l1.Kind == EnemyAi.Kind.Step && l1.Dir == Grid.East && l1.NewState == EnemyAi.Chase, "chases up to the leash");
    var l2 = EnemyAi.Decide(5, 0, 0, Grid.East, 8, far, Corridor, Corridor, rng, home, EnemyAi.Chase);
    Check(l2.Kind == EnemyAi.Kind.Step && l2.Dir == Grid.West && l2.NewState == EnemyAi.Return, $"past the leash it turns back (got {l2.Kind} {l2.Dir} {l2.NewState})");
    var near = new List<EnemyAi.Target> { new(1, 3, 0, 0) };
    var l3 = EnemyAi.Decide(2, 0, 0, Grid.West, 8, near, Corridor, Corridor, rng, home, EnemyAi.Return);
    Check(l3.Kind == EnemyAi.Kind.Step && l3.Dir == Grid.West && l3.NewState == EnemyAi.Return, "returning ignores an adjacent player");
    var l4 = EnemyAi.Decide(0, 0, 0, Grid.West, 8, new List<EnemyAi.Target>(), Corridor, Corridor, rng, home, EnemyAi.Return);
    Check(l4.Kind == EnemyAi.Kind.Wait && l4.NewState == EnemyAi.Idle, "home again: back to idle");
    var l5 = EnemyAi.Decide(9, 0, 1, Grid.West, 8, new List<EnemyAi.Target>(), Corridor, Corridor, rng, home, EnemyAi.Chase);
    Check(l5.Kind == EnemyAi.Kind.Reset, "home on another level: reset");
    int maxFromHome = 0;
    var wr = new Random(7);
    int wx = 0;
    for (int i = 0; i < 2000; i++)
    {
        var w = EnemyAi.Decide(wx, 0, 0, Grid.East, 3, new List<EnemyAi.Target>(), Corridor, Corridor, wr, home, EnemyAi.Idle);
        if (w.Kind == EnemyAi.Kind.Step) wx += Grid.Delta(w.Dir).Item1;
        maxFromHome = Math.Max(maxFromHome, Math.Abs(wx));
    }
    Check(maxFromHome <= 2, $"wandering stays within half the leash (max {maxFromHome})");
}

Console.WriteLine($"{checks} checks, {failures} failures");
return failures == 0 ? 0 : 1;

static string FindRepo()
{
    var dir = new DirectoryInfo(AppContext.BaseDirectory);
    while (dir is not null && !Directory.Exists(Path.Combine(dir.FullName, "client", "maps"))) dir = dir.Parent;
    return dir?.FullName ?? throw new Exception("repo root not found");
}

/// IEventHost over a parsed map, for tests.
sealed class FakeHost : IEventHost
{
    readonly DcmmMapData map;
    public readonly Dictionary<string, string> Edges = new();   // "x,y,z:dir" -> state
    public readonly Dictionary<string, string> Props = new();
    public readonly Dictionary<string, object?> MapFlags = new();
    public readonly Dictionary<string, object?> PlayerFlags = new();
    public readonly HashSet<string> Fired = new();
    public readonly List<string> Messages = new();
    public readonly List<string> Customs = new();
    public readonly Dictionary<string, JsonObject> ExtraEvents = new();
    public (int x, int y, int z) Cell;
    public byte Facing;

    public FakeHost(DcmmMapData m)
    {
        map = m;
        foreach (var e in m.Edges) Edges[Grid.EdgeKeyString(e.X, e.Y, e.Z, e.Dir)] = e.State;
        foreach (var p in m.Props) Props[p.Id] = p.State;
        Cell = (m.StartX, m.StartY, m.StartZ);
        Facing = m.StartFacing;
    }

    public string? EdgeById(string id)
    {
        var e = map.Edges.First(e => e.Id == id);
        return Edges[Grid.EdgeKeyString(e.X, e.Y, e.Z, e.Dir)];
    }

    string? Key(JsonObject t)
    {
        if (t["kind"]?.GetValue<string>() == "edge")
        {
            var e = map.Edges.FirstOrDefault(e => e.Id == t["id"]?.GetValue<string>());
            return e is null ? null : Grid.EdgeKeyString(e.X, e.Y, e.Z, e.Dir);
        }
        var (x, y, z) = DcmmMapData.Pos(t["cell"]);
        var k = Grid.EdgeKeyString(x, y, z, Grid.ParseDir(t["dir"]!.GetValue<string>()));
        return Edges.ContainsKey(k) ? k : null;
    }

    public JsonObject? EventById(string id)
        => ExtraEvents.TryGetValue(id, out var ev) ? ev : map.Events.TryGetValue(id, out var j) ? JsonNode.Parse(j)!.AsObject() : null;
    public string? EdgeState(JsonObject target) => Key(target) is { } k ? Edges[k] : null;
    public bool SetEdgeState(JsonObject target, string state)
    {
        if (Key(target) is not { } k) return false;
        Edges[k] = state;
        return true;
    }
    public string? PropState(string propId) => Props.GetValueOrDefault(propId);
    public bool SetPropState(string propId, string state)
    {
        if (!Props.ContainsKey(propId)) return false;
        Props[propId] = state;
        return true;
    }
    public object? GetFlag(string name)
    {
        var d = name.StartsWith("p.") ? PlayerFlags : MapFlags;
        if (d.TryGetValue(name, out var v)) return v;
        return map.Flags.TryGetValue(name, out var init) ? EventRunner.Normalize(init) : null;
    }
    public void SetFlag(string name, object? value) => (name.StartsWith("p.") ? PlayerFlags : MapFlags)[name] = value;
    public bool IsFired(string key, bool perPlayer) => Fired.Contains((perPlayer ? "player|" : "map|") + key);
    public void MarkFired(string key, bool perPlayer) => Fired.Add((perPlayer ? "player|" : "map|") + key);
    public bool HasPlayer => true;
    public (int x, int y, int z) PlayerCell => Cell;
    public byte PlayerFacing => Facing;
    public bool HasCell(int x, int y, int z) => map.Cells.Any(c => c.X == x && c.Y == y && c.Z == z);
    public void Teleport(int x, int y, int z, byte? facing) { Cell = (x, y, z); if (facing is { } f) Facing = f; }
    public void Message(string text) => Messages.Add(text);
    public void ScheduleEvent(string eventId, long delayMs) { }
    public void SetSurface(int x, int y, int z, string side, string material) { }
    public void CustomAction(string id, JsonObject args) => Customs.Add(id);
    public bool CustomCondition(string id, JsonObject args) => false;
    public void Warn(string text) => Console.Error.WriteLine("warn: " + text);
}
