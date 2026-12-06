namespace DungeonRules;

/// Levels, XP and combat numbers. Server-only authority; the client mirrors XpToNext for the
/// HUD bar (client/scripts/net/progression.gd).
public static class Progression
{
    public const double XpBase = 100;
    public const double XpGrowth = 1.10;
    public const uint MaxLevel = 50;
    /// Granted by CompleteTutorial. Below one level, so the tutorial can't be farmed for levels.
    public const ulong TutorialRewardXp = 50;

    /// xpToNext(L) = round(base * growth^(L-1)).
    public static ulong XpToNext(uint level) => (ulong)Math.Round(XpBase * Math.Pow(XpGrowth, level - 1));

    /// Total XP needed to reach `level` from level 1.
    public static ulong XpForLevel(uint level)
    {
        ulong total = 0;
        for (uint l = 1; l < level; l++) total += XpToNext(l);
        return total;
    }

    /// The level for a total XP, looping so one big award can give several levels.
    public static uint LevelFor(ulong totalXp)
    {
        uint level = 1;
        ulong need = 0;
        while (level < MaxLevel)
        {
            need += XpToNext(level);
            if (totalXp < need) break;
            level++;
        }
        return level;
    }

    public static int MaxHp(uint level) => 20 + 5 * ((int)level - 1);

    public static (int min, int max) PlayerDamage(uint level) => (2 + (int)level / 2, 4 + (int)level / 2);

    /// XP for killing a monster, scaled down when the player out-levels it so low maps
    /// don't stay worth farming.
    public static ulong KillXp(MonsterStats m, uint playerLevel)
    {
        int gap = (int)playerLevel - (int)m.Level;
        if (gap <= 2) return m.Xp;
        double scale = Math.Max(0.1, 1.0 - 0.2 * (gap - 2));
        return (ulong)Math.Max(1, Math.Round(m.Xp * scale));
    }
}

public sealed record MonsterStats(
    string Id, string Name, uint Level, int MaxHp, int DamageMin, int DamageMax,
    long StepMs, long AttackMs, ulong Xp, int DefaultAggro);

public static class Monsters
{
    public static readonly MonsterStats[] All =
    {
        new("rat", "Giant rat", 1, 6, 1, 2, 450, 1100, 12, 4),
        new("bat", "Cave bat", 2, 5, 1, 3, 300, 900, 15, 5),
        new("skeleton", "Skeleton", 3, 16, 2, 4, 600, 1400, 35, 5),
        new("goblin", "Goblin", 4, 20, 2, 5, 400, 1200, 45, 6),
        new("ghoul", "Ghoul", 6, 34, 3, 7, 700, 1600, 90, 4),
    };

    public static MonsterStats? Find(string id) => Array.Find(All, m => m.Id == id);
}

public static class Names
{
    public const int Min = 3, Max = 16;

    /// null when valid, else why not.
    public static string? Problem(string name)
    {
        if (name.Length < Min || name.Length > Max) return $"Names are {Min}-{Max} characters.";
        if (!char.IsAsciiLetter(name[0])) return "Names start with a letter.";
        foreach (char c in name)
            if (!(char.IsAsciiLetterOrDigit(c) || c == '_' || c == '-'))
                return "Names use letters, digits, _ and - only.";
        return null;
    }

    public static string Key(string name) => name.ToLowerInvariant();
}

public static class ChatRules
{
    public const int MaxLength = 200;
    public const long MinIntervalMs = 800;
    public const int KeepMessages = 100;

    public static string Clean(string text)
    {
        var chars = text.Where(c => !char.IsControl(c)).ToArray();
        return new string(chars).Trim();
    }
}
