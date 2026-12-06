using DungeonRules;
using SpacetimeDB;

// Names, the tutorial hand-off and global chat.
public static partial class Module
{
    /// Creates the caller's Player row on first use (TutorialDone = false), or renames it.
    [SpacetimeDB.Reducer]
    public static void SetName(ReducerContext ctx, string name)
    {
        name = name.Trim();
        if (Names.Problem(name) is { } why) throw new Exception(why);
        var key = Names.Key(name);
        var taken = ctx.Db.Player.NameLower.Find(key);
        if (taken is not null && taken.Identity != ctx.Sender) throw new Exception("That name is taken.");

        if (ctx.Db.Player.Identity.Find(ctx.Sender) is { } p)
        {
            p.Name = name;
            p.NameLower = key;
            ctx.Db.Player.Identity.Update(p);
            return;
        }
        long now = NowMs(ctx);
        ctx.Db.Player.Insert(new Player
        {
            Identity = ctx.Sender, Name = name, NameLower = key, Online = true, TutorialDone = false,
            Level = 1, TotalXp = 0, MaxHp = Progression.MaxHp(1), Hp = Progression.MaxHp(1),
            MapId = 0, LastMotion = Motion.Spawn, MoveStartedAt = now, NextActionAt = now,
        });
        Log.Info($"new player {name} ({ctx.Sender})");
    }

    static Player RequirePlayer(ReducerContext ctx)
        => ctx.Db.Player.Identity.Find(ctx.Sender) ?? throw new Exception("Pick a name first.");

    static MapDef Hub(ReducerContext ctx)
        => ctx.Db.MapDef.Key.Find(Cfg(ctx).HubMapKey) ?? throw new Exception("The hub isn't loaded on the server yet.");

    /// The client runs the tutorial on its own; this is the only thing it reports. Nothing
    /// earned there comes from the client, so calling this directly to skip it is harmless:
    /// the reward is the server's fixed amount, granted once.
    [SpacetimeDB.Reducer]
    public static void CompleteTutorial(ReducerContext ctx)
    {
        var p = RequirePlayer(ctx);
        if (!p.TutorialDone)
        {
            p.TutorialDone = true;
            GrantXp(ctx, p, Progression.TutorialRewardXp);
            Tell(ctx, p.Identity, $"Welcome to the hub, {p.Name}. (+{Progression.TutorialRewardXp} XP)");
        }
        if (p.MapId == 0)
            PlaceOnMap(ctx, p, Hub(ctx), null, null, Motion.MapChange);
        ctx.Db.Player.Identity.Update(p);
    }

    [SpacetimeDB.Reducer]
    public static void SendChat(ReducerContext ctx, string text)
    {
        var p = RequirePlayer(ctx);
        text = ChatRules.Clean(text);
        if (text.Length == 0) return;
        if (text.Length > ChatRules.MaxLength) text = text[..ChatRules.MaxLength];
        long now = NowMs(ctx);
        if (now - p.LastChatAt < ChatRules.MinIntervalMs) throw new Exception("You're sending messages too fast.");
        p.LastChatAt = now;
        ctx.Db.Player.Identity.Update(p);
        ctx.Db.ChatMessage.Insert(new ChatMessage { Sender = p.Identity, SenderName = p.Name, Text = text, SentAt = now });
    }

    /// Adds XP and applies level-ups (several at once if earned). Caller saves the row.
    static void GrantXp(ReducerContext ctx, Player p, ulong xp)
    {
        p.TotalXp += xp;
        uint level = Progression.LevelFor(p.TotalXp);
        if (level > p.Level)
        {
            p.Level = level;
            p.MaxHp = Progression.MaxHp(level);
            p.Hp = p.MaxHp;
            Tell(ctx, p.Identity, $"Level up! You are now level {level}.", "level");
        }
    }
}
