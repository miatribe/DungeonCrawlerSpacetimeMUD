using System.Text.Json.Nodes;

namespace DungeonRules;

/// A parsed DCMM runtime export ("dcmm-map", schema v1), as the server needs it. The client
/// reads the same file (client/scripts/dcmm/dcmm_map.gd), so geometry always matches.
/// Event references (onEnter, onUse...) are kept as JSON text: an event id string or an
/// inline event object.
public sealed class DcmmMapData
{
    public string Id = "", Name = "";
    public int StartX, StartY, StartZ;
    public byte StartFacing;
    public string? OnLoad;
    public readonly List<Cell> Cells = new();
    public readonly List<Edge> Edges = new();
    public readonly List<ConnState> ConnStates = new();
    public readonly List<Prop> Props = new();
    public readonly Dictionary<string, string> Events = new();      // id -> event JSON
    public readonly Dictionary<string, JsonNode?> Flags = new();     // name -> initial value
    public readonly HashSet<string> CustomTypes = new();

    public sealed class Cell
    {
        public int X, Y, Z;
        public string? OnEnter, OnExit;
    }

    public sealed class Edge
    {
        public int X, Y, Z;          // canonical from-cell
        public byte Dir;             // East, South or Up
        public string Type = "", State = "";
        public string? Id, OnUse, OnBump;
    }

    public sealed class ConnState
    {
        public string Type = "", Kind = "", State = "";
        public bool Passable, BlocksSight;
        public string[] Transitions = Array.Empty<string>();
        public int StateCount;
    }

    public sealed class Prop
    {
        public string Id = "", Type = "", State = "";
        public int X, Y, Z;
        public string Side = "";     // "" = floor
        public string? OnUse;
        public JsonObject Params = new();
    }

    public const int SupportedSchema = 1;

    /// Parses and structurally checks an export. Throws FormatException with a readable reason.
    public static DcmmMapData Parse(string json)
    {
        JsonNode? root;
        try { root = JsonNode.Parse(json); }
        catch (Exception e) { throw new FormatException($"not JSON: {e.Message}"); }
        if (root is not JsonObject o) throw new FormatException("not a JSON object");
        if (Str(o, "format") != "dcmm-map") throw new FormatException("format is not dcmm-map");
        if (Int(o, "schemaVersion") != SupportedSchema)
            throw new FormatException($"unsupported schemaVersion {o["schemaVersion"]}");

        var m = new DcmmMapData();
        var map = o["map"] as JsonObject ?? throw new FormatException("missing map");
        m.Id = Str(map, "id");
        m.Name = Str(map, "name") is { Length: > 0 } n ? n : m.Id;
        if (string.IsNullOrEmpty(m.Id)) throw new FormatException("map.id is empty");
        var start = map["start"] as JsonObject ?? throw new FormatException("map has no start");
        (m.StartX, m.StartY, m.StartZ) = Pos(start["cell"]);
        m.StartFacing = Grid.ParseDir(Str(start, "facing") is { Length: > 0 } f ? f : "north");
        if (m.StartFacing > Grid.West) throw new FormatException("start facing must be horizontal");
        m.OnLoad = map["onLoad"]?.ToJsonString();

        foreach (var c in Arr(o, "cells"))
        {
            var (x, y, z) = Pos(c!["pos"]);
            m.Cells.Add(new Cell { X = x, Y = y, Z = z, OnEnter = c["onEnter"]?.ToJsonString(), OnExit = c["onExit"]?.ToJsonString() });
        }

        if (o["connectionTypes"] is JsonObject cts)
            foreach (var (type, def) in cts)
            {
                var states = def?["states"] as JsonObject ?? new JsonObject();
                foreach (var (state, sd) in states)
                    m.ConnStates.Add(new ConnState
                    {
                        Type = type, State = state, Kind = Str(def!, "kind") is { Length: > 0 } k ? k : "custom",
                        Passable = sd?["passable"]?.GetValue<bool>() ?? false,
                        BlocksSight = sd?["blocksSight"]?.GetValue<bool>() ?? true,
                        Transitions = (sd?["transitions"] as JsonArray)?.Select(t => t!.GetValue<string>()).ToArray() ?? Array.Empty<string>(),
                        StateCount = states.Count,
                    });
            }

        foreach (var e in Arr(o, "edges"))
        {
            var (x, y, z) = Pos(e!["from"]);
            byte dir = Grid.ParseDir(Str(e, "dir"));
            if (dir is not (Grid.East or Grid.South or Grid.Up)) throw new FormatException($"edge dir {Str(e, "dir")} is not canonical");
            var edge = new Edge
            {
                X = x, Y = y, Z = z, Dir = dir, Type = Str(e, "type"), State = Str(e, "state"),
                Id = e["id"]?.GetValue<string>(), OnUse = e["onUse"]?.ToJsonString(), OnBump = e["onBump"]?.ToJsonString(),
            };
            if (!m.ConnStates.Any(s => s.Type == edge.Type && s.State == edge.State))
                throw new FormatException($"edge {x},{y},{z}:{Grid.DirName(dir)} has unknown type/state {edge.Type}/{edge.State}");
            m.Edges.Add(edge);
        }

        foreach (var p in Arr(o, "props"))
        {
            var (x, y, z) = Pos(p!["cell"]);
            m.Props.Add(new Prop
            {
                Id = Str(p, "id"), Type = Str(p, "type"), State = Str(p, "state"), X = x, Y = y, Z = z,
                Side = Str(p, "side"), OnUse = p["onUse"]?.ToJsonString(),
                Params = (p["params"] as JsonObject)?.DeepClone() as JsonObject ?? new JsonObject(),
            });
        }

        if (o["events"] is JsonObject evs)
            foreach (var (id, ev) in evs)
                m.Events[id] = ev?.ToJsonString() ?? "{}";
        if (o["flags"] is JsonObject flags)
            foreach (var (name, def) in flags)
                m.Flags[name] = def?["initial"]?.DeepClone();
        if (o["customTypes"] is JsonObject custom)
            foreach (var (id, _) in custom)
                m.CustomTypes.Add(id);

        var cellSet = m.Cells.Select(c => (c.X, c.Y, c.Z)).ToHashSet();
        if (!cellSet.Contains((m.StartX, m.StartY, m.StartZ))) throw new FormatException("start cell is not an open cell");
        return m;
    }

    /// Everything in the map the server can't run, as sentences. Empty = importable.
    public List<string> Problems()
    {
        var out_ = new List<string>();
        void CheckRef(string? json, string where)
        {
            if (json is null) return;
            var node = JsonNode.Parse(json);
            if (node is JsonValue v && v.TryGetValue<string>(out var id))
            {
                if (!Events.ContainsKey(id)) out_.Add($"{where}: missing event '{id}'");
                return;
            }
            if (node is JsonObject ev) CheckEvent(ev, where);
        }
        void CheckEvent(JsonObject ev, string where)
        {
            foreach (var c in (ev["conditions"] as JsonArray) ?? new JsonArray())
                CheckCondition(c as JsonObject, where);
            foreach (var key in new[] { "actions", "else" })
                foreach (var a in (ev[key] as JsonArray) ?? new JsonArray())
                {
                    var t = a?["type"]?.GetValue<string>() ?? "";
                    if (!EventRunner.SupportedActions.Contains(t)) out_.Add($"{where}: unsupported action '{t}'");
                    else if (t == "custom")
                    {
                        var cid = a!["custom"]?.GetValue<string>() ?? "";
                        if (!EventRunner.SupportedCustomActions.Contains(cid)) out_.Add($"{where}: unsupported custom action '{cid}'");
                    }
                    else if (t == "runEvent" && a!["event"]?.GetValue<string>() is { } target && !Events.ContainsKey(target))
                        out_.Add($"{where}: runEvent to missing event '{target}'");
                }
        }
        void CheckCondition(JsonObject? c, string where)
        {
            var t = c?["type"]?.GetValue<string>() ?? "";
            if (!EventRunner.SupportedConditions.Contains(t)) { out_.Add($"{where}: unsupported condition '{t}'"); return; }
            if (t == "custom" && !EventRunner.SupportedCustomConditions.Contains(c!["custom"]?.GetValue<string>() ?? ""))
                out_.Add($"{where}: unsupported custom condition '{c!["custom"]}'");
            if (t is "any" or "not")
                foreach (var s in (c!["conditions"] as JsonArray) ?? new JsonArray()) CheckCondition(s as JsonObject, where);
        }

        foreach (var (id, json) in Events) CheckEvent((JsonNode.Parse(json) as JsonObject)!, $"event '{id}'");
        CheckRef(OnLoad, "map.onLoad");
        foreach (var c in Cells)
        {
            CheckRef(c.OnEnter, $"cell {c.X},{c.Y},{c.Z} onEnter");
            CheckRef(c.OnExit, $"cell {c.X},{c.Y},{c.Z} onExit");
        }
        foreach (var e in Edges)
        {
            CheckRef(e.OnUse, $"edge {e.X},{e.Y},{e.Z} onUse");
            CheckRef(e.OnBump, $"edge {e.X},{e.Y},{e.Z} onBump");
        }
        foreach (var p in Props)
        {
            CheckRef(p.OnUse, $"prop {p.Id} onUse");
            if (p.Type == "spawner")
            {
                var monster = p.Params["monster"]?.GetValue<string>() ?? "";
                if (Monsters.Find(monster) is null) out_.Add($"spawner {p.Id}: unknown monster '{monster}'");
            }
        }
        if (Props.Select(p => p.Id).Distinct().Count() != Props.Count) out_.Add("duplicate prop ids");
        return out_;
    }

    // --- JSON helpers --------------------------------------------------------

    static string Str(JsonNode o, string key) => o[key] is JsonValue v && v.TryGetValue<string>(out var s) ? s : "";

    static int Int(JsonNode o, string key) => o[key] is JsonValue v ? (int)v.GetValue<double>() : -1;

    static IEnumerable<JsonNode?> Arr(JsonObject o, string key) => (o[key] as JsonArray) ?? new JsonArray();

    public static (int x, int y, int z) Pos(JsonNode? p)
    {
        if (p is not JsonObject o) throw new FormatException("missing position");
        return ((int)o["x"]!.GetValue<double>(), (int)o["y"]!.GetValue<double>(), (int)o["z"]!.GetValue<double>());
    }
}
