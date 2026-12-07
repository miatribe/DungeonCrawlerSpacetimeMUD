using System.Text.Json.Nodes;

namespace DungeonRules;

/// What the interpreter needs from the world. The module implements it over tables;
/// tests implement it over a parsed map.
public interface IEventHost
{
    /// Event JSON for an id, or null.
    JsonObject? EventById(string id);

    /// Live state of the edge a target names ({kind: edge, id} or {kind: edgeAt, cell, dir}),
    /// or null if there is no such edge.
    string? EdgeState(JsonObject target);
    bool SetEdgeState(JsonObject target, string state);
    string? PropState(string propId);
    bool SetPropState(string propId, string state);

    /// Flag value (bool, long, double or string), or null when unset. The host decides scope:
    /// names starting "p." are per player.
    object? GetFlag(string name);
    void SetFlag(string name, object? value);

    bool IsFired(string key, bool perPlayer);
    void MarkFired(string key, bool perPlayer);

    /// The triggering player, if any (delayed events may outlive them).
    bool HasPlayer { get; }
    (int x, int y, int z) PlayerCell { get; }
    byte PlayerFacing { get; }
    bool HasCell(int x, int y, int z);
    void Teleport(int x, int y, int z, byte? facing);
    void Message(string text);
    void ScheduleEvent(string eventId, long delayMs);
    void SetSurface(int x, int y, int z, string side, string material);
    void CustomAction(string id, JsonObject args);
    bool CustomCondition(string id, JsonObject args);
    void Warn(string text);
}

/// DCMM event interpreter for shared maps. Semantics follow DCMM's reference runtime
/// (src/core/logic/runtime.ts) and the client's dcmm_events.gd, with shared-map scoping:
///  - flags named "p.*" are per player, all others per map (host);
///  - `once` and eventFired: named events whose id starts "p." and all inline events are
///    per player; other named events are per map;
///  - showMessage and teleport affect only the triggering player.
public sealed class EventRunner
{
    public const int MaxDepth = 32;

    public static readonly HashSet<string> SupportedActions = new()
    {
        "setFlag", "addFlag", "setPropState", "setConnectionState", "toggleConnectionState",
        "showMessage", "teleport", "runEvent", "setSurface", "custom",
    };
    public static readonly HashSet<string> SupportedConditions = new()
    {
        "state", "flag", "playerAt", "playerFacing", "eventFired", "any", "not", "custom",
    };
    /// spawnMonster {monster, at}, changeMap {map, cell?, facing?}, heal {amount?, cooldownSec?}.
    public static readonly HashSet<string> SupportedCustomActions = new() { "spawnMonster", "changeMap", "heal" };
    /// minLevel {level}, healReady {} (the player's heal cooldown is over).
    public static readonly HashSet<string> SupportedCustomConditions = new() { "minLevel", "healReady" };

    readonly IEventHost host;
    int depth;

    public EventRunner(IEventHost host) => this.host = host;

    public static bool OncePerPlayer(string? eventId) => eventId is null || eventId.StartsWith("p.");

    /// Runs an event reference: JSON text of an event id string or an inline event object.
    /// `sourceKey` identifies an inline event for `once` (e.g. "cell:1,2,0:onEnter").
    public void RunRef(string? refJson, string sourceKey)
    {
        if (refJson is null) return;
        var node = JsonNode.Parse(refJson);
        if (node is JsonValue v && v.TryGetValue<string>(out var id)) Run(id);
        else if (node is JsonObject ev) RunEvent(ev, null, sourceKey);
    }

    public void Run(string eventId)
    {
        var ev = host.EventById(eventId);
        if (ev is null) { host.Warn($"missing event '{eventId}'"); return; }
        RunEvent(ev, eventId, eventId);
    }

    void RunEvent(JsonObject ev, string? eventId, string onceKey)
    {
        bool perPlayer = OncePerPlayer(eventId);
        bool once = ev["once"]?.GetValue<bool>() ?? false;
        if (once && host.IsFired(onceKey, perPlayer)) return;
        if (depth > MaxDepth) { host.Warn("event chain too deep (runEvent loop?), stopped"); return; }
        depth++;
        try
        {
            bool ok = true;
            foreach (var c in (ev["conditions"] as JsonArray) ?? new JsonArray())
                if (!Check(c as JsonObject)) { ok = false; break; }
            // Named events count as fired once their conditions pass; inline ones only matter for once.
            if (ok && (once || eventId is not null) && !host.IsFired(onceKey, perPlayer))
                host.MarkFired(onceKey, perPlayer);
            foreach (var a in (ev[ok ? "actions" : "else"] as JsonArray) ?? new JsonArray())
                if (a is JsonObject action) Act(action);
        }
        finally { depth--; }
    }

    public bool Check(JsonObject? c)
    {
        if (c is null) return false;
        switch (S(c, "type"))
        {
            case "state":
            {
                var t = c["target"] as JsonObject;
                if (t is null) return false;
                string? state = S(t, "kind") == "prop" ? host.PropState(S(t, "id")) : host.EdgeState(t);
                return state is not null && state == S(c, "equals");
            }
            case "flag":
                return Compare(host.GetFlag(S(c, "name")), S(c, "op") is { Length: > 0 } op ? op : "==", Normalize(c["value"]));
            case "playerAt":
            {
                if (!host.HasPlayer) return false;
                var (x, y, z) = DcmmMapData.Pos(c["pos"]);
                if (host.PlayerCell != (x, y, z)) return false;
                return c["facing"] is null || Grid.DirName(host.PlayerFacing) == S(c, "facing");
            }
            case "playerFacing":
                return host.HasPlayer && Grid.DirName(host.PlayerFacing) == S(c, "facing");
            case "eventFired":
            {
                var id = S(c, "event");
                return host.IsFired(id, OncePerPlayer(id));
            }
            case "any":
                return ((c["conditions"] as JsonArray) ?? new JsonArray()).Any(s => Check(s as JsonObject));
            case "not":
                return !((c["conditions"] as JsonArray) ?? new JsonArray()).Any(s => Check(s as JsonObject));
            case "custom":
                return host.CustomCondition(S(c, "custom"), c["params"] as JsonObject ?? new JsonObject());
        }
        host.Warn($"unknown condition '{S(c, "type")}'");
        return false;
    }

    void Act(JsonObject a)
    {
        switch (S(a, "type"))
        {
            case "setConnectionState":
                if (!host.SetEdgeState((a["target"] as JsonObject)!, S(a, "state"))) host.Warn("setConnectionState: target not found");
                break;
            case "toggleConnectionState":
            {
                var target = (a["target"] as JsonObject)!;
                var states = (a["states"] as JsonArray)!.Select(s => s!.GetValue<string>()).ToArray();
                var cur = host.EdgeState(target);
                if (cur is null) { host.Warn("toggleConnectionState: target not found"); break; }
                host.SetEdgeState(target, cur == states[0] ? states[1] : states[0]);
                break;
            }
            case "setPropState":
            {
                var t = a["target"] as JsonObject;
                if (t is null || S(t, "kind") != "prop" || !host.SetPropState(S(t, "id"), S(a, "state")))
                    host.Warn("setPropState: target not found");
                break;
            }
            case "setFlag":
                host.SetFlag(S(a, "name"), Normalize(a["value"]));
                break;
            case "addFlag":
            {
                var cur = host.GetFlag(S(a, "name"));
                var amount = Normalize(a["amount"]);
                host.SetFlag(S(a, "name"), Add(cur is long or double ? cur : 0L, amount ?? 0L));
                break;
            }
            case "teleport":
            {
                var (x, y, z) = DcmmMapData.Pos(a["to"]);
                if (!host.HasCell(x, y, z)) { host.Warn("teleport: no cell there"); break; }
                if (!host.HasPlayer) break;
                byte? facing = a["facing"] is null ? null : Grid.ParseDir(S(a, "facing"));
                host.Teleport(x, y, z, facing);
                break;
            }
            case "showMessage":
                if (host.HasPlayer) host.Message(S(a, "text"));
                break;
            case "runEvent":
            {
                long delay = a["delayMs"] is JsonValue dv ? (long)dv.GetValue<double>() : 0;
                if (delay > 0) host.ScheduleEvent(S(a, "event"), delay);
                else Run(S(a, "event"));
                break;
            }
            case "setSurface":
            {
                var (x, y, z) = DcmmMapData.Pos(a["cell"]);
                host.SetSurface(x, y, z, S(a, "side"), S(a, "material"));
                break;
            }
            case "custom":
                host.CustomAction(S(a, "custom"), a["params"] as JsonObject ?? new JsonObject());
                break;
            default:
                host.Warn($"unsupported action '{S(a, "type")}'");
                break;
        }
    }

    // --- Values ----------------------------------------------------------------

    /// JSON value -> bool, long (whole numbers), double or string.
    public static object? Normalize(JsonNode? n)
    {
        if (n is not JsonValue v) return null;
        if (v.TryGetValue<bool>(out var b)) return b;
        if (v.TryGetValue<string>(out var s)) return s;
        // (object) casts matter: `cond ? (long)d : d` would be typed double and box a double.
        if (v.TryGetValue<double>(out var d)) return d == Math.Floor(d) && Math.Abs(d) < 9e15 ? (object)(long)d : (object)d;
        return null;
    }

    static object Add(object a, object b)
    {
        if (a is long la && b is long lb) return la + lb;
        return ToDouble(a) + ToDouble(b);
    }

    static double ToDouble(object o) => o switch { long l => l, double d => d, _ => 0 };

    static bool IsNum(object? o) => o is long or double;

    public static bool Compare(object? v, string op, object? value)
    {
        bool numeric = IsNum(v) && IsNum(value);
        bool equal = numeric ? ToDouble(v!) == ToDouble(value!) : v is not null && value is not null && v.GetType() == value.GetType() && v.Equals(value);
        return op switch
        {
            "==" => equal,
            "!=" => !equal,
            ">" => numeric && ToDouble(v!) > ToDouble(value!),
            "<" => numeric && ToDouble(v!) < ToDouble(value!),
            ">=" => numeric && ToDouble(v!) >= ToDouble(value!),
            "<=" => numeric && ToDouble(v!) <= ToDouble(value!),
            _ => false,
        };
    }

    /// Flag values are stored as text: "b:true", "i:5", "f:1.5", "s:text".
    public static string Encode(object? v) => v switch
    {
        null => "",
        bool b => b ? "b:true" : "b:false",
        long l => $"i:{l}",
        double d => $"f:{d.ToString(System.Globalization.CultureInfo.InvariantCulture)}",
        string s => $"s:{s}",
        _ => $"s:{v}",
    };

    public static object? Decode(string? s)
    {
        if (string.IsNullOrEmpty(s) || s.Length < 2) return null;
        var body = s[2..];
        return s[0] switch
        {
            'b' => body == "true",
            'i' => long.Parse(body),
            'f' => double.Parse(body, System.Globalization.CultureInfo.InvariantCulture),
            's' => body,
            _ => null,
        };
    }

    static string S(JsonNode o, string key) => o[key] is JsonValue v && v.TryGetValue<string>(out var s) ? s : "";
}
