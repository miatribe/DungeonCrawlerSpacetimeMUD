namespace DungeonRules;

/// Grid directions and packed keys, matching the client (DcmmMap.FACINGS order:
/// north, east, south, west) plus up/down. DCMM coordinates: x east, y south, z up.
public static class Grid
{
    public const byte North = 0, East = 1, South = 2, West = 3, Up = 4, Down = 5;
    public static readonly string[] DirNames = { "north", "east", "south", "west", "up", "down" };

    public static (int dx, int dy, int dz) Delta(byte d) => d switch
    {
        North => (0, -1, 0),
        East => (1, 0, 0),
        South => (0, 1, 0),
        West => (-1, 0, 0),
        Up => (0, 0, 1),
        Down => (0, 0, -1),
        _ => throw new ArgumentOutOfRangeException(nameof(d), $"bad direction {d}"),
    };

    public static byte Opposite(byte d) => d switch
    {
        North => South, South => North, East => West, West => East, Up => Down, Down => Up,
        _ => throw new ArgumentOutOfRangeException(nameof(d)),
    };

    public static bool IsHorizontal(byte d) => d <= West;

    public static byte ParseDir(string s)
    {
        int i = Array.IndexOf(DirNames, s);
        if (i < 0) throw new FormatException($"unknown direction '{s}'");
        return (byte)i;
    }

    public static string DirName(byte d) => DirNames[d];

    /// Turn a facing by quarter turns (+1 = right).
    public static byte Turn(byte facing, int quarterTurns) => (byte)(((facing + quarterTurns) % 4 + 4) % 4);

    // Packing: map id 20 bits | x 12 | y 12 | z 16 (offset). Bounds: DCMM x,y in 0..255, z in -16..15.
    public static ulong CellKey(uint mapId, int x, int y, int z)
    {
        if (mapId >= (1u << 20)) throw new ArgumentOutOfRangeException(nameof(mapId));
        return ((ulong)mapId << 40) | ((ulong)(uint)(x & 0xFFF) << 28) | ((ulong)(uint)(y & 0xFFF) << 16)
            | (ulong)(uint)((z + 0x8000) & 0xFFFF);
    }

    /// The canonical form of the boundary on side `d` of a cell: from its west/north/lower cell,
    /// with dir east/south/up.
    public static (int x, int y, int z, byte dir) Canonical(int x, int y, int z, byte d) => d switch
    {
        East or South or Up => (x, y, z, d),
        West => (x - 1, y, z, East),
        North => (x, y - 1, z, South),
        Down => (x, y, z - 1, Up),
        _ => throw new ArgumentOutOfRangeException(nameof(d)),
    };

    /// Packed key of the boundary on side `d` of a cell (the same value from either side).
    public static ulong EdgeKey(uint mapId, int x, int y, int z, byte d)
    {
        var c = Canonical(x, y, z, d);
        ulong idx = c.dir switch { East => 0ul, South => 1ul, _ => 2ul };
        return (CellKey(mapId, c.x, c.y, c.z) << 2) | idx;
    }

    /// The client's edge key string ("x,y,z:dir", canonical), used to match server state to
    /// the client's DcmmMap edges.
    public static string EdgeKeyString(int x, int y, int z, byte d)
    {
        var c = Canonical(x, y, z, d);
        return $"{c.x},{c.y},{c.z}:{DirNames[c.dir]}";
    }

    public static int Manhattan(int ax, int ay, int bx, int by) => Math.Abs(ax - bx) + Math.Abs(ay - by);
}
