namespace DungeonRules;

/// Enemy decisions, pure: the module supplies movement checks and positions, this answers
/// what to do. Behaviour: idle -> wander -> chase (BFS toward the nearest player within aggro
/// range) -> attack when adjacent and the way between is open. Enemies with a home (their
/// spawner) are leashed: past Leash steps from it they give up, walk back ignoring players
/// (Return), and only then pick fights again. Wandering stays near home.
public static class EnemyAi
{
    public const byte Idle = 0, Wander = 1, Chase = 2, Return = 3;
    /// BFS never searches further than this many steps.
    public const int MaxPath = 24;

    /// Reset: home is out of reach by walking; the module puts the enemy back on its home cell.
    public enum Kind { Wait, Turn, Step, Attack, Reset }

    public readonly record struct Decision(Kind Kind, byte Dir, ulong TargetId, byte NewState);

    public readonly record struct Target(ulong Id, int X, int Y, int Z);

    /// Where an enemy belongs and how far (Manhattan) it may stray from there.
    public readonly record struct Home(int X, int Y, int Z, int Leash);

    /// Leash for a spawner's aggro range: always further than it will notice you from.
    public static int LeashFor(int aggro) => Math.Max(8, aggro * 2);

    static int DistanceFrom(Home h, int x, int y, int z) => h.Z != z ? int.MaxValue : Grid.Manhattan(x, y, h.X, h.Y);

    /// `canStep(x, y, z, dir)`: is the side open and the far cell enterable by this enemy
    /// (no wall, passable, a cell, no fall, no other enemy). `open(x, y, z, dir)`: is the side
    /// open at all (for attacking across it). Players never block enemies' pathing checks
    /// (the target cell is excluded from occupancy by the caller).
    public static Decision Decide(
        int x, int y, int z, byte facing, int aggro, IReadOnlyList<Target> players,
        Func<int, int, int, byte, bool> canStep, Func<int, int, int, byte, bool> open, Random rng,
        Home? home = null, byte state = Idle)
    {
        if (home is { } h)
        {
            int fromHome = DistanceFrom(h, x, y, z);
            if (state == Return || fromHome > h.Leash)
            {
                if (fromHome == 0) return new(Kind.Wait, facing, 0, Idle);
                if (h.Z == z && FirstStep(x, y, z, (nx, ny) => nx == h.X && ny == h.Y, canStep) is { } back)
                    return new(Kind.Step, back, 0, Return);
                return new(Kind.Reset, facing, 0, Idle);
            }
        }

        // Nearest player on the same level within aggro range (Manhattan).
        Target? best = null;
        int bestDist = int.MaxValue;
        foreach (var p in players)
        {
            if (p.Z != z) continue;
            int d = Grid.Manhattan(x, y, p.X, p.Y);
            if (d <= aggro && d < bestDist) { best = p; bestDist = d; }
        }

        if (best is { } t)
        {
            // Adjacent with an open side between: face, then attack.
            for (byte d = 0; d < 4; d++)
            {
                var (dx, dy, _) = Grid.Delta(d);
                if (x + dx == t.X && y + dy == t.Y && open(x, y, z, d))
                    return d == facing ? new(Kind.Attack, d, t.Id, Chase) : new(Kind.Turn, d, t.Id, Chase);
            }
            bool IsGoal(int nx, int ny)
            {
                for (byte d = 0; d < 4; d++)
                {
                    var (dx, dy, _) = Grid.Delta(d);
                    if (nx + dx == t.X && ny + dy == t.Y && open(nx, ny, z, d)) return true;
                }
                return false;
            }
            byte? step = FirstStep(x, y, z, IsGoal, canStep);
            if (step is { } s)
                return new(Kind.Step, s, t.Id, Chase);
            // Visible but unreachable: hold.
            return new(Kind.Wait, facing, 0, Idle);
        }

        // No target: sometimes wander a step.
        if (rng.NextDouble() < 0.35)
        {
            var dirs = new List<byte>();
            for (byte d = 0; d < 4; d++)
            {
                if (!canStep(x, y, z, d)) continue;
                var (dx, dy, _) = Grid.Delta(d);
                // Wander within half the leash, or anywhere that heads back towards home.
                if (home is { } wh && DistanceFrom(wh, x + dx, y + dy, z) > Math.Max(2, wh.Leash / 2)
                    && DistanceFrom(wh, x + dx, y + dy, z) >= DistanceFrom(wh, x, y, z)) continue;
                dirs.Add(d);
            }
            if (dirs.Count > 0) return new(Kind.Step, dirs[rng.Next(dirs.Count)], 0, Wander);
        }
        return new(Kind.Wait, facing, 0, Idle);
    }

    /// First direction of a shortest path from (x,y) to a goal cell (one the enemy can attack
    /// its target from), or null when none is reachable within MaxPath steps.
    public static byte? FirstStep(int x, int y, int z, Func<int, int, bool> isGoal, Func<int, int, int, byte, bool> canStep)
    {
        var start = (x, y);
        var firstDir = new Dictionary<(int, int), byte>();
        var queue = new Queue<((int x, int y) p, int dist)>();
        queue.Enqueue((start, 0));
        var seen = new HashSet<(int, int)> { start };
        while (queue.Count > 0)
        {
            var (p, dist) = queue.Dequeue();
            if (dist >= MaxPath) continue;
            for (byte d = 0; d < 4; d++)
            {
                var (dx, dy, _) = Grid.Delta(d);
                var n = (p.x + dx, p.y + dy);
                if (seen.Contains(n)) continue;
                if (!canStep(p.x, p.y, z, d)) continue;
                seen.Add(n);
                byte fd = p == start ? d : firstDir[p];
                firstDir[n] = fd;
                if (isGoal(n.Item1, n.Item2)) return fd;
                queue.Enqueue((n, dist + 1));
            }
        }
        return null;
    }
}
