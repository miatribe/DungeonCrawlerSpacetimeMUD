using DungeonRules;
using SpacetimeDB;

// Player actions on shared maps: move, turn, use, attack. Each is gated by NextActionAt and
// mirrors client/scripts/world/local_world.gd (DCMM's movement and use rules). Requests that
// arrive too early are refused with an error the client ignores; blocked moves are accepted
// as bumps (they cost a short cooldown and may run onBump).
public static partial class Module
{
    /// A player on a shared map, alive, whose action slot is open.
    static Player ActingPlayer(ReducerContext ctx, long now)
    {
        var p = RequirePlayer(ctx);
        if (p.MapId == 0) throw new Exception("not on a shared map");
        if (p.Hp <= 0) throw new Exception("dead");
        if (!MoveRules.ServerCanAct(now, p.NextActionAt)) throw new Exception("busy");
        return p;
    }

    /// `dir`: absolute horizontal direction 0-3 (north, east, south, west).
    [SpacetimeDB.Reducer]
    public static void RequestMove(ReducerContext ctx, byte dir)
    {
        if (dir > Grid.West) throw new Exception("bad direction");
        long now = NowMs(ctx);
        var p = ActingPlayer(ctx, now);
        var host = new MapHost(ctx, p.MapId, p);
        var runner = new EventRunner(host);
        uint mapId = p.MapId;

        var e = EdgeOn(ctx, mapId, p.X, p.Y, p.Z, dir);
        if (e is null)
        {
            if (dir == p.Facing && LadderOn(ctx, mapId, p.X, p.Y, p.Z, Grid.Up))
                Relocate(ctx, p, host, runner, p.X, p.Y, p.Z + 1, now, MoveRules.ClimbMs, Motion.Climb);
            else if (dir == Grid.Opposite(p.Facing) && LadderOn(ctx, mapId, p.X, p.Y, p.Z, Grid.Down))
                Relocate(ctx, p, host, runner, p.X, p.Y, p.Z - 1, now, MoveRules.ClimbMs, Motion.Climb);
            else
                Bump(p, now);
        }
        else if (!Passable(ctx, e))
        {
            Bump(p, now);
            if (e.OnBump != "") runner.RunRef(e.OnBump, $"edge:{e.EdgeKey}:onBump");
        }
        else
        {
            var (dx, dy, _) = Grid.Delta(dir);
            int tx = p.X + dx, ty = p.Y + dy;
            if (!HasCell(ctx, mapId, tx, ty, p.Z) || EnemyAt(ctx, mapId, tx, ty, p.Z) is not null)
                Bump(p, now);
            else
            {
                Relocate(ctx, p, host, runner, tx, ty, p.Z, now, MoveRules.StepMs, Motion.Step);
                ApplyFalls(ctx, p, host, runner, now);
            }
        }
        ctx.Db.Player.Identity.Update(p);
    }

    static void Bump(Player p, long now)
    {
        p.MoveStartedAt = Math.Max(now, p.NextActionAt);
        p.NextActionAt = MoveRules.NextActionAfter(now, p.NextActionAt, MoveRules.BumpMs);
        p.LastMotion = Motion.Bump;
    }

    /// Moves a player one cell (step, fall or climb) with exit/enter triggers. Events may move
    /// the player again (teleport, changeMap); those don't run onEnter (DCMM's rule).
    static void Relocate(ReducerContext ctx, Player p, MapHost host, EventRunner runner, int x, int y, int z, long now, long duration, byte motion)
    {
        uint mapId = p.MapId;
        var from = ctx.Db.MapCell.CellKey.Find(Grid.CellKey(mapId, p.X, p.Y, p.Z));
        if (from is not null && from.OnExit != "")
            runner.RunRef(from.OnExit, $"cell:{p.X},{p.Y},{p.Z}:onExit");
        if (host.LeftMap || host.Teleported) return;
        (p.X, p.Y, p.Z) = (x, y, z);
        p.MoveStartedAt = Math.Max(now, p.NextActionAt);
        p.NextActionAt = MoveRules.NextActionAfter(now, p.NextActionAt, duration);
        p.LastMotion = motion;
        var to = ctx.Db.MapCell.CellKey.Find(Grid.CellKey(mapId, x, y, z));
        if (to is not null && to.OnEnter != "")
            runner.RunRef(to.OnEnter, $"cell:{x},{y},{z}:onEnter");
    }

    static void ApplyFalls(ReducerContext ctx, Player p, MapHost host, EventRunner runner, long now)
    {
        int fell = 0;
        while (!host.LeftMap && !host.Teleported && fell < 64 && FallsFrom(ctx, p.MapId, p.X, p.Y, p.Z))
        {
            Relocate(ctx, p, host, runner, p.X, p.Y, p.Z - 1, now, MoveRules.FallMs, Motion.Fall);
            fell++;
        }
    }

    /// `delta`: +1 turn right, -1 turn left.
    [SpacetimeDB.Reducer]
    public static void Turn(ReducerContext ctx, sbyte delta)
    {
        if (delta is not (1 or -1)) throw new Exception("bad turn");
        long now = NowMs(ctx);
        var p = ActingPlayer(ctx, now);
        p.Facing = Grid.Turn(p.Facing, delta);
        p.MoveStartedAt = Math.Max(now, p.NextActionAt);
        p.NextActionAt = MoveRules.NextActionAfter(now, p.NextActionAt, MoveRules.TurnMs);
        p.LastMotion = Motion.Turn;
        ctx.Db.Player.Identity.Update(p);
    }

    /// Use whatever the player faces, in DCMM's order: a usable prop on the faced wall or the
    /// floor here, the faced edge's onUse, its first transition, a usable prop beyond an
    /// opening, then a ladder.
    [SpacetimeDB.Reducer]
    public static void Use(ReducerContext ctx)
    {
        long now = NowMs(ctx);
        var p = ActingPlayer(ctx, now);
        var host = new MapHost(ctx, p.MapId, p);
        var runner = new EventRunner(host);
        long before = p.NextActionAt;
        UseFacing(ctx, p, host, runner, now);
        if (p.NextActionAt == before)
        {
            p.MoveStartedAt = Math.Max(now, p.NextActionAt);
            p.NextActionAt = MoveRules.NextActionAfter(now, p.NextActionAt, MoveRules.UseMs);
            if (!host.Teleported) p.LastMotion = Motion.Use;
        }
        ctx.Db.Player.Identity.Update(p);
    }

    static MapProp? UsableProp(ReducerContext ctx, uint mapId, int x, int y, int z, string side)
    {
        foreach (var pr in ctx.Db.MapProp.CellKey.Filter(Grid.CellKey(mapId, x, y, z)))
            if (pr.OnUse != "" && pr.Side == side) return pr;
        return null;
    }

    static void UseFacing(ReducerContext ctx, Player p, MapHost host, EventRunner runner, long now)
    {
        uint mapId = p.MapId;
        string facing = Grid.DirName(p.Facing);
        var prop = UsableProp(ctx, mapId, p.X, p.Y, p.Z, facing) ?? UsableProp(ctx, mapId, p.X, p.Y, p.Z, "");
        if (prop is not null) { runner.RunRef(prop.OnUse, $"prop:{prop.PropId}:onUse"); return; }

        var e = EdgeOn(ctx, mapId, p.X, p.Y, p.Z, p.Facing);
        if (e is not null)
        {
            if (e.OnUse != "") { runner.RunRef(e.OnUse, $"edge:{e.EdgeKey}:onUse"); return; }
            var conn = Conn(ctx, e);
            if (conn is not null && conn.Kind != "opening")
            {
                // No transition = locked or moved only by events; the client explains locally.
                if (conn.FirstTransition != "") SetEdge(ctx, e, conn.FirstTransition);
                return;
            }
            if (conn is not null && conn.Passable)
            {
                var (dx, dy, _) = Grid.Delta(p.Facing);
                string back = Grid.DirName(Grid.Opposite(p.Facing));
                var across = UsableProp(ctx, mapId, p.X + dx, p.Y + dy, p.Z, back) ?? UsableProp(ctx, mapId, p.X + dx, p.Y + dy, p.Z, "");
                if (across is not null) { runner.RunRef(across.OnUse, $"prop:{across.PropId}:onUse"); return; }
            }
        }
        if (LadderOn(ctx, mapId, p.X, p.Y, p.Z, Grid.Up))
            Relocate(ctx, p, host, runner, p.X, p.Y, p.Z + 1, now, MoveRules.ClimbMs, Motion.Climb);
        else if (LadderOn(ctx, mapId, p.X, p.Y, p.Z, Grid.Down))
            Relocate(ctx, p, host, runner, p.X, p.Y, p.Z - 1, now, MoveRules.ClimbMs, Motion.Climb);
    }

    /// Attack the tile in front. Hits an enemy there if the way between is open; otherwise
    /// a swing at nothing (still costs the cooldown).
    [SpacetimeDB.Reducer]
    public static void Attack(ReducerContext ctx)
    {
        long now = NowMs(ctx);
        var p = ActingPlayer(ctx, now);
        p.MoveStartedAt = Math.Max(now, p.NextActionAt);
        p.NextActionAt = MoveRules.NextActionAfter(now, p.NextActionAt, MoveRules.AttackMs);
        p.LastMotion = Motion.Attack;
        if (CanMoveIgnoringOccupants(ctx, p.MapId, p.X, p.Y, p.Z, p.Facing))
        {
            var (dx, dy, _) = Grid.Delta(p.Facing);
            if (EnemyAt(ctx, p.MapId, p.X + dx, p.Y + dy, p.Z) is { } enemy)
            {
                var (min, max) = Progression.PlayerDamage(p.Level);
                int dmg = ctx.Rng.Next(min, max + 1);
                enemy.Hp -= dmg;
                bool killed = enemy.Hp <= 0;
                ctx.Db.CombatEvent.Insert(new CombatEvent
                {
                    MapId = p.MapId, AttackerName = p.Name, TargetName = enemy.Name, TargetEnemyId = enemy.Id,
                    Damage = dmg, Killed = killed, At = now,
                });
                if (killed)
                {
                    KillEnemy(ctx, enemy, now);
                    var stats = Monsters.Find(enemy.TypeId);
                    ulong xp = stats is null ? 1 : Progression.KillXp(stats, p.Level);
                    p.Kills++;
                    Tell(ctx, p.Identity, $"You slay the {enemy.Name}. (+{xp} XP)", "combat");
                    GrantXp(ctx, p, xp);
                }
                else
                {
                    // Being hit makes it notice you.
                    enemy.State = EnemyAi.Chase;
                    enemy.Aggro = Math.Max(enemy.Aggro, Grid.Manhattan(enemy.X, enemy.Y, p.X, p.Y) + 3);
                    ctx.Db.Enemy.Id.Update(enemy);
                }
            }
        }
        ctx.Db.Player.Identity.Update(p);
    }

    /// Is the side open (edge passable, far cell exists), regardless of who stands there.
    static bool CanMoveIgnoringOccupants(ReducerContext ctx, uint mapId, int x, int y, int z, byte dir)
        => CanMove(ctx, mapId, x, y, z, dir);

    static void KillEnemy(ReducerContext ctx, Enemy enemy, long now)
    {
        ctx.Db.Enemy.Id.Delete(enemy.Id);
        if (enemy.SpawnId != 0 && ctx.Db.SpawnPoint.Id.Find(enemy.SpawnId) is { } sp)
        {
            sp.EnemyId = 0;
            sp.RespawnAt = now + sp.RespawnSec * 1000L;
            ctx.Db.SpawnPoint.Id.Update(sp);
        }
    }
}
