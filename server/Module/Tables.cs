using SpacetimeDB;

// Table definitions. Public tables are what clients subscribe to (per map where it matters);
// private ones are server-only map data and state. Times are milliseconds since the Unix epoch
// on the module's clock (ctx.Timestamp).
public static partial class Module
{
    /// One row (Id 0): who owns the module and which map is the hub.
    [SpacetimeDB.Table(Accessor = "Config")]
    public partial class Config
    {
        [SpacetimeDB.PrimaryKey] public uint Id;
        public Identity Owner;
        /// The map players start on after the tutorial and return to on death.
        public string HubMapKey = "";
    }

    [SpacetimeDB.Table(Accessor = "Player", Public = true)]
    public partial class Player
    {
        [SpacetimeDB.PrimaryKey] public Identity Identity;
        public string Name = "";
        /// Lower-case name: makes names unique regardless of case.
        [SpacetimeDB.Unique] public string NameLower = "";
        public bool Online;
        public bool TutorialDone;
        public uint Level;
        public ulong TotalXp;
        public int Hp;
        public int MaxHp;
        /// 0 = not on a shared map (new player, or in the client-side tutorial).
        [SpacetimeDB.Index.BTree] public uint MapId;
        public int X;
        public int Y;
        public int Z;
        public byte Facing;
        /// DungeonRules.Motion: what the last change was, for client animation.
        public byte LastMotion;
        public long MoveStartedAt;
        public long NextActionAt;
        public long LastChatAt;
        public uint Kills;
        public uint Deaths;
    }

    [SpacetimeDB.Table(Accessor = "ChatMessage", Public = true)]
    public partial class ChatMessage
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong Id;
        public Identity Sender;
        /// Copied from the sender at send time.
        public string SenderName = "";
        public string Text = "";
        public long SentAt;
    }

    /// Text for one player (event showMessage, level-ups, deaths). Public so clients can
    /// subscribe, but OwnMessagesOnly below means each client only ever sees its own rows.
    [SpacetimeDB.Table(Accessor = "PlayerMessage", Public = true)]
    public partial class PlayerMessage
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong Id;
        [SpacetimeDB.Index.BTree] public Identity Owner;
        public string Text = "";
        public string Kind = "";
        public long SentAt;
    }

#pragma warning disable STDB_UNSTABLE
    /// Row-level security: a client's queries on player_message only return its own rows,
    /// whatever SQL it sends. (Experimental in SpacetimeDB 2.11.)
    [SpacetimeDB.ClientVisibilityFilter]
    public static readonly Filter OwnMessagesOnly = new Filter.Sql("SELECT * FROM player_message WHERE owner = :sender");

    [SpacetimeDB.ClientVisibilityFilter]
    public static readonly Filter OwnLoginCodeOnly = new Filter.Sql("SELECT * FROM login_code WHERE owner = :sender");

    [SpacetimeDB.ClientVisibilityFilter]
    public static readonly Filter OwnLoginRedeemOnly = new Filter.Sql("SELECT * FROM login_redeem WHERE owner = :sender");
#pragma warning restore STDB_UNSTABLE

    // --- Login codes (Accounts.cs) --------------------------------------------------------

    /// A player's login code and the SpacetimeDB token it stands for. Entering the code on
    /// another device hands that token back, so the device connects as the same identity.
    /// Public so the owner can subscribe, but OwnLoginCodeOnly hides everyone else's rows.
    [SpacetimeDB.Table(Accessor = "LoginCode", Public = true)]
    public partial class LoginCode
    {
        [SpacetimeDB.PrimaryKey] public Identity Owner;
        [SpacetimeDB.Unique] public string Code = "";
        public string Token = "";
        public long CreatedAt;
    }

    /// The answer to a RedeemLoginCode call, for the (throwaway) identity that asked: the
    /// account's token, or why not. Deleted when that connection goes away.
    [SpacetimeDB.Table(Accessor = "LoginRedeem", Public = true)]
    public partial class LoginRedeem
    {
        [SpacetimeDB.PrimaryKey] public Identity Owner;
        public string Token = "";
        public string Error = "";
        /// Bumped on every attempt so a repeat of the same answer still arrives as an update.
        public uint Attempt;
    }

    /// Open connections, so Player.Online stays true while any device is still connected.
    [SpacetimeDB.Table(Accessor = "Session")]
    public partial class Session
    {
        [SpacetimeDB.PrimaryKey] public ConnectionId Id;
        [SpacetimeDB.Index.BTree] public Identity Owner;
    }

    /// One row (Id 0): failed code guesses in the current minute, across all connections
    /// (new identities are free, so a per-identity limit wouldn't stop guessing).
    [SpacetimeDB.Table(Accessor = "RedeemThrottle")]
    public partial class RedeemThrottle
    {
        [SpacetimeDB.PrimaryKey] public uint Id;
        public long WindowStart;
        public uint Failures;
    }

    /// Per-player cooldowns that aren't the action slot, e.g. "identity|heal". Server-only.
    [SpacetimeDB.Table(Accessor = "Cooldown")]
    public partial class Cooldown
    {
        [SpacetimeDB.PrimaryKey] public string Key = "";
        [SpacetimeDB.Index.BTree] public Identity Owner;
        public long ReadyAt;
    }

    // --- Maps (imported from DCMM exports by AdminLoadMap) -------------------------------

    [SpacetimeDB.Table(Accessor = "MapDef", Public = true)]
    public partial class MapDef
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public uint Id;
        /// DCMM map.id; the client loads res://maps/<Key>.json.
        [SpacetimeDB.Unique] public string Key = "";
        public string Name = "";
        public int StartX;
        public int StartY;
        public int StartZ;
        public byte StartFacing;
        /// sha256 of the exported file, so a client can tell it ships the same map.
        public string ContentHash = "";
        public uint Version;
    }

    [SpacetimeDB.Table(Accessor = "MapCell")]
    public partial class MapCell
    {
        [SpacetimeDB.PrimaryKey] public ulong CellKey;
        [SpacetimeDB.Index.BTree] public uint MapId;
        public string OnEnter = "";
        public string OnExit = "";
    }

    [SpacetimeDB.Table(Accessor = "MapEdge")]
    public partial class MapEdge
    {
        [SpacetimeDB.PrimaryKey] public ulong EdgeKey;
        [SpacetimeDB.Index.BTree] public uint MapId;
        public int X;
        public int Y;
        public int Z;
        public byte Dir;
        public string EdgeId = "";
        public string Type = "";
        public string InitialState = "";
        public bool Dynamic;
        public string OnUse = "";
        public string OnBump = "";
    }

    /// Live state of every edge that can change (doors, gates, hatches, secret walls).
    /// Key matches the client's DcmmMap edge key ("x,y,z:dir").
    [SpacetimeDB.Table(Accessor = "EdgeState", Public = true)]
    public partial class EdgeState
    {
        [SpacetimeDB.PrimaryKey] public ulong EdgeKey;
        [SpacetimeDB.Index.BTree] public uint MapId;
        public string Key = "";
        public string State = "";
    }

    [SpacetimeDB.Table(Accessor = "ConnState")]
    public partial class ConnState
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong Id;
        /// "mapId|type|state"
        [SpacetimeDB.Unique] public string Key = "";
        [SpacetimeDB.Index.BTree] public uint MapId;
        public string Kind = "";
        public bool Passable;
        public string FirstTransition = "";
    }

    [SpacetimeDB.Table(Accessor = "MapProp")]
    public partial class MapProp
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong Id;
        [SpacetimeDB.Index.BTree] public uint MapId;
        [SpacetimeDB.Index.BTree] public ulong CellKey;
        public string PropId = "";
        public string Type = "";
        public string Side = "";
        public string OnUse = "";
    }

    [SpacetimeDB.Table(Accessor = "PropState", Public = true)]
    public partial class PropState
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong Id;
        [SpacetimeDB.Index.BTree] public uint MapId;
        public string PropId = "";
        public string State = "";
    }

    [SpacetimeDB.Table(Accessor = "MapEvent")]
    public partial class MapEvent
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong Id;
        /// "mapId|eventId"
        [SpacetimeDB.Unique] public string Key = "";
        [SpacetimeDB.Index.BTree] public uint MapId;
        public string Json = "";
    }

    [SpacetimeDB.Table(Accessor = "MapFlagDef")]
    public partial class MapFlagDef
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong Id;
        /// "mapId|name"
        [SpacetimeDB.Unique] public string Key = "";
        [SpacetimeDB.Index.BTree] public uint MapId;
        public string Initial = "";
    }

    /// Per-map flag values (names not starting "p.").
    [SpacetimeDB.Table(Accessor = "MapFlag")]
    public partial class MapFlag
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong Id;
        /// "mapId|name"
        [SpacetimeDB.Unique] public string Key = "";
        [SpacetimeDB.Index.BTree] public uint MapId;
        public string Value = "";
    }

    /// Per-player flag values ("p.*"), shared across maps.
    [SpacetimeDB.Table(Accessor = "PlayerFlag")]
    public partial class PlayerFlag
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong Id;
        /// "identity|name"
        [SpacetimeDB.Unique] public string Key = "";
        [SpacetimeDB.Index.BTree] public Identity Owner;
        public string Value = "";
    }

    /// `once` / eventFired bookkeeping. Scope is "map" or the player's identity.
    [SpacetimeDB.Table(Accessor = "Fired")]
    public partial class Fired
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong Id;
        /// "mapId|scope|key"
        [SpacetimeDB.Unique] public string Key = "";
        [SpacetimeDB.Index.BTree] public uint MapId;
    }

    [SpacetimeDB.Table(Accessor = "SurfaceState", Public = true)]
    public partial class SurfaceState
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong Id;
        /// "mapId|x,y,z|side"
        [SpacetimeDB.Unique] public string Key = "";
        [SpacetimeDB.Index.BTree] public uint MapId;
        public int X;
        public int Y;
        public int Z;
        public string Side = "";
        public string Material = "";
    }

    // --- Enemies and combat -------------------------------------------------------------

    /// From DCMM `spawner` props: params {monster, respawnSec, aggro}.
    [SpacetimeDB.Table(Accessor = "SpawnPoint")]
    public partial class SpawnPoint
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong Id;
        [SpacetimeDB.Index.BTree] public uint MapId;
        public int X;
        public int Y;
        public int Z;
        public byte Facing;
        public string Monster = "";
        public uint RespawnSec;
        public int Aggro;
        /// 0 when nothing is alive from this spawner.
        public ulong EnemyId;
        public long RespawnAt;
    }

    [SpacetimeDB.Table(Accessor = "Enemy", Public = true)]
    public partial class Enemy
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong Id;
        [SpacetimeDB.Index.BTree] public uint MapId;
        public string TypeId = "";
        public string Name = "";
        public int X;
        public int Y;
        public int Z;
        public byte Facing;
        public byte LastMotion;
        public int Hp;
        public int MaxHp;
        public long MoveStartedAt;
        public long NextActionAt;
        /// DungeonRules.EnemyAi state: idle, wander, chase.
        public byte State;
        public int Aggro;
        public ulong SpawnId;
    }

    /// Short-lived hit records so clients can show damage. Pruned after a few seconds.
    [SpacetimeDB.Table(Accessor = "CombatEvent", Public = true)]
    public partial class CombatEvent
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong Id;
        [SpacetimeDB.Index.BTree] public uint MapId;
        public string AttackerName = "";
        public string TargetName = "";
        public bool TargetIsPlayer;
        public Identity TargetPlayer;
        public ulong TargetEnemyId;
        public int Damage;
        public bool Killed;
        public long At;
    }

    // --- Schedules ----------------------------------------------------------------------

    [SpacetimeDB.Table(Accessor = "EnemyTick", Scheduled = nameof(RunEnemyTick), ScheduledAt = nameof(ScheduledAt))]
    public partial class EnemyTick
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong ScheduledId;
        public ScheduleAt ScheduledAt = null!;
    }

    [SpacetimeDB.Table(Accessor = "CleanupTick", Scheduled = nameof(RunCleanupTick), ScheduledAt = nameof(ScheduledAt))]
    public partial class CleanupTick
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong ScheduledId;
        public ScheduleAt ScheduledAt = null!;
    }

    /// One-shot: runEvent with delayMs.
    [SpacetimeDB.Table(Accessor = "DelayedEvent", Scheduled = nameof(RunDelayedEvent), ScheduledAt = nameof(ScheduledAt))]
    public partial class DelayedEvent
    {
        [SpacetimeDB.PrimaryKey, SpacetimeDB.AutoInc] public ulong ScheduledId;
        public ScheduleAt ScheduledAt = null!;
        public uint MapId;
        public string EventId = "";
        public bool HasPlayer;
        public Identity Player;
    }
}
