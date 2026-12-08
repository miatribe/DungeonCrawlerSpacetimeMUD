using SpacetimeDB;

// Login codes. Anyone may connect; SpacetimeDB gives a new connection an anonymous identity
// and a token for it. A player's 8-digit code stands for that token: the client registers it
// once the player has a name, and entering it on another device gets the token back.
public static partial class Module
{
    public const int LoginCodeLength = 8;
    /// Wrong codes allowed per minute across the whole server. 10^8 codes at this rate take
    /// years to sweep, while a player who mistypes a few times is never held up for long.
    const uint MaxRedeemFailuresPerMinute = 30;
    const long RedeemWindowMs = 60_000;

    static bool IsLoginCode(string code)
        => code.Length == LoginCodeLength && code.All(c => c is >= '0' and <= '9');

    /// Stores the caller's code (chosen at random by the client) with the caller's own token.
    /// The server can't check the token, but a wrong one only locks its sender out of their
    /// own account. A player has one code; it can't be replaced.
    [SpacetimeDB.Reducer]
    public static void RegisterLoginCode(ReducerContext ctx, string code, string token)
    {
        RequirePlayer(ctx);
        if (!IsLoginCode(code)) throw new Exception($"A login code is {LoginCodeLength} digits.");
        if (token.Length is 0 or > 4096) throw new Exception("bad token");
        if (ctx.Db.LoginCode.Owner.Find(ctx.Sender) is not null) throw new Exception("You already have a login code.");
        // The client picks another code and tries again.
        if (ctx.Db.LoginCode.Code.Find(code) is not null) throw new Exception("code taken");
        ctx.Db.LoginCode.Insert(new LoginCode { Owner = ctx.Sender, Code = code, Token = token, CreatedAt = NowMs(ctx) });
    }

    /// Answers in the caller's LoginRedeem row rather than by throwing, because a throw would
    /// also roll back the failure count.
    [SpacetimeDB.Reducer]
    public static void RedeemLoginCode(ReducerContext ctx, string code)
    {
        long now = NowMs(ctx);
        var t = ctx.Db.RedeemThrottle.Id.Find(0) ?? ctx.Db.RedeemThrottle.Insert(new RedeemThrottle { Id = 0, WindowStart = now });
        if (now - t.WindowStart >= RedeemWindowMs)
        {
            t.WindowStart = now;
            t.Failures = 0;
        }

        string token = "", error = "";
        code = new string(code.Where(char.IsDigit).ToArray());
        if (t.Failures >= MaxRedeemFailuresPerMinute)
            error = "Too many login attempts right now. Wait a minute and try again.";
        else if (IsLoginCode(code) && ctx.Db.LoginCode.Code.Find(code) is { } found)
            token = found.Token;
        else
        {
            t.Failures += 1;
            error = "No account has that code.";
        }
        ctx.Db.RedeemThrottle.Id.Update(t);

        var prev = ctx.Db.LoginRedeem.Owner.Find(ctx.Sender);
        var answer = new LoginRedeem { Owner = ctx.Sender, Token = token, Error = error, Attempt = (prev?.Attempt ?? 0) + 1 };
        if (prev is null) ctx.Db.LoginRedeem.Insert(answer);
        else ctx.Db.LoginRedeem.Owner.Update(answer);
    }
}
