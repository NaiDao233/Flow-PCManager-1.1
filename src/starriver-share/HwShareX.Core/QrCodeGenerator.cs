using System.Text;

namespace HwShareX.Core;

/// <summary>
/// Clean-room ISO/IEC 18004 QR Code encoder (Byte mode, ECC Level M, Versions 1..6, up to 106 UTF-8 bytes).
/// Zero external dependencies; designed for crisp LAN pairing URLs (e.g. http://192.168.8.3:5684/?t=...).
/// </summary>
public static class QrCodeGenerator
{
    private readonly record struct VersionSpec(
        int Version, int Size, int TotalCodewords, int EcPerBlock, int NumBlocks, int DataCodewords, int[] AlignCenters);

    // ISO/IEC 18004 Table 7 & Table 9 (Error Correction Level M)
    private static readonly VersionSpec[] Specs =
    [
        new(1, 21,  26, 10, 1,  16, []),
        new(2, 25,  44, 16, 1,  28, [6, 18]),
        new(3, 29,  70, 26, 1,  44, [6, 22]),
        new(4, 33, 100, 18, 2,  64, [6, 26]),
        new(5, 37, 134, 24, 2,  86, [6, 30]),
        new(6, 41, 172, 16, 4, 108, [6, 34]),
    ];

    // Precomputed ISO/IEC 18004 format strings for ECC Level M (00) and Mask 0..7 (15 bits, MSB first)
    private static readonly int[] FormatBitsM =
    [
        0x5412, 0x5125, 0x5E7C, 0x5B4B, 0x45F9, 0x40CE, 0x4F97, 0x4AA0
    ];

    public static bool[,] Encode(string text)
    {
        byte[] payload = Encoding.UTF8.GetBytes(text);
        VersionSpec? chosen = null;
        foreach (var s in Specs)
        {
            // Byte mode overhead: 4-bit mode (0100) + 8-bit length + 4-bit terminator = 16 bits = 2 bytes
            if (payload.Length + 2 <= s.DataCodewords)
            {
                chosen = s;
                break;
            }
        }
        if (chosen == null)
            throw new ArgumentException($"QR payload too long ({payload.Length} bytes > 106 bytes max)");

        var spec = chosen.Value;
        byte[] dataCodewords = BuildDataCodewords(payload, spec.DataCodewords);
        byte[] allCodewords = InterleaveWithReedSolomon(dataCodewords, spec);

        int size = spec.Size;
        bool[,] baseMod = new bool[size, size];
        bool[,] isFunc = new bool[size, size];

        DrawFunctionPatterns(baseMod, isFunc, spec);
        PlaceDataBits(baseMod, isFunc, allCodewords);

        // Select mask pattern (0..7) with lowest ISO/IEC 18004 penalty score
        bool[,]? best = null;
        int bestPenalty = int.MaxValue;
        for (int mask = 0; mask < 8; mask++)
        {
            var candidate = (bool[,])baseMod.Clone();
            ApplyMask(candidate, isFunc, mask);
            DrawFormatBits(candidate, FormatBitsM[mask]);
            int penalty = ComputePenalty(candidate);
            if (penalty < bestPenalty)
            {
                bestPenalty = penalty;
                best = candidate;
            }
        }
        return best!;
    }

    private static byte[] BuildDataCodewords(byte[] payload, int capacity)
    {
        var bits = new List<int>(capacity * 8);
        void AppendBits(int val, int count)
        {
            for (int i = count - 1; i >= 0; i--)
                bits.Add((val >> i) & 1);
        }

        AppendBits(0b0100, 4);        // Byte mode
        AppendBits(payload.Length, 8); // Character count (Ver 1..9 = 8 bits)
        foreach (byte b in payload) AppendBits(b, 8);

        int totalBits = capacity * 8;
        int term = Math.Min(4, totalBits - bits.Count);
        AppendBits(0, term);
        while ((bits.Count & 7) != 0) bits.Add(0);

        byte[] outBytes = new byte[capacity];
        int idx = 0;
        for (int i = 0; i < bits.Count; i += 8)
        {
            int b = 0;
            for (int j = 0; j < 8; j++) b = (b << 1) | bits[i + j];
            outBytes[idx++] = (byte)b;
        }
        byte[] pads = [0xEC, 0x11];
        int p = 0;
        while (idx < capacity) outBytes[idx++] = pads[p++ & 1];
        return outBytes;
    }

    private static byte[] InterleaveWithReedSolomon(byte[] data, VersionSpec spec)
    {
        int blocks = spec.NumBlocks;
        int dataPerBlock = spec.DataCodewords / blocks;
        int ecPerBlock = spec.EcPerBlock;
        byte[] gen = BuildRsGenerator(ecPerBlock);

        var dataBlocks = new byte[blocks][];
        var ecBlocks = new byte[blocks][];
        for (int b = 0; b < blocks; b++)
        {
            dataBlocks[b] = new byte[dataPerBlock];
            Buffer.BlockCopy(data, b * dataPerBlock, dataBlocks[b], 0, dataPerBlock);
            ecBlocks[b] = ComputeRsRemainder(dataBlocks[b], gen);
        }

        byte[] result = new byte[spec.TotalCodewords];
        int pos = 0;
        for (int i = 0; i < dataPerBlock; i++)
            for (int b = 0; b < blocks; b++)
                result[pos++] = dataBlocks[b][i];
        for (int i = 0; i < ecPerBlock; i++)
            for (int b = 0; b < blocks; b++)
                result[pos++] = ecBlocks[b][i];
        return result;
    }

    private static byte GfMul(int x, int y)
    {
        int z = 0;
        for (int i = 7; i >= 0; i--)
        {
            z = (z << 1) ^ ((z >> 7) * 0x11D);
            z ^= ((y >> i) & 1) * x;
        }
        return (byte)z;
    }

    private static byte[] BuildRsGenerator(int degree)
    {
        byte[] poly = new byte[degree];
        poly[degree - 1] = 1;
        int root = 1;
        for (int i = 0; i < degree; i++)
        {
            for (int j = 0; j < degree; j++)
            {
                poly[j] = GfMul(poly[j], root);
                if (j + 1 < degree) poly[j] ^= poly[j + 1];
            }
            root = GfMul(root, 0x02);
        }
        return poly;
    }

    private static byte[] ComputeRsRemainder(byte[] data, byte[] gen)
    {
        byte[] rem = new byte[gen.Length];
        foreach (byte b in data)
        {
            byte factor = (byte)(b ^ rem[0]);
            Buffer.BlockCopy(rem, 1, rem, 0, rem.Length - 1);
            rem[^1] = 0;
            for (int i = 0; i < gen.Length; i++)
                rem[i] ^= GfMul(gen[i], factor);
        }
        return rem;
    }

    private static void SetFunc(bool[,] mod, bool[,] isFunc, int x, int y, bool dark)
    {
        int n = mod.GetLength(0);
        if ((uint)x < (uint)n && (uint)y < (uint)n)
        {
            mod[y, x] = dark;
            isFunc[y, x] = true;
        }
    }

    private static void DrawFinder(bool[,] mod, bool[,] isFunc, int cx, int cy)
    {
        for (int dy = -4; dy <= 4; dy++)
        {
            for (int dx = -4; dx <= 4; dx++)
            {
                int dist = Math.Max(Math.Abs(dx), Math.Abs(dy));
                bool dark = dist != 2 && dist != 4;
                SetFunc(mod, isFunc, cx + dx, cy + dy, dark);
            }
        }
    }

    private static void DrawAlignment(bool[,] mod, bool[,] isFunc, int cx, int cy)
    {
        for (int dy = -2; dy <= 2; dy++)
        {
            for (int dx = -2; dx <= 2; dx++)
            {
                int dist = Math.Max(Math.Abs(dx), Math.Abs(dy));
                SetFunc(mod, isFunc, cx + dx, cy + dy, dist != 1);
            }
        }
    }

    private static void DrawFunctionPatterns(bool[,] mod, bool[,] isFunc, VersionSpec spec)
    {
        int n = spec.Size;
        // Timing patterns
        for (int i = 0; i < n; i++)
        {
            SetFunc(mod, isFunc, 6, i, (i & 1) == 0);
            SetFunc(mod, isFunc, i, 6, (i & 1) == 0);
        }
        // Finder patterns + separators
        DrawFinder(mod, isFunc, 3, 3);
        DrawFinder(mod, isFunc, n - 4, 3);
        DrawFinder(mod, isFunc, 3, n - 4);

        // Alignment patterns
        int[] centers = spec.AlignCenters;
        for (int i = 0; i < centers.Length; i++)
        {
            for (int j = 0; j < centers.Length; j++)
            {
                if ((i == 0 && j == 0) || (i == 0 && j == centers.Length - 1) || (i == centers.Length - 1 && j == 0))
                    continue;
                DrawAlignment(mod, isFunc, centers[i], centers[j]);
            }
        }

        // Reserve format information areas (skip timing pattern index 6!) + fixed dark module
        for (int i = 0; i <= 8; i++)
        {
            if (i == 6) continue;
            SetFunc(mod, isFunc, 8, i, false);
            SetFunc(mod, isFunc, i, 8, false);
        }
        for (int i = n - 8; i < n; i++)
        {
            SetFunc(mod, isFunc, 8, i, false);
            SetFunc(mod, isFunc, i, 8, false);
        }
        SetFunc(mod, isFunc, 8, n - 8, true); // Fixed dark module
    }

    private static void PlaceDataBits(bool[,] mod, bool[,] isFunc, byte[] data)
    {
        int n = mod.GetLength(0);
        int bitIdx = 0;
        int totalBits = data.Length * 8;

        for (int right = n - 1; right >= 1; right -= 2)
        {
            if (right == 6) right = 5;
            bool upward = (((right + 1) & 2) == 0);
            for (int vert = 0; vert < n; vert++)
            {
                int y = upward ? (n - 1 - vert) : vert;
                for (int j = 0; j < 2; j++)
                {
                    int x = right - j;
                    if (isFunc[y, x]) continue;
                    bool dark = false;
                    if (bitIdx < totalBits)
                    {
                        dark = ((data[bitIdx >> 3] >> (7 - (bitIdx & 7))) & 1) != 0;
                        bitIdx++;
                    }
                    mod[y, x] = dark;
                }
            }
        }
    }

    private static void ApplyMask(bool[,] mod, bool[,] isFunc, int mask)
    {
        int n = mod.GetLength(0);
        for (int y = 0; y < n; y++)
        {
            for (int x = 0; x < n; x++)
            {
                if (isFunc[y, x]) continue;
                bool invert = mask switch
                {
                    0 => ((x + y) & 1) == 0,
                    1 => (y & 1) == 0,
                    2 => x % 3 == 0,
                    3 => (x + y) % 3 == 0,
                    4 => (((y / 2) + (x / 3)) & 1) == 0,
                    5 => ((x * y) % 2 + (x * y) % 3) == 0,
                    6 => (((x * y) % 2 + (x * y) % 3) & 1) == 0,
                    7 => (((x + y) % 2 + (x * y) % 3) & 1) == 0,
                    _ => false
                };
                if (invert) mod[y, x] = !mod[y, x];
            }
        }
    }

    private static void DrawFormatBits(bool[,] mod, int bits)
    {
        int n = mod.GetLength(0);
        // Copy 1: around top-left finder (bit 14 at (0,8) .. bit 0 at (8,0))
        for (int i = 0; i <= 5; i++) mod[8, i] = ((bits >> (14 - i)) & 1) != 0;
        mod[8, 7] = ((bits >> 8) & 1) != 0;
        mod[8, 8] = ((bits >> 7) & 1) != 0;
        mod[7, 8] = ((bits >> 6) & 1) != 0;
        for (int i = 9; i < 15; i++) mod[14 - i, 8] = ((bits >> (14 - i)) & 1) != 0;

        // Copy 2: bottom-left & top-right
        for (int i = 0; i < 7; i++) mod[n - 1 - i, 8] = ((bits >> (14 - i)) & 1) != 0;
        for (int i = 7; i < 15; i++) mod[8, n - 15 + i] = ((bits >> (14 - i)) & 1) != 0;
        mod[n - 8, 8] = true;
    }

    private static int ComputePenalty(bool[,] mod)
    {
        int n = mod.GetLength(0);
        int score = 0;
        // Rule 1: adjacent modules in row/column of same color
        for (int y = 0; y < n; y++)
        {
            int run = 1;
            for (int x = 1; x < n; x++)
            {
                if (mod[y, x] == mod[y, x - 1]) { run++; if (run == 5) score += 3; else if (run > 5) score++; }
                else run = 1;
            }
        }
        for (int x = 0; x < n; x++)
        {
            int run = 1;
            for (int y = 1; y < n; y++)
            {
                if (mod[y, x] == mod[y - 1, x]) { run++; if (run == 5) score += 3; else if (run > 5) score++; }
                else run = 1;
            }
        }
        // Rule 2: 2x2 blocks of same color
        for (int y = 0; y < n - 1; y++)
            for (int x = 0; x < n - 1; x++)
            {
                bool c = mod[y, x];
                if (c == mod[y, x + 1] && c == mod[y + 1, x] && c == mod[y + 1, x + 1])
                    score += 3;
            }
        return score;
    }
}
