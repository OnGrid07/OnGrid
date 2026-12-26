# Draws QR codes on this PC, so the private topic is never sent to a QR website.
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Text;

namespace LocalWatch {
    // QR versions 2-5, error correction level L: up to 106 bytes, one block, one alignment mark.
    public static class Qr {
        static readonly int[] DataLen = { 0, 0, 34, 55, 80, 108 };
        static readonly int[] EccLen = { 0, 0, 10, 15, 20, 26 };

        static int Mul(int x, int y) {
            int z = 0;
            for (int i = 7; i >= 0; i--) { z = (z << 1) ^ ((z >> 7) * 0x11D); z ^= ((y >> i) & 1) * x; }
            return z;
        }
        static int[] Ecc(List<int> data, int n) {
            int[] gen = new int[n]; gen[n - 1] = 1; int root = 1;
            for (int i = 0; i < n; i++) {
                for (int j = 0; j < n; j++) { gen[j] = Mul(gen[j], root); if (j + 1 < n) gen[j] ^= gen[j + 1]; }
                root = Mul(root, 2);
            }
            int[] r = new int[n];
            foreach (int b in data) {
                int f = b ^ r[0];
                Array.Copy(r, 1, r, 0, n - 1); r[n - 1] = 0;
                for (int i = 0; i < n; i++) r[i] ^= Mul(gen[i], f);
            }
            return r;
        }
        static void Bits(List<int> to, int val, int len) { for (int i = len - 1; i >= 0; i--) to.Add((val >> i) & 1); }

        public static bool[,] Encode(string text) {
            byte[] raw = Encoding.UTF8.GetBytes(text);
            int v = 2;
            while (v <= 5 && raw.Length + 2 > DataLen[v]) v++;
            if (v > 5) throw new ArgumentException("Text is too long for this QR code");

            List<int> bits = new List<int>();
            Bits(bits, 4, 4); Bits(bits, raw.Length, 8);
            foreach (byte b in raw) Bits(bits, b, 8);
            Bits(bits, 0, 4);
            List<int> words = new List<int>();
            for (int i = 0; i < bits.Count; i += 8) { int w = 0; for (int j = 0; j < 8; j++) w = w << 1 | bits[i + j]; words.Add(w); }
            for (int pad = 0xEC; words.Count < DataLen[v]; pad ^= 0xEC ^ 0x11) words.Add(pad);
            words.AddRange(Ecc(words, EccLen[v]));

            int n = 17 + 4 * v;
            bool[,] m = new bool[n, n], used = new bool[n, n];
            for (int i = 0; i < n; i++) { Put(m, used, 6, i, i % 2 == 0); Put(m, used, i, 6, i % 2 == 0); }
            int[][] corners = { new int[] { 3, 3 }, new int[] { n - 4, 3 }, new int[] { 3, n - 4 } };
            foreach (int[] c in corners)
                for (int dy = -4; dy <= 4; dy++)
                    for (int dx = -4; dx <= 4; dx++) {
                        int d = Math.Max(Math.Abs(dx), Math.Abs(dy)), x = c[0] + dx, y = c[1] + dy;
                        if (x >= 0 && x < n && y >= 0 && y < n) Put(m, used, x, y, d != 2 && d != 4);
                    }
            for (int dy = -2; dy <= 2; dy++)
                for (int dx = -2; dx <= 2; dx++) Put(m, used, n - 7 + dx, n - 7 + dy, Math.Max(Math.Abs(dx), Math.Abs(dy)) != 1);

            int fmt = 0x77C4; // level L, mask 0
            for (int i = 0; i < 15; i++) {
                bool on = ((fmt >> i) & 1) == 1;
                if (i < 6) Put(m, used, 8, i, on);
                else if (i == 6) Put(m, used, 8, 7, on);
                else if (i == 7) Put(m, used, 8, 8, on);
                else if (i == 8) Put(m, used, 7, 8, on);
                else Put(m, used, 14 - i, 8, on);
                if (i < 8) Put(m, used, n - 1 - i, 8, on); else Put(m, used, 8, n - 15 + i, on);
            }
            Put(m, used, 8, n - 8, true);

            int k = 0;
            for (int right = n - 1; right >= 1; right -= 2) {
                if (right == 6) right = 5;
                for (int t = 0; t < n; t++)
                    for (int j = 0; j < 2; j++) {
                        int x = right - j, y = ((right + 1) & 2) == 0 ? n - 1 - t : t;
                        if (used[x, y]) continue;
                        bool on = k < words.Count * 8 && ((words[k >> 3] >> (7 - (k & 7))) & 1) == 1;
                        k++;
                        m[x, y] = on ^ ((x + y) % 2 == 0);
                    }
            }
            return m;
        }
        static void Put(bool[,] m, bool[,] used, int x, int y, bool on) { m[x, y] = on; used[x, y] = true; }

        public static Bitmap Draw(string text, int scale) {
            bool[,] m = Encode(text);
            int n = m.GetLength(0), side = (n + 8) * scale; // 4 blank squares on every side
            Bitmap b = new Bitmap(side, side);
            using (Graphics g = Graphics.FromImage(b)) {
                g.Clear(Color.White);
                for (int x = 0; x < n; x++)
                    for (int y = 0; y < n; y++)
                        if (m[x, y]) g.FillRectangle(Brushes.Black, (x + 4) * scale, (y + 4) * scale, scale, scale);
            }
            return b;
        }
    }
}
'@
