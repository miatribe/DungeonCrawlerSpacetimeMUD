namespace DungeonRules;

/// Timing rules shared by players and enemies. Mirrors client/scripts/world/move_rules.gd:
/// change both together. One action per cooldown; acting early never makes anyone faster
/// because the next slot counts from max(now, NextActionAt).
public static class MoveRules
{
    public const long StepMs = 300;
    public const long TurnMs = 150;
    public const long UseMs = 250;
    public const long FallMs = 220;
    public const long ClimbMs = 450;
    public const long BumpMs = 200;
    public const long AttackMs = 600;
    public const long RespawnDelayMs = 3000;
    /// How early a request may arrive before the current action ends.
    public const long QueueWindowMs = 60;
    /// Extra slack for network jitter on the server side only (the client queues inside
    /// QueueWindowMs; this keeps a request that arrives a little early from bouncing).
    public const long ServerGraceMs = 120;

    public static bool CanAct(long nowMs, long nextActionAt) => nowMs >= nextActionAt - QueueWindowMs;

    public static bool ServerCanAct(long nowMs, long nextActionAt) => nowMs >= nextActionAt - ServerGraceMs;

    public static long NextActionAfter(long nowMs, long nextActionAt, long durationMs)
        => Math.Max(nowMs, nextActionAt) + durationMs;
}

/// What the last change to an actor row was, so clients animate it right.
public static class Motion
{
    public const byte Spawn = 0, Step = 1, Turn = 2, Bump = 3, Fall = 4, Climb = 5, Teleport = 6,
        Attack = 7, Hurt = 8, Death = 9, Use = 10, MapChange = 11;
}
