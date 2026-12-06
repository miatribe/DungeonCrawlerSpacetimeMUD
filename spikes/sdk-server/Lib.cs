using SpacetimeDB;

// SDK spike module: one table keyed by Identity with a MapId column, and a reducer that
// inserts or updates the caller's row. Enough to test subscriptions filtered by MapId.
public static partial class Module
{
    [Table(Accessor = "PlayerPos", Public = true)]
    public partial class PlayerPos
    {
        [PrimaryKey]
        public Identity Identity;
        [SpacetimeDB.Index.BTree]
        public uint MapId;
        public int X;
        public int Y;
        public Timestamp Updated;
    }

    [Reducer]
    public static void SetPos(ReducerContext ctx, uint mapId, int x, int y)
    {
        var row = ctx.Db.PlayerPos.Identity.Find(ctx.Sender);
        if (row is null)
        {
            ctx.Db.PlayerPos.Insert(new PlayerPos
            {
                Identity = ctx.Sender, MapId = mapId, X = x, Y = y, Updated = ctx.Timestamp,
            });
            Log.Info($"SetPos insert {ctx.Sender} map={mapId} ({x},{y})");
        }
        else
        {
            row.MapId = mapId;
            row.X = x;
            row.Y = y;
            row.Updated = ctx.Timestamp;
            ctx.Db.PlayerPos.Identity.Update(row);
            Log.Info($"SetPos update {ctx.Sender} map={mapId} ({x},{y})");
        }
    }

    [Reducer(ReducerKind.ClientConnected)]
    public static void ClientConnected(ReducerContext ctx)
    {
        Log.Info($"Connect {ctx.Sender}");
    }
}
