using System.Text.Json.Nodes;
using DungeonRules;
using SpacetimeDB;

// Map geometry over the imported tables, and the event host that runs DCMM logic on them.
// Mirrors client/scripts/dcmm/dcmm_map.gd: no edge = wall; an edge is passable when its type's
// current state is; the far cell must exist.
public static partial class Module
{
    static bool HasCell(ReducerContext ctx, uint mapId, int x, int y, int z)
        => ctx.Db.MapCell.CellKey.Find(Grid.CellKey(mapId, x, y, z)) is not null;

    static MapEdge? EdgeOn(ReducerContext ctx, uint mapId, int x, int y, int z, byte dir)
        => ctx.Db.MapEdge.EdgeKey.Find(Grid.EdgeKey(mapId, x, y, z, dir));

    static string StateOf(ReducerContext ctx, MapEdge e)
        => e.Dynamic ? ctx.Db.EdgeState.EdgeKey.Find(e.EdgeKey)?.State ?? e.InitialState : e.InitialState;

    static ConnState? Conn(ReducerContext ctx, MapEdge e)
        => ctx.Db.ConnState.Key.Find($"{e.MapId}|{e.Type}|{StateOf(ctx, e)}");

    static bool Passable(ReducerContext ctx, MapEdge e) => Conn(ctx, e)?.Passable ?? false;

    static string KindOf(ReducerContext ctx, MapEdge e) => Conn(ctx, e)?.Kind ?? "custom";

    static bool CanMove(ReducerContext ctx, uint mapId, int x, int y, int z, byte dir)
    {
        var e = EdgeOn(ctx, mapId, x, y, z, dir);
        if (e is null || !Passable(ctx, e)) return false;
        var (dx, dy, dz) = Grid.Delta(dir);
        return HasCell(ctx, mapId, x + dx, y + dy, z + dz);
    }

    static bool FallsFrom(ReducerContext ctx, uint mapId, int x, int y, int z)
    {
        var e = EdgeOn(ctx, mapId, x, y, z, Grid.Down);
        return e is not null && Passable(ctx, e) && KindOf(ctx, e) != "ladder" && HasCell(ctx, mapId, x, y, z - 1);
    }

    static bool LadderOn(ReducerContext ctx, uint mapId, int x, int y, int z, byte dir)
    {
        var e = EdgeOn(ctx, mapId, x, y, z, dir);
        return e is not null && KindOf(ctx, e) == "ladder" && Passable(ctx, e) && HasCell(ctx, mapId, x, y, z + (dir == Grid.Up ? 1 : -1));
    }

    static Enemy? EnemyAt(ReducerContext ctx, uint mapId, int x, int y, int z)
    {
        foreach (var e in ctx.Db.Enemy.MapId.Filter(mapId))
            if (e.X == x && e.Y == y && e.Z == z) return e;
        return null;
    }

    static bool PlayerAt(ReducerContext ctx, uint mapId, int x, int y, int z)
    {
        foreach (var p in ctx.Db.Player.MapId.Filter(mapId))
            if (p.Online && p.Hp > 0 && p.X == x && p.Y == y && p.Z == z) return true;
        return false;
    }

    static void SetEdge(ReducerContext ctx, MapEdge e, string state)
    {
        if (ctx.Db.ConnState.Key.Find($"{e.MapId}|{e.Type}|{state}") is null)
            throw new Exception($"edge type {e.Type} has no state '{state}'");
        var row = ctx.Db.EdgeState.EdgeKey.Find(e.EdgeKey);
        if (row is null)
        {
            // Only dynamic edges have rows; a static edge has one state, so this can't change it.
            return;
        }
        if (row.State == state) return;
        row.State = state;
        ctx.Db.EdgeState.EdgeKey.Update(row);
    }

    static void Tell(ReducerContext ctx, Identity who, string text, string kind = "message")
        => ctx.Db.PlayerMessage.Insert(new PlayerMessage { Owner = who, Text = text, Kind = kind, SentAt = NowMs(ctx) });

    /// Moves a player onto a map's start (or a given cell), e.g. after the tutorial, on death
    /// or through a changeMap portal.
    static void PlaceOnMap(ReducerContext ctx, Player p, MapDef def, (int x, int y, int z)? cell, byte? facing, byte motion)
    {
        p.MapId = def.Id;
        (p.X, p.Y, p.Z) = cell ?? (def.StartX, def.StartY, def.StartZ);
        p.Facing = facing ?? def.StartFacing;
        p.LastMotion = motion;
        long now = NowMs(ctx);
        p.MoveStartedAt = now;
        p.NextActionAt = Math.Max(now, p.NextActionAt);
    }

    /// IEventHost over the tables, for one map and optionally the player who triggered the
    /// event. Player changes are made on the passed Player object; the caller saves it.
    sealed class MapHost : IEventHost
    {
        readonly ReducerContext ctx;
        readonly uint mapId;
        public readonly Player? Player;
        /// Set when an action moved the player off this map; the caller stops processing.
        public bool LeftMap;
        public bool Teleported;

        public MapHost(ReducerContext ctx, uint mapId, Player? player)
        {
            this.ctx = ctx;
            this.mapId = mapId;
            Player = player;
        }

        public JsonObject? EventById(string id)
            => ctx.Db.MapEvent.Key.Find($"{mapId}|{id}") is { } ev ? JsonNode.Parse(ev.Json) as JsonObject : null;

        MapEdge? Resolve(JsonObject t)
        {
            switch (t["kind"]?.GetValue<string>())
            {
                case "edge":
                    var id = t["id"]?.GetValue<string>() ?? "";
                    foreach (var e in ctx.Db.MapEdge.MapId.Filter(mapId))
                        if (e.EdgeId == id) return e;
                    return null;
                case "edgeAt":
                    var (x, y, z) = DcmmMapData.Pos(t["cell"]);
                    return EdgeOn(ctx, mapId, x, y, z, Grid.ParseDir(t["dir"]!.GetValue<string>()));
            }
            return null;
        }

        public string? EdgeState(JsonObject target) => Resolve(target) is { } e ? StateOf(ctx, e) : null;

        public bool SetEdgeState(JsonObject target, string state)
        {
            var e = Resolve(target);
            if (e is null) return false;
            SetEdge(ctx, e, state);
            return true;
        }

        PropState? PropRow(string propId)
        {
            foreach (var p in ctx.Db.PropState.MapId.Filter(mapId))
                if (p.PropId == propId) return p;
            return null;
        }

        public string? PropState(string propId) => PropRow(propId)?.State;

        public bool SetPropState(string propId, string state)
        {
            var row = PropRow(propId);
            if (row is null) return false;
            if (row.State != state)
            {
                row.State = state;
                ctx.Db.PropState.Id.Update(row);
            }
            return true;
        }

        static bool PlayerScoped(string name) => name.StartsWith("p.");

        string Initial(string name) => ctx.Db.MapFlagDef.Key.Find($"{mapId}|{name}")?.Initial ?? "";

        public object? GetFlag(string name)
        {
            if (PlayerScoped(name))
            {
                if (Player is null) return null;
                var row = ctx.Db.PlayerFlag.Key.Find($"{Player.Identity}|{name}");
                return EventRunner.Decode(row?.Value ?? Initial(name));
            }
            return EventRunner.Decode(ctx.Db.MapFlag.Key.Find($"{mapId}|{name}")?.Value ?? Initial(name));
        }

        public void SetFlag(string name, object? value)
        {
            var encoded = EventRunner.Encode(value);
            if (PlayerScoped(name))
            {
                if (Player is null) { Warn($"flag {name}: no player"); return; }
                var key = $"{Player.Identity}|{name}";
                if (ctx.Db.PlayerFlag.Key.Find(key) is { } row) { row.Value = encoded; ctx.Db.PlayerFlag.Id.Update(row); }
                else ctx.Db.PlayerFlag.Insert(new PlayerFlag { Key = key, Owner = Player.Identity, Value = encoded });
                return;
            }
            var mkey = $"{mapId}|{name}";
            if (ctx.Db.MapFlag.Key.Find(mkey) is { } mrow) { mrow.Value = encoded; ctx.Db.MapFlag.Id.Update(mrow); }
            else ctx.Db.MapFlag.Insert(new MapFlag { Key = mkey, MapId = mapId, Value = encoded });
        }

        string? FiredKey(string key, bool perPlayer)
            => perPlayer ? (Player is null ? null : $"{mapId}|{Player.Identity}|{key}") : $"{mapId}|map|{key}";

        public bool IsFired(string key, bool perPlayer)
            => FiredKey(key, perPlayer) is { } k && ctx.Db.Fired.Key.Find(k) is not null;

        public void MarkFired(string key, bool perPlayer)
        {
            if (FiredKey(key, perPlayer) is { } k && ctx.Db.Fired.Key.Find(k) is null)
                ctx.Db.Fired.Insert(new Fired { Key = k, MapId = mapId });
        }

        public bool HasPlayer => Player is not null && !LeftMap;
        public (int x, int y, int z) PlayerCell => Player is null ? (0, 0, 0) : (Player.X, Player.Y, Player.Z);
        public byte PlayerFacing => Player?.Facing ?? 0;

        public bool HasCell(int x, int y, int z) => Module.HasCell(ctx, mapId, x, y, z);

        public void Teleport(int x, int y, int z, byte? facing)
        {
            if (Player is null) return;
            (Player.X, Player.Y, Player.Z) = (x, y, z);
            if (facing is { } f) Player.Facing = f;
            Player.LastMotion = Motion.Teleport;
            Teleported = true;
        }

        public void Message(string text)
        {
            if (Player is not null) Tell(ctx, Player.Identity, text);
        }

        public void ScheduleEvent(string eventId, long delayMs)
            => ctx.Db.DelayedEvent.Insert(new DelayedEvent
            {
                ScheduledAt = new ScheduleAt.Time(ctx.Timestamp + TimeSpan.FromMilliseconds(delayMs)),
                MapId = mapId, EventId = eventId, HasPlayer = Player is not null,
                Player = Player?.Identity ?? default,
            });

        public void SetSurface(int x, int y, int z, string side, string material)
        {
            var key = $"{mapId}|{x},{y},{z}|{side}";
            if (ctx.Db.SurfaceState.Key.Find(key) is { } row) { row.Material = material; ctx.Db.SurfaceState.Id.Update(row); }
            else ctx.Db.SurfaceState.Insert(new SurfaceState { Key = key, MapId = mapId, X = x, Y = y, Z = z, Side = side, Material = material });
        }

        public void CustomAction(string id, JsonObject args)
        {
            switch (id)
            {
                case "spawnMonster":
                {
                    var m = Monsters.Find(args["monster"]?.GetValue<string>() ?? "");
                    if (m is null) { Warn("spawnMonster: unknown monster"); return; }
                    var (x, y, z) = DcmmMapData.Pos(args["at"]);
                    if (!HasCell(x, y, z) || EnemyAt(ctx, mapId, x, y, z) is not null) return;
                    SpawnEnemy(ctx, mapId, m, x, y, z, (byte)ctx.Rng.Next(4), m.DefaultAggro, 0);
                    return;
                }
                case "changeMap":
                {
                    if (Player is null) return;
                    var key = args["map"]?.GetValue<string>() ?? "";
                    var def = ctx.Db.MapDef.Key.Find(key);
                    if (def is null) { Message($"The way to '{key}' is sealed."); Warn($"changeMap: no map '{key}'"); return; }
                    (int, int, int)? cell = args["cell"] is JsonObject c ? DcmmMapData.Pos(c) : null;
                    if (cell is { } cc && !Module.HasCell(ctx, def.Id, cc.Item1, cc.Item2, cc.Item3)) cell = null;
                    byte? facing = args["facing"]?.GetValue<string>() is { } f ? Grid.ParseDir(f) : null;
                    PlaceOnMap(ctx, Player, def, cell, facing, Motion.MapChange);
                    LeftMap = def.Id != mapId;
                    Teleported = true;
                    return;
                }
                case "heal":
                {
                    // params: amount (default full), cooldownSec (default HealCooldownSec; 0 = none).
                    // The cooldown is per player and shared by every heal with one, so
                    // alternating sources doesn't help. Pair with the healReady condition so
                    // the map can say something better than this fallback.
                    if (Player is null) return;
                    long cooldownMs = (long)((args["cooldownSec"] is JsonValue cd ? cd.GetValue<double>() : HealCooldownSec) * 1000);
                    long now = NowMs(ctx);
                    if (cooldownMs > 0)
                    {
                        long wait = HealReadyAt(ctx, Player.Identity) - now;
                        if (wait > 0) { Message($"Nothing happens. ({(wait + 999) / 1000}s)"); return; }
                        SetCooldown(ctx, Player.Identity, "heal", now + cooldownMs);
                    }
                    int amount = args["amount"] is JsonValue v ? (int)v.GetValue<double>() : Player.MaxHp;
                    Player.Hp = Math.Min(Player.MaxHp, Player.Hp + amount);
                    return;
                }
            }
            Warn($"unknown custom action '{id}'");
        }

        public bool CustomCondition(string id, JsonObject args) => id switch
        {
            "minLevel" => Player is not null && Player.Level >= (uint)(args["level"]?.GetValue<double>() ?? 1),
            "healReady" => Player is not null && HealReadyAt(ctx, Player.Identity) <= NowMs(ctx),
            _ => false,
        };

        public void Warn(string text) => Log.Warn($"map {mapId}: {text}");
    }

    /// Default cooldown of the heal custom action.
    const double HealCooldownSec = 60;

    static long HealReadyAt(ReducerContext ctx, Identity who)
        => ctx.Db.Cooldown.Key.Find($"{who}|heal")?.ReadyAt ?? 0;

    static void SetCooldown(ReducerContext ctx, Identity who, string what, long readyAt)
    {
        var key = $"{who}|{what}";
        if (ctx.Db.Cooldown.Key.Find(key) is { } row) { row.ReadyAt = readyAt; ctx.Db.Cooldown.Key.Update(row); }
        else ctx.Db.Cooldown.Insert(new Cooldown { Key = key, Owner = who, ReadyAt = readyAt });
    }

    static Enemy SpawnEnemy(ReducerContext ctx, uint mapId, MonsterStats m, int x, int y, int z, byte facing, int aggro, ulong spawnId)
    {
        long now = NowMs(ctx);
        return ctx.Db.Enemy.Insert(new Enemy
        {
            MapId = mapId, TypeId = m.Id, Name = m.Name, X = x, Y = y, Z = z, Facing = facing,
            LastMotion = Motion.Spawn, Hp = m.MaxHp, MaxHp = m.MaxHp, MoveStartedAt = now,
            NextActionAt = now + 800, State = EnemyAi.Idle, Aggro = aggro, SpawnId = spawnId,
        });
    }

    [SpacetimeDB.Reducer]
    public static void RunDelayedEvent(ReducerContext ctx, DelayedEvent ev)
    {
        RequireInternal(ctx);
        Player? p = null;
        if (ev.HasPlayer && ctx.Db.Player.Identity.Find(ev.Player) is { } row && row.MapId == ev.MapId && row.Hp > 0 && row.Online)
            p = row;
        var host = new MapHost(ctx, ev.MapId, p);
        new EventRunner(host).Run(ev.EventId);
        if (p is not null)
        {
            if (host.Teleported) p.MoveStartedAt = NowMs(ctx);
            ctx.Db.Player.Identity.Update(p);
        }
    }
}
