using DungeonRules;
using SpacetimeDB;

// Enemy AI, spawning, enemy attacks and player death; plus periodic cleanup.
// Enemies follow the same timing rule as players: one action per NextActionAt slot.
public static partial class Module
{
    [SpacetimeDB.Reducer]
    public static void RunEnemyTick(ReducerContext ctx, EnemyTick _tick)
    {
        RequireInternal(ctx);
        long now = NowMs(ctx);
        // Only maps with someone online on them are simulated.
        var activeMaps = new Dictionary<uint, List<Player>>();
        foreach (var p in ctx.Db.Player.Iter())
        {
            if (!p.Online || p.MapId == 0) continue;
            if (!activeMaps.TryGetValue(p.MapId, out var list)) activeMaps[p.MapId] = list = new List<Player>();
            if (p.Hp > 0) list.Add(p);
        }
        foreach (var (mapId, players) in activeMaps)
        {
            RespawnEnemies(ctx, mapId, players, now);
            foreach (var enemy in ctx.Db.Enemy.MapId.Filter(mapId).ToList())
                if (now >= enemy.NextActionAt) EnemyAct(ctx, enemy, players, now);
        }
    }

    static void RespawnEnemies(ReducerContext ctx, uint mapId, List<Player> players, long now)
    {
        foreach (var sp in ctx.Db.SpawnPoint.MapId.Filter(mapId).ToList())
        {
            if (sp.EnemyId != 0 || now < sp.RespawnAt) continue;
            if (players.Any(p => p.X == sp.X && p.Y == sp.Y && p.Z == sp.Z)) continue;
            if (EnemyAt(ctx, mapId, sp.X, sp.Y, sp.Z) is not null) continue;
            var m = Monsters.Find(sp.Monster);
            if (m is null) continue;
            var e = SpawnEnemy(ctx, mapId, m, sp.X, sp.Y, sp.Z, sp.Facing, sp.Aggro, sp.Id);
            sp.EnemyId = e.Id;
            ctx.Db.SpawnPoint.Id.Update(sp);
        }
    }

    static void EnemyAct(ReducerContext ctx, Enemy enemy, List<Player> players, long now)
    {
        var stats = Monsters.Find(enemy.TypeId) ?? Monsters.All[0];
        uint mapId = enemy.MapId;
        bool Occupied(int x, int y, int z)
            => EnemyAt(ctx, mapId, x, y, z) is not null || players.Any(p => p.MapId == mapId && p.X == x && p.Y == y && p.Z == z);
        bool CanStep(int x, int y, int z, byte d)
        {
            if (!CanMove(ctx, mapId, x, y, z, d)) return false;
            var (dx, dy, _) = Grid.Delta(d);
            return !FallsFrom(ctx, mapId, x + dx, y + dy, z) && !Occupied(x + dx, y + dy, z);
        }
        bool Open(int x, int y, int z, byte d) => CanMove(ctx, mapId, x, y, z, d);

        var targets = players.Where(p => p.MapId == mapId && p.Hp > 0).Select(p => new EnemyAi.Target(0, p.X, p.Y, p.Z)).ToList();
        // Spawner enemies are leashed to their spawner; ones from spawnMonster events roam free.
        var spawn = enemy.SpawnId != 0 ? ctx.Db.SpawnPoint.Id.Find(enemy.SpawnId) : null;
        EnemyAi.Home? home = spawn is null ? null : new(spawn.X, spawn.Y, spawn.Z, EnemyAi.LeashFor(spawn.Aggro));
        var decision = EnemyAi.Decide(enemy.X, enemy.Y, enemy.Z, enemy.Facing, enemy.Aggro, targets, CanStep, Open, ctx.Rng,
            home, enemy.State);
        if (decision.NewState == EnemyAi.Return && enemy.State != EnemyAi.Return && spawn is not null)
        {
            // Giving up the chase: heal up and forget the provocation, so it can't be kited
            // to the edge of its leash and whittled down.
            enemy.Hp = enemy.MaxHp;
            enemy.Aggro = spawn.Aggro;
        }
        enemy.State = decision.NewState;
        enemy.MoveStartedAt = now;
        switch (decision.Kind)
        {
            case EnemyAi.Kind.Wait:
                // Idle enemies check again soon; hunting ones re-plan quickly.
                enemy.NextActionAt = now + (decision.NewState == EnemyAi.Idle ? ctx.Rng.Next(500, 1400) : 300);
                break;
            case EnemyAi.Kind.Turn:
                enemy.Facing = decision.Dir;
                enemy.LastMotion = Motion.Turn;
                enemy.NextActionAt = now + 200;
                break;
            case EnemyAi.Kind.Step:
            {
                var (dx, dy, _) = Grid.Delta(decision.Dir);
                enemy.X += dx;
                enemy.Y += dy;
                enemy.Facing = decision.Dir;
                enemy.LastMotion = Motion.Step;
                enemy.NextActionAt = now + stats.StepMs;
                break;
            }
            case EnemyAi.Kind.Reset:
            {
                if (spawn is null || Occupied(spawn.X, spawn.Y, spawn.Z))
                {
                    enemy.State = EnemyAi.Return;   // try again next think
                    enemy.NextActionAt = now + 500;
                    break;
                }
                (enemy.X, enemy.Y, enemy.Z) = (spawn.X, spawn.Y, spawn.Z);
                enemy.Hp = enemy.MaxHp;
                enemy.Aggro = spawn.Aggro;
                enemy.LastMotion = Motion.Teleport;
                enemy.NextActionAt = now + 800;
                break;
            }
            case EnemyAi.Kind.Attack:
            {
                var (dx, dy, _) = Grid.Delta(decision.Dir);
                var victim = players.FirstOrDefault(p => p.MapId == mapId && p.Hp > 0 && p.X == enemy.X + dx && p.Y == enemy.Y + dy && p.Z == enemy.Z);
                enemy.LastMotion = Motion.Attack;
                enemy.NextActionAt = now + stats.AttackMs;
                if (victim is not null) HitPlayer(ctx, enemy, stats, victim, now);
                break;
            }
        }
        // The enemy may have been the one that killed its victim; it survives either way.
        ctx.Db.Enemy.Id.Update(enemy);
    }

    static void HitPlayer(ReducerContext ctx, Enemy enemy, MonsterStats stats, Player victim, long now)
    {
        int dmg = ctx.Rng.Next(stats.DamageMin, stats.DamageMax + 1);
        victim.Hp -= dmg;
        bool killed = victim.Hp <= 0;
        ctx.Db.CombatEvent.Insert(new CombatEvent
        {
            MapId = enemy.MapId, AttackerName = enemy.Name, TargetName = victim.Name, TargetIsPlayer = true,
            TargetPlayer = victim.Identity, Damage = dmg, Killed = killed, At = now,
        });
        if (killed) KillPlayer(ctx, victim, $"the {enemy.Name}", now);
        else victim.LastMotion = Motion.Hurt;
        ctx.Db.Player.Identity.Update(victim);
    }

    /// Death: back to the hub's start with full health and a short respawn delay.
    /// No other penalty yet (an open design decision). Caller saves the row.
    static void KillPlayer(ReducerContext ctx, Player p, string by, long now)
    {
        p.Deaths++;
        p.Hp = p.MaxHp;
        if (ctx.Db.MapDef.Key.Find(Cfg(ctx).HubMapKey) is { } hub)
            PlaceOnMap(ctx, p, hub, null, null, Motion.Death);
        p.LastMotion = Motion.Death;
        p.MoveStartedAt = now;
        p.NextActionAt = now + MoveRules.RespawnDelayMs;
        Tell(ctx, p.Identity, $"You were slain by {by}. You wake up in the hub.", "death");
    }

    [SpacetimeDB.Reducer]
    public static void RunCleanupTick(ReducerContext ctx, CleanupTick _tick)
    {
        RequireInternal(ctx);
        long now = NowMs(ctx);
        foreach (var c in ctx.Db.CombatEvent.Iter().Where(c => now - c.At > 5_000).ToList())
            ctx.Db.CombatEvent.Id.Delete(c.Id);
        foreach (var m in ctx.Db.PlayerMessage.Iter().Where(m => now - m.SentAt > 30_000).ToList())
            ctx.Db.PlayerMessage.Id.Delete(m.Id);
        var chat = ctx.Db.ChatMessage.Iter().OrderBy(c => c.Id).ToList();
        for (int i = 0; i < chat.Count - ChatRules.KeepMessages; i++)
            ctx.Db.ChatMessage.Id.Delete(chat[i].Id);
    }
}
