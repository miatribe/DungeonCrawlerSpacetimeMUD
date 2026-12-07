using DungeonRules;
using SpacetimeDB;

// Lifecycle, the login gate, owner-only configuration and map import.
public static partial class Module
{
    public const string SpacetimeAuthIssuer = "https://auth.spacetimedb.com/oidc";
    static readonly TimeSpan EnemyTickStep = TimeSpan.FromMilliseconds(150);
    static readonly TimeSpan CleanupStep = TimeSpan.FromSeconds(5);

    static long NowMs(ReducerContext ctx) => ctx.Timestamp.MicrosecondsSinceUnixEpoch / 1000;

    [SpacetimeDB.Reducer(ReducerKind.Init)]
    public static void Init(ReducerContext ctx)
    {
        ctx.Db.Config.Insert(new Config
        {
            Id = 0, Owner = ctx.Sender, RequireAuth = true, AuthIssuer = SpacetimeAuthIssuer,
            AuthClientIds = "", HubMapKey = "hub",
        });
        EnsureSchedules(ctx);
        Log.Info($"Init: owner {ctx.Sender}");
    }

    static Config Cfg(ReducerContext ctx) => ctx.Db.Config.Id.Find(0) ?? throw new Exception("module not initialised");

    /// Idempotent: a publish onto an existing database doesn't re-run Init, so connects arm too.
    static void EnsureSchedules(ReducerContext ctx)
    {
        if (!ctx.Db.EnemyTick.Iter().Any())
            ctx.Db.EnemyTick.Insert(new EnemyTick { ScheduledAt = new ScheduleAt.Interval(EnemyTickStep) });
        if (!ctx.Db.CleanupTick.Iter().Any())
            ctx.Db.CleanupTick.Insert(new CleanupTick { ScheduledAt = new ScheduleAt.Interval(CleanupStep) });
    }

    static void RequireOwner(ReducerContext ctx)
    {
        if (ctx.Sender != Cfg(ctx).Owner) throw new Exception("owner only");
    }

    static void RequireInternal(ReducerContext ctx)
    {
        if (!ctx.SenderAuth.IsInternal) throw new Exception("scheduled reducer");
    }

    /// The login gate. SpacetimeDB checks a JWT's signature and derives Identity from (iss, sub)
    /// but checks neither issuer nor audience, so this does. The owner is always admitted (CLI).
    static string? AdmissionProblem(ReducerContext ctx)
    {
        var cfg = Cfg(ctx);
        if (ctx.Sender == cfg.Owner || !cfg.RequireAuth) return null;
        var jwt = ctx.SenderAuth.Jwt;
        if (jwt is null) return "no login token";
        if (jwt.Issuer != cfg.AuthIssuer) return $"issuer {jwt.Issuer} is not this game's";
        var ids = cfg.AuthClientIds.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (ids.Length == 0) return "server has no login client configured";
        if (!ids.Any(id => jwt.Audience.Contains(id))) return "token was not issued to this game";
        return null;
    }

    [SpacetimeDB.Reducer(ReducerKind.ClientConnected)]
    public static void ClientConnected(ReducerContext ctx)
    {
        EnsureSchedules(ctx);
        var problem = AdmissionProblem(ctx);
        if (problem is not null)
        {
            Log.Info($"refused {ctx.Sender}: {problem}");
            throw new Exception($"Unauthorized: {problem}");
        }
        if (ctx.Db.Player.Identity.Find(ctx.Sender) is { } p)
        {
            p.Online = true;
            ctx.Db.Player.Identity.Update(p);
        }
    }

    [SpacetimeDB.Reducer(ReducerKind.ClientDisconnected)]
    public static void ClientDisconnected(ReducerContext ctx)
    {
        if (ctx.Db.Player.Identity.Find(ctx.Sender) is { } p)
        {
            p.Online = false;
            ctx.Db.Player.Identity.Update(p);
        }
    }

    /// requireAuth=false lets anyone connect (local development only).
    [SpacetimeDB.Reducer]
    public static void AdminConfigureAuth(ReducerContext ctx, bool requireAuth, string clientIds)
    {
        RequireOwner(ctx);
        var cfg = Cfg(ctx);
        cfg.RequireAuth = requireAuth;
        cfg.AuthClientIds = clientIds;
        ctx.Db.Config.Id.Update(cfg);
        Log.Info($"auth: require={requireAuth} clients=[{clientIds}]");
    }

    [SpacetimeDB.Reducer]
    public static void AdminSetHub(ReducerContext ctx, string mapKey)
    {
        RequireOwner(ctx);
        var cfg = Cfg(ctx);
        cfg.HubMapKey = mapKey;
        ctx.Db.Config.Id.Update(cfg);
    }

    /// Loads (or reloads) a DCMM runtime export. tools/import_map.py calls this with the
    /// file text and its sha256. Live state on the map (doors, flags, enemies) is reset;
    /// players on it stay, moved to the start if their cell is gone.
    [SpacetimeDB.Reducer]
    public static void AdminLoadMap(ReducerContext ctx, string json, string contentHash)
    {
        RequireOwner(ctx);
        DcmmMapData data;
        try { data = DcmmMapData.Parse(json); }
        catch (FormatException e) { throw new Exception($"map rejected: {e.Message}"); }
        var problems = data.Problems();
        if (problems.Count > 0) throw new Exception("map rejected:\n  " + string.Join("\n  ", problems));

        var def = ctx.Db.MapDef.Key.Find(data.Id);
        if (def is null)
            def = ctx.Db.MapDef.Insert(new MapDef { Key = data.Id });
        uint mapId = def.Id;
        def.Name = data.Name;
        def.StartX = data.StartX;
        def.StartY = data.StartY;
        def.StartZ = data.StartZ;
        def.StartFacing = data.StartFacing;
        def.ContentHash = contentHash;
        def.Version += 1;
        ctx.Db.MapDef.Id.Update(def);

        ClearMap(ctx, mapId);

        foreach (var c in data.Cells)
            ctx.Db.MapCell.Insert(new MapCell
            {
                CellKey = Grid.CellKey(mapId, c.X, c.Y, c.Z), MapId = mapId,
                OnEnter = c.OnEnter ?? "", OnExit = c.OnExit ?? "",
            });
        foreach (var s in data.ConnStates)
            ctx.Db.ConnState.Insert(new ConnState
            {
                Key = $"{mapId}|{s.Type}|{s.State}", MapId = mapId, Kind = s.Kind, Passable = s.Passable,
                FirstTransition = s.Transitions.FirstOrDefault() ?? "",
            });
        foreach (var e in data.Edges)
        {
            bool dynamic = data.ConnStates.First(s => s.Type == e.Type).StateCount > 1;
            ulong key = Grid.EdgeKey(mapId, e.X, e.Y, e.Z, e.Dir);
            ctx.Db.MapEdge.Insert(new MapEdge
            {
                EdgeKey = key, MapId = mapId, X = e.X, Y = e.Y, Z = e.Z, Dir = e.Dir, EdgeId = e.Id ?? "",
                Type = e.Type, InitialState = e.State, Dynamic = dynamic, OnUse = e.OnUse ?? "", OnBump = e.OnBump ?? "",
            });
            if (dynamic)
                ctx.Db.EdgeState.Insert(new EdgeState
                {
                    EdgeKey = key, MapId = mapId, Key = Grid.EdgeKeyString(e.X, e.Y, e.Z, e.Dir), State = e.State,
                });
        }
        foreach (var p in data.Props)
        {
            if (p.Type == "spawner")
            {
                var m = Monsters.Find(p.Params["monster"]!.GetValue<string>())!;
                ctx.Db.SpawnPoint.Insert(new SpawnPoint
                {
                    MapId = mapId, X = p.X, Y = p.Y, Z = p.Z, Monster = m.Id,
                    Facing = (byte)ctx.Rng.Next(4),
                    RespawnSec = (uint)(p.Params["respawnSec"] is { } r ? r.GetValue<double>() : 30),
                    Aggro = p.Params["aggro"] is { } a ? (int)a.GetValue<double>() : m.DefaultAggro,
                    EnemyId = 0, RespawnAt = 0,
                });
                continue;
            }
            ctx.Db.MapProp.Insert(new MapProp
            {
                MapId = mapId, CellKey = Grid.CellKey(mapId, p.X, p.Y, p.Z), PropId = p.Id, Type = p.Type,
                Side = p.Side, OnUse = p.OnUse ?? "",
            });
            ctx.Db.PropState.Insert(new PropState { MapId = mapId, PropId = p.Id, State = p.State });
        }
        foreach (var (id, json_) in data.Events)
            ctx.Db.MapEvent.Insert(new MapEvent { Key = $"{mapId}|{id}", MapId = mapId, Json = json_ });
        foreach (var (name, initial) in data.Flags)
            ctx.Db.MapFlagDef.Insert(new MapFlagDef
            {
                Key = $"{mapId}|{name}", MapId = mapId, Initial = EventRunner.Encode(EventRunner.Normalize(initial)),
            });

        // Players still standing on this map: keep them if their cell survives.
        foreach (var pl in ctx.Db.Player.MapId.Filter(mapId).ToList())
        {
            if (HasCell(ctx, mapId, pl.X, pl.Y, pl.Z)) continue;
            pl.X = def.StartX; pl.Y = def.StartY; pl.Z = def.StartZ; pl.Facing = def.StartFacing;
            pl.LastMotion = Motion.Teleport;
            ctx.Db.Player.Identity.Update(pl);
        }

        if (data.OnLoad is not null)
            new EventRunner(new MapHost(ctx, mapId, null)).RunRef(data.OnLoad, "map:onLoad");
        Log.Info($"loaded map '{data.Id}' as {mapId} v{def.Version}: {data.Cells.Count} cells, {data.Edges.Count} edges, "
            + $"{data.Props.Count} props, {data.Events.Count} events");
    }

    /// Removes a loaded map and all its state. Players on it are moved to the hub's start.
    /// The hub itself can't be unloaded.
    [SpacetimeDB.Reducer]
    public static void AdminUnloadMap(ReducerContext ctx, string mapKey)
    {
        RequireOwner(ctx);
        var def = ctx.Db.MapDef.Key.Find(mapKey) ?? throw new Exception($"map '{mapKey}' isn't loaded");
        if (mapKey == Cfg(ctx).HubMapKey) throw new Exception("can't unload the hub; set another hub first");
        var hub = Hub(ctx);
        foreach (var pl in ctx.Db.Player.MapId.Filter(def.Id).ToList())
        {
            PlaceOnMap(ctx, pl, hub, null, null, Motion.Teleport);
            ctx.Db.Player.Identity.Update(pl);
            Tell(ctx, pl.Identity, $"{def.Name} was closed. You're back in town.", "info");
        }
        ClearMap(ctx, def.Id);
        ctx.Db.MapDef.Id.Delete(def.Id);
        Log.Info($"unloaded map '{mapKey}' ({def.Id})");
    }

    static void ClearMap(ReducerContext ctx, uint mapId)
    {
        foreach (var r in ctx.Db.MapCell.MapId.Filter(mapId).ToList()) ctx.Db.MapCell.CellKey.Delete(r.CellKey);
        foreach (var r in ctx.Db.MapEdge.MapId.Filter(mapId).ToList()) ctx.Db.MapEdge.EdgeKey.Delete(r.EdgeKey);
        foreach (var r in ctx.Db.EdgeState.MapId.Filter(mapId).ToList()) ctx.Db.EdgeState.EdgeKey.Delete(r.EdgeKey);
        foreach (var r in ctx.Db.ConnState.MapId.Filter(mapId).ToList()) ctx.Db.ConnState.Id.Delete(r.Id);
        foreach (var r in ctx.Db.MapProp.MapId.Filter(mapId).ToList()) ctx.Db.MapProp.Id.Delete(r.Id);
        foreach (var r in ctx.Db.PropState.MapId.Filter(mapId).ToList()) ctx.Db.PropState.Id.Delete(r.Id);
        foreach (var r in ctx.Db.MapEvent.MapId.Filter(mapId).ToList()) ctx.Db.MapEvent.Id.Delete(r.Id);
        foreach (var r in ctx.Db.MapFlagDef.MapId.Filter(mapId).ToList()) ctx.Db.MapFlagDef.Id.Delete(r.Id);
        foreach (var r in ctx.Db.MapFlag.MapId.Filter(mapId).ToList()) ctx.Db.MapFlag.Id.Delete(r.Id);
        foreach (var r in ctx.Db.Fired.MapId.Filter(mapId).ToList()) ctx.Db.Fired.Id.Delete(r.Id);
        foreach (var r in ctx.Db.SurfaceState.MapId.Filter(mapId).ToList()) ctx.Db.SurfaceState.Id.Delete(r.Id);
        foreach (var r in ctx.Db.SpawnPoint.MapId.Filter(mapId).ToList()) ctx.Db.SpawnPoint.Id.Delete(r.Id);
        foreach (var r in ctx.Db.Enemy.MapId.Filter(mapId).ToList()) ctx.Db.Enemy.Id.Delete(r.Id);
        foreach (var r in ctx.Db.CombatEvent.MapId.Filter(mapId).ToList()) ctx.Db.CombatEvent.Id.Delete(r.Id);
        // Pending runEvent delays would otherwise fire against the reloaded (or removed) map.
        foreach (var r in ctx.Db.DelayedEvent.Iter().Where(r => r.MapId == mapId).ToList())
            ctx.Db.DelayedEvent.ScheduledId.Delete(r.ScheduledId);
    }
}
