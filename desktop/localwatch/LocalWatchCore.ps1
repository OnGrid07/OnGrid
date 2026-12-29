# Screen reading and arrival detection. Read-only: nothing here sends input to any program.
Add-Type -AssemblyName System.Drawing, System.Windows.Forms, System.Net.Http, System.Runtime.WindowsRuntime

Add-Type -ReferencedAssemblies System.Drawing, System.Windows.Forms -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

namespace LocalWatch {
    public static class Native {
        [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
        [DllImport("kernel32.dll")] static extern uint SetThreadExecutionState(uint flags);
        [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr w, int attribute, ref int value, int size);
        [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr w, int how);
        public static void Reveal(IntPtr w) { ShowWindow(w, 5); }
        public static void DarkTitle(IntPtr w) { try { int on = 1; DwmSetWindowAttribute(w, 20, ref on, 4); } catch { } }
        // Use real pixels, so the picked area is right on monitors with different scaling.
        public static void UseRealPixels() { try { SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch { } }
        // Screen reading stops working if the PC sleeps or the display turns off.
        public static void KeepAwake(bool on) { SetThreadExecutionState(on ? 0x80000003u : 0x80000000u); }
    }

    public static class Imaging {
        public static Bitmap Capture(Rectangle r) {
            Bitmap b = new Bitmap(r.Width, r.Height, PixelFormat.Format24bppRgb);
            try {
                using (Graphics g = Graphics.FromImage(b)) g.CopyFromScreen(r.Location, Point.Empty, r.Size);
                return b;
            } catch { b.Dispose(); throw; }
        }
        // Finds the last piece of bright text in a strip: { left, right, background r, g, b }, or null.
        public static int[] FindInk(Bitmap b, int x0, int y0, int h, int maxGap) {
            if (x0 < 0 || x0 >= b.Width || h < 3) return null;
            List<int> r = new List<int>(), g = new List<int>(), bl = new List<int>(), lum = new List<int>();
            for (int x = x0; x < b.Width; x++) for (int y = y0; y < y0 + h; y++) {
                Color c = b.GetPixel(x, y); r.Add(c.R); g.Add(c.G); bl.Add(c.B); lum.Add(Math.Min(c.R, Math.Min(c.G, c.B)));
            }
            int max = 0; foreach (int v in lum) max = Math.Max(max, v);
            r.Sort(); g.Sort(); bl.Sort();
            List<int> sorted = new List<int>(lum); sorted.Sort();
            int m = lum.Count / 2, limit = sorted[m] + (max - sorted[m]) * 4 / 10;
            if (max - sorted[m] < 40) return null;
            int left = -1, right = -1;
            for (int x = b.Width - 1; x >= x0; x--) {
                bool on = false;
                for (int y = 0; y < h && !on; y++) on = lum[(x - x0) * h + y] > limit;
                if (on) { if (right < 0) right = x; left = x; }
                else if (right >= 0 && left - x > maxGap) break;
            }
            return new int[] { left, right, r[m], g[m], bl[m] };
        }        // Enlarge and turn light-on-dark text into dark-on-light, which OCR reads better.
        public static Bitmap Prepare(Bitmap src, int maxDim) {
            float s = Math.Min(3f, (float)maxDim / Math.Max(src.Width, src.Height));
            int w = Math.Max(1, (int)(src.Width * s)), h = Math.Max(1, (int)(src.Height * s));
            Bitmap dst = new Bitmap(w, h, PixelFormat.Format24bppRgb);
            ColorMatrix m = new ColorMatrix(new float[][] {
                new float[] {-.33f,-.33f,-.33f,0,0}, new float[] {-.34f,-.34f,-.34f,0,0},
                new float[] {-.33f,-.33f,-.33f,0,0}, new float[] {0,0,0,1,0}, new float[] {1,1,1,0,1} });
            using (Graphics g = Graphics.FromImage(dst))
            using (ImageAttributes a = new ImageAttributes()) {
                a.SetColorMatrix(m);
                a.SetWrapMode(WrapMode.TileFlipXY);
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.DrawImage(src, new Rectangle(0, 0, w, h), 0, 0, src.Width, src.Height, GraphicsUnit.Pixel, a);
            }
            return dst;
        }
    }

    // Windows mixes up digits like 5 and 6 at this size, so check them by their strokes.
    public static class Digits {
        class Blob { public int X1 = int.MaxValue, X2 = -1, Y1 = int.MaxValue, Y2 = -1; }

        // text is a reading such as "5/6". Returns it corrected, or null when it cannot be trusted.
        public static string Check(Bitmap b, int x0, int x1, int y0, int h, string text) {
            x0 = Math.Max(0, x0 - 2); x1 = Math.Min(b.Width - 1, x1 + 2); h = Math.Min(h, b.Height - y0);
            int w = x1 - x0 + 1;
            if (w < 5 || h < 5) return text;
            double[,] v = new double[w, h]; List<double> all = new List<double>(); double max = 0;
            for (int x = 0; x < w; x++) for (int y = 0; y < h; y++) {
                Color c = b.GetPixel(x0 + x, y0 + y); v[x, y] = Math.Min(c.R, Math.Min(c.G, c.B));
                all.Add(v[x, y]); max = Math.Max(max, v[x, y]);
            }
            all.Sort(); double bg = all[all.Count / 3];
            if (max - bg < 40) return text;
            for (int x = 0; x < w; x++) for (int y = 0; y < h; y++) v[x, y] = Math.Max(0, (v[x, y] - bg) / (max - bg));

            int most = 0;
            foreach (double cut in new double[] { 0.45, 0.6, 0.35 }) {
                List<Blob> blobs = Split(v, w, h, cut);
                most = Math.Max(most, blobs.Count);
                if (blobs.Count != text.Length) continue;
                char[] r = text.ToCharArray();
                for (int i = 0; i < r.Length; i++) {
                    if ("35689".IndexOf(r[i]) < 0) continue;
                    if (r[i] == '5' || r[i] == '6') {
                        // Only a 6 has a stroke at the lower left.
                        double stroke = Side(v, blobs[i], true, 0.58, 0.78);
                        if (stroke > 0.36 && stroke < 0.5) return null;
                        // A stroke at the upper right as well makes it an 8.
                        if (stroke >= 0.5 && Side(v, blobs[i], false, 0.22, 0.38) > 0.36) return null;
                        r[i] = stroke >= 0.5 ? '6' : '5';
                    } else {
                        char s = Shape(v, blobs[i]);
                        if (s == '5' || s == '6') return null;
                    }
                }
                return new string(r);
            }
            // More characters read than there are on screen: something was made up.
            return most > 0 && most < text.Length ? null : text;
        }
        static List<Blob> Split(double[,] v, int w, int h, double cut) {
            bool[,] seen = new bool[w, h]; List<Blob> found = new List<Blob>();
            for (int x = 0; x < w; x++) for (int y = 0; y < h; y++) {
                if (seen[x, y] || v[x, y] < cut) continue;
                Blob k = new Blob(); Stack<Point> todo = new Stack<Point>(); todo.Push(new Point(x, y)); seen[x, y] = true;
                while (todo.Count > 0) {
                    Point p = todo.Pop();
                    k.X1 = Math.Min(k.X1, p.X); k.X2 = Math.Max(k.X2, p.X); k.Y1 = Math.Min(k.Y1, p.Y); k.Y2 = Math.Max(k.Y2, p.Y);
                    for (int dx = -1; dx <= 1; dx++) for (int dy = -1; dy <= 1; dy++) {
                        int nx = p.X + dx, ny = p.Y + dy;
                        if (nx < 0 || ny < 0 || nx >= w || ny >= h || seen[nx, ny] || v[nx, ny] < cut) continue;
                        seen[nx, ny] = true; todo.Push(new Point(nx, ny));
                    }
                }
                if (k.Y2 - k.Y1 + 1 >= h * 0.35) found.Add(k); // skip specks
            }
            found.Sort(delegate(Blob a, Blob c) { return (a.X1 + a.X2).CompareTo(c.X1 + c.X2); });
            return found;
        }
        // Weakest ink along one side of the digit between two heights (0 top, 1 bottom).
        static double Side(double[,] v, Blob k, bool left, double from, double to) {
            int bw = k.X2 - k.X1 + 1, bh = k.Y2 - k.Y1 + 1, n = Math.Max(1, (int)Math.Round(bw * 0.4)); double worst = 1; 
            for (int y = 0; y < bh; y++) {
                double f = (y + 0.5) / bh; if (f < from || f > to) continue;
                double best = 0;
                for (int i = 0; i < n; i++) best = Math.Max(best, v[left ? k.X1 + i : k.X2 - i, k.Y1 + y]);
                worst = Math.Min(worst, best);
            }
            return worst;
        }
        static char Shape(double[,] v, Blob k) {
            double[] s = { Side(v, k, true, 0.22, 0.38), Side(v, k, false, 0.22, 0.38), Side(v, k, true, 0.58, 0.78), Side(v, k, false, 0.58, 0.78) };
            string on = "";
            foreach (double d in s) { if (d > 0.36 && d < 0.5) return '?'; on += d >= 0.5 ? "1" : "0"; }
            if (on == "1011") return '6';
            if (on == "1001") return '5';
            if (on == "1101") return '9';
            if (on == "0101") return '3';
            if (on == "1111") return '8';
            return '?';
        }
    }

    public static class Names {
        // Fold characters OCR commonly mixes up.
        public static string Key(string s) {
            StringBuilder b = new StringBuilder();
            foreach (char c0 in s.ToLowerInvariant()) {
                char c = c0;
                if (c == '0' || c == '\u00f8') c = 'o';
                if (c == '1' || c == 'i' || c == '|') c = 'l';
                if (c == 'w') b.Append("vv");
                else if (c == 'm') b.Append("rn");
                else if (char.IsLetterOrDigit(c)) b.Append(c);
            }
            return b.ToString();
        }
        public static int Distance(string a, string b) {
            int[] p = new int[b.Length + 1];
            for (int j = 0; j <= b.Length; j++) p[j] = j;
            for (int i = 1; i <= a.Length; i++) {
                int diag = p[0]; p[0] = i;
                for (int j = 1; j <= b.Length; j++) {
                    int t = p[j];
                    p[j] = Math.Min(Math.Min(p[j] + 1, p[j - 1] + 1), diag + (a[i - 1] == b[j - 1] ? 0 : 1));
                    diag = t;
                }
            }
            return p[b.Length];
        }
        public static bool Partial(string a, string b) {
            return Math.Min(a.Length, b.Length) >= 4 && (a.Contains(b) || b.Contains(a));
        }
        public static int Allowed(string a, string b) {
            int n = Math.Min(a.Length, b.Length);
            return n < 5 ? 0 : Math.Max(1, n / 6);
        }
    }

    // Finds the standing box left of a name and says what color it is.
    public static class Boxes {
        public static bool IsThreat(string c) { return c == "grey" || c == "orange" || c == "yellow" || c == "red"; }
        public static bool IsSafe(string c) { return c == "green" || c == "blue" || c == "purple"; }

        static int Median(List<int> v) { v.Sort(); return v[v.Count / 2]; }
        static int[] MedianColor(List<Color> px) {
            List<int> r = new List<int>(), g = new List<int>(), b = new List<int>();
            foreach (Color c in px) { r.Add(c.R); g.Add(c.G); b.Add(c.B); }
            return new int[] { Median(r), Median(g), Median(b) };
        }
        static bool Differs(Color c, int[] bg) {
            return Math.Max(Math.Abs(c.R - bg[0]), Math.Max(Math.Abs(c.G - bg[1]), Math.Abs(c.B - bg[2]))) > 16;
        }

        static bool Plain(Bitmap img, int x, int from, int to) {
            int[] lo = { 255, 255, 255 }, hi = { 0, 0, 0 };
            for (int y = Math.Max(0, from); y <= Math.Min(img.Height - 1, to); y++) {
                Color p = img.GetPixel(x, y);
                lo[0] = Math.Min(lo[0], p.R); lo[1] = Math.Min(lo[1], p.G); lo[2] = Math.Min(lo[2], p.B);
                hi[0] = Math.Max(hi[0], p.R); hi[1] = Math.Max(hi[1], p.G); hi[2] = Math.Max(hi[2], p.B);
            }
            return Math.Max(hi[0] - lo[0], Math.Max(hi[1] - lo[1], hi[2] - lo[2])) <= 16;
        }

        // Every pilot's standing box sits in the same column and has the same size. The last box Classify found, and
        // the typical box of the list (from ClassifyAll), so a "box" that is out of line or the wrong size (a dim
        // smudge, part of a portrait, something behind the window) is not taken for a pilot.
        [ThreadStatic] static int lastX1, lastW, lastH;
        public static double MedX = -1, MedW = -1, MedH = -1;
        static bool LooksLikeTheOthers(int x1, int w, int h) {
            if (MedW < 0) return true; // too few boxes to compare with
            double tol = Math.Max(2, 0.22 * MedW);
            return Math.Abs(w - MedW) <= tol && Math.Abs(h - MedH) <= tol && Math.Abs(x1 - MedX) <= Math.Max(3, 0.35 * MedW);
        }
        static double MedianD(List<int> v) { v.Sort(); return v[v.Count / 2]; }
        // Letters with tails make the size estimate rough, so try a few sizes until a proper box fits.
        static string AnySize(Bitmap img, double nameLeft, double midY, double s, out double center, out int[] geom) {
            string first = null; double c = midY; geom = null;
            foreach (double f in new double[] { 1, 0.87, 0.75, 1.15, 1.3 }) {
                string r = Classify(img, nameLeft, midY, Math.Max(0.7, f * s), out c);
                if (r != "none" && r != "unclear") { center = c; geom = new int[] { lastX1, lastW, lastH }; return r; }
                if (first == null) first = r;
            }
            center = midY; return first;
        }
        public static string[] ClassifyAll(Bitmap img, double nameLeft, double[] mids, double s) {
            string[] r = new string[mids.Length]; int[][] g = new int[mids.Length][]; double skip;
            for (int i = 0; i < r.Length; i++) r[i] = AnySize(img, nameLeft, mids[i], s, out skip, out g[i]);
            // the typical box: by the boxes that have a clear color (grey is the color a misread most often gets)
            List<int> xs = new List<int>(), ws = new List<int>(), hs = new List<int>();
            for (int i = 0; i < r.Length; i++) if (g[i] != null && r[i] != "grey") { xs.Add(g[i][0]); ws.Add(g[i][1]); hs.Add(g[i][2]); }
            if (xs.Count < 3) { xs.Clear(); ws.Clear(); hs.Clear(); for (int i = 0; i < r.Length; i++) if (g[i] != null) { xs.Add(g[i][0]); ws.Add(g[i][1]); hs.Add(g[i][2]); } }
            if (xs.Count >= 3) { MedX = MedianD(xs); MedW = MedianD(ws); MedH = MedianD(hs); } else { MedX = MedW = MedH = -1; }
            for (int i = 0; i < r.Length; i++) if (g[i] != null && !LooksLikeTheOthers(g[i][0], g[i][1], g[i][2])) r[i] = "unclear";
            return r;
        }
        // Boxes whose name could not be read at all: returns "color@center" for each.
        public static string[] FindOrphans(Bitmap img, double nameLeft, double[] mids, double s) {
            List<double> seen = new List<double>(mids);
            List<string> r = new List<string>();
            if (mids.Length == 0) return r.ToArray(); // you are always in the list, so no names read means nothing to compare with
            // Only look inside the list: from one row above the first name to one row below the last. Below a short
            // list is empty window, and whatever happens in space behind a see-through window must not become a pilot.
            List<double> sorted = new List<double>(mids); sorted.Sort();
            double pitch = 16 * s;
            if (sorted.Count >= 2) { List<double> gaps = new List<double>(); for (int i = 1; i < sorted.Count; i++) gaps.Add(sorted[i] - sorted[i - 1]); gaps.Sort(); pitch = Math.Max(10 * s, Math.Min(30 * s, gaps[gaps.Count / 2])); }
            double from = Math.Max(5 * s, sorted[0] - 1.4 * pitch), to = Math.Min(img.Height - 4 * s, sorted[sorted.Count - 1] + 1.4 * pitch);
            for (double y = from; y < to; y += 2) {
                if (seen.Exists(delegate(double m) { return Math.Abs(m - y) < 8 * s; })) continue;
                double c; int[] g; string color = AnySize(img, nameLeft, y, s, out c, out g);
                if (color == "none" || color == "unclear" || seen.Exists(delegate(double m) { return Math.Abs(m - c) < 8 * s; })) continue;
                if (g != null && !LooksLikeTheOthers(g[0], g[1], g[2])) continue; // not a pilot's box
                seen.Add(c);
                r.Add(color + "@" + c.ToString(System.Globalization.CultureInfo.InvariantCulture));
            }
            return r.ToArray();
        }

        // nameLeft and midY are in screen pixels; s is the text size relative to EVE's default.
        // Returns a color, "none" for no box, or "unclear" for something that is not a box.
        public static string Classify(Bitmap img, double nameLeft, double midY, double s, out double center) {
            center = midY;
            int left = Math.Max(0, (int)(nameLeft - 22 * s)), mid = (int)Math.Round(midY);
            int half = (int)Math.Round(6 * s), tall = (int)Math.Round(7 * s);
            int top = Math.Max(0, mid - half), bottom = Math.Min(img.Height - 1, mid + half);
            if (bottom - top < 6) return "none";

            // The gap between box and name is the one column there that is plain from top to bottom.
            // A box column is not, because it also takes in background above and below the box.
            int right = -1, bestSpread = int.MaxValue; int[] bg = null;
            for (int x = Math.Min(img.Width - 1, (int)Math.Round(nameLeft + 1)); x >= Math.Max(left, (int)(nameLeft - 6 * s)); x--) {
                List<Color> col = new List<Color>();
                int[] lo = { 255, 255, 255 }, hi = { 0, 0, 0 };
                for (int y = Math.Max(0, mid - tall); y <= Math.Min(img.Height - 1, mid + tall); y++) {
                    Color p = img.GetPixel(x, y); col.Add(p);
                    lo[0] = Math.Min(lo[0], p.R); lo[1] = Math.Min(lo[1], p.G); lo[2] = Math.Min(lo[2], p.B);
                    hi[0] = Math.Max(hi[0], p.R); hi[1] = Math.Max(hi[1], p.G); hi[2] = Math.Max(hi[2], p.B);
                }
                int spread = Math.Max(hi[0] - lo[0], Math.Max(hi[1] - lo[1], hi[2] - lo[2]));
                if (spread < bestSpread) { bestSpread = spread; right = x; bg = MedianColor(col); }
            }
            if (bg == null || right - left < 6) return "none";
            int need = (int)Math.Ceiling(5 * s), x2 = -1, x1 = -1;
            for (int x = right; x >= left; x--) {
                int n = 0;
                for (int y = top; y <= bottom; y++) if (Differs(img.GetPixel(x, y), bg)) n++;
                if (n >= need) { if (x2 < 0) x2 = x; x1 = x; }
                else if (x2 >= 0) {
                    if (x2 - x1 + 1 >= 4 * s) break;
                    x2 = -1; // a thin line, such as the window edge
                }
            }
            if (x2 >= 0 && x2 - x1 + 1 < 4 * s) x2 = -1;
            if (x2 < 0) return "none";
            // EVE tints some rows, and the tint starts at the box's left edge. The untinted strip beyond it
            // also differs from the row's background, but unlike a box it is plain from top to bottom.
            if (x2 - x1 + 1 > 12 * s) {
                int cutAt = x1;
                while (cutAt < x2 && Plain(img, cutAt, mid - tall, mid + tall)) cutAt++;
                if (x2 - cutAt + 1 >= 4 * s) x1 = cutAt;
            }
            int width = x2 - x1 + 1, y1 = mid, y2 = mid;
            Func<int, bool> rowOn = delegate(int y) {
                if (y < 0 || y >= img.Height) return false;
                int n = 0;
                for (int x = x1; x <= x2; x++) if (Differs(img.GetPixel(x, y), bg)) n++;
                return n * 10 >= width * 6;
            };
            if (!rowOn(mid)) return "unclear";
            while (rowOn(y1 - 1) && mid - y1 < 12 * s) y1--;
            while (rowOn(y2 + 1) && y2 - mid < 12 * s) y2++;
            int height = y2 - y1 + 1; center = (y1 + y2) / 2.0;
            if (width < 6 * s || width > 18 * s || height < 6 * s || height > 18 * s || Math.Abs(width - height) > 3 * s) return "unclear";

            // Read the rim only: the middle holds a white star or minus sign.
            List<Color> rim = new List<Color>();
            for (int x = x1; x <= x2; x++) { rim.Add(img.GetPixel(x, y1)); rim.Add(img.GetPixel(x, y2)); }
            for (int y = y1 + 1; y < y2; y++) { rim.Add(img.GetPixel(x1, y)); rim.Add(img.GetPixel(x2, y)); }
            lastX1 = x1; lastW = width; lastH = height;
            int[] c = MedianColor(rim);
            // Boxes are see-through (about 60% solid), so take the background back out.
            double[] f = new double[3];
            for (int i = 0; i < 3; i++) f[i] = Math.Max(0, Math.Min(255, (c[i] - 0.4 * bg[i]) / 0.6));
            return Name(f[0], f[1], f[2]);
        }
        static string Name(double r, double g, double b) {
            double max = Math.Max(r, Math.Max(g, b)), min = Math.Min(r, Math.Min(g, b)), d = max - min;
            if (max < 55) return "unclear"; // too dark for a standing box: a shadow or a smudge, not a neutral's grey
            if (d / max < 0.28) return "grey";
            double h = max == r ? 60 * ((g - b) / d) : max == g ? 60 * ((b - r) / d + 2) : 60 * ((r - g) / d + 4);
            if (h < 0) h += 360;
            if (h < 12 || h >= 340) return "red";
            if (h < 38) return "orange";
            if (h < 70) return "yellow";
            if (h < 165) return "green";
            if (h < 260) return "blue";
            return "purple";
        }
    }

    public class Pilot {
        public string Name; public string Key; public DateTime LastSeen; public int Hits; public bool Confirmed;
        public string Color; public int ThreatHits; public int SafeHits; public bool Settled;
        public int BoxesBefore = -1; // how many standing boxes the list had just before this pilot appeared
    }

    public class Detector {
        public int ConfirmScans = 2;
        public int BaselineScans = 3;
        public double ForgetSeconds = 10;
        public double BlindSeconds = 10;
        public List<string> Ignore = new List<string>();
        public bool Blind, ReadFailing;
        public List<string> Misreads = new List<string>(); // this reading's names taken for misreads, for the log
        List<Pilot> pilots = new List<Pilot>();
        List<Pilot> gone = new List<Pilot>(); // pilots who dropped off the list in the last 2 minutes
        int scans, boxesBefore = -1;
        List<KeyValuePair<DateTime, int>> boxCounts = new List<KeyValuePair<DateTime, int>>(); // the last 10 seconds' box counts
        DateTime lastRead = DateTime.MinValue;

        public bool Ready { get { return scans >= BaselineScans; } }
        public void Reset() { pilots.Clear(); gone.Clear(); boxCounts.Clear(); scans = 0; boxesBefore = -1; Blind = false; lastRead = DateTime.MinValue; }

        // Feed one reading of the list. Returns newly arrived pilots whose box is a threat color.
        public Pilot[] Update(string[] names, string[] colors, DateTime now) {
            List<Pilot> arrived = new List<Pilot>(); Misreads.Clear();
            if (lastRead == DateTime.MinValue) lastRead = now;
            List<string> raw = new List<string>(), keys = new List<string>(), cols = new List<string>();
            for (int i = 0; i < names.Length; i++) {
                string k = Names.Key(names[i]);
                if (k.Length >= 3) { raw.Add(names[i].Trim()); keys.Add(k); cols.Add(colors[i]); }
                // A box with no readable name is still a pilot.
                else if (Boxes.IsThreat(colors[i]) || Boxes.IsSafe(colors[i])) { raw.Add("name not readable"); keys.Add("?"); cols.Add(colors[i]); }
            }
            // You are always in Local yourself, so an empty reading means the list is hidden.
            if (keys.Count == 0) {
                Blind = (now - lastRead).TotalSeconds >= BlindSeconds;
                return arrived.ToArray();
            }
            // Time spent unable to read must not count as pilots leaving.
            if ((now - lastRead).TotalSeconds > 3)
                foreach (Pilot p in pilots) p.LastSeen += now - lastRead;
            lastRead = now; Blind = false; scans++;

            // Pair closest names first, one to one, so "Miner 1" cannot hide "Miner 2".
            List<int[]> pairs = new List<int[]>();
            for (int i = 0; i < keys.Count; i++)
                for (int j = 0; j < pilots.Count; j++) {
                    int d = Names.Distance(keys[i], pilots[j].Key);
                    if (keys[i] == "?" || pilots[j].Key == "?") { if (cols[i] == pilots[j].Color) pairs.Add(new int[] { 200, i, j }); }
                    else if (d <= Names.Allowed(keys[i], pilots[j].Key)) pairs.Add(new int[] { d, i, j });
                    // OCR sometimes drops part of a name. Pairing is one to one and tries this last,
                    // so a real newcomer still shows up as an extra row.
                    else if (Names.Partial(keys[i], pilots[j].Key)) pairs.Add(new int[] { 100 + d, i, j });
                }
            pairs.Sort(delegate(int[] a, int[] b) { return a[0].CompareTo(b[0]); });
            bool[] usedN = new bool[keys.Count], usedP = new bool[pilots.Count];
            foreach (int[] m in pairs) {
                if (usedN[m[1]] || usedP[m[2]]) continue;
                usedN[m[1]] = usedP[m[2]] = true;
                Pilot p = pilots[m[2]];
                p.LastSeen = now; p.Hits++; See(p, cols[m[1]]);
                if (p.Key == "?") { p.Key = keys[m[1]]; p.Name = raw[m[1]]; }
            }
            for (int j = pilots.Count - 1; j >= 0; j--)
                if (!usedP[j] && (!pilots[j].Confirmed || (now - pilots[j].LastSeen).TotalSeconds > ForgetSeconds)) { if (pilots[j].Confirmed) gone.Add(pilots[j]); pilots.RemoveAt(j); }
            gone.RemoveAll(delegate(Pilot g) { return (now - g.LastSeen).TotalSeconds > 120; });
            // every pilot has a standing box, so the boxes count the pilots; misread names don't change that count
            int boxes = 0; foreach (string c in cols) if (Boxes.IsThreat(c) || Boxes.IsSafe(c)) boxes++;
            for (int i = 0; i < keys.Count; i++)
                if (!usedN[i]) {
                    Pilot p = new Pilot { Name = raw[i], Key = keys[i], LastSeen = now, Hits = 1, BoxesBefore = boxesBefore };
                    See(p, cols[i]); pilots.Add(p);
                }

            foreach (Pilot p in pilots) {
                if (scans <= BaselineScans) { p.Confirmed = p.Settled = true; continue; }
                if (p.Hits >= ConfirmScans) p.Confirmed = true;
                if (!p.Confirmed || p.Settled) continue;
                // No box or an unclear one stays undecided, in case the box is drawn late.
                if (p.SafeHits >= ConfirmScans) { p.Settled = true; continue; }
                // grey is the color a misread box most often gets, so a neutral has to be seen one time more
                if (p.ThreatHits < (p.Color == "grey" ? ConfirmScans + 1 : ConfirmScans)) continue;
                p.Settled = true;
                // A new name with no new box is someone already here, read differently: a pilot with the same color box
                // dropped off the list at the same time. A real arrival adds a box (or comes with a different color).
                Pilot same = null;
                if (p.BoxesBefore >= 0 && boxes <= p.BoxesBefore)
                    foreach (Pilot q in pilots) if (q != p && q.Confirmed && q.Color == p.Color && (now - q.LastSeen).TotalSeconds > 0.5) { same = q; break; }
                // or a name very like one that is missing from the list right now, or was in Local in the last 2 minutes,
                // with the same color
                if (same == null) {
                    List<Pilot> like = new List<Pilot>(gone);
                    foreach (Pilot q in pilots) if (q != p && q.Confirmed && (now - q.LastSeen).TotalSeconds > 0.5) like.Add(q);
                    foreach (Pilot g in like) if (g.Color == p.Color && g.Key != "?" && p.Key != "?" && Names.Distance(g.Key, p.Key) <= Math.Max(2, Math.Min(g.Key.Length, p.Key.Length) / 3)) { same = g; break; }
                }
                if (same != null) { Misreads.Add(p.Name + " (taken for " + same.Name + ")"); same.LastSeen = DateTime.MinValue; continue; }
                bool skip = false;
                foreach (string f in Ignore) {
                    string k = Names.Key(f);
                    if (k.Length >= 3 && Names.Distance(k, p.Key) == 0) skip = true;
                }
                if (!skip) arrived.Add(p);
            }
            // "before" is the most boxes seen in the last 10 seconds, so a row that drops out for a moment and comes
            // back isn't taken for a new box
            boxCounts.Add(new KeyValuePair<DateTime, int>(now, boxes));
            boxCounts.RemoveAll(delegate(KeyValuePair<DateTime, int> b) { return (now - b.Key).TotalSeconds > 10; });
            boxesBefore = 0; foreach (KeyValuePair<DateTime, int> b in boxCounts) boxesBefore = Math.Max(boxesBefore, b.Value);
            return arrived.ToArray();
        }
        static void See(Pilot p, string color) {
            p.Color = color;
            p.ThreatHits = Boxes.IsThreat(color) ? p.ThreatHits + 1 : 0;
            p.SafeHits = Boxes.IsSafe(color) ? p.SafeHits + 1 : 0;
        }
    }

    // Follows one combat site. Feed it readings; it returns what is worth telling the player.
    public class SiteTracker {
        public double StallSeconds = 180, GoneSeconds = 10;
        public int Wave, Waves, Left, Total;
        public bool Known, Finished, Stalled, Gone;
        // How long to doubt a new wave number: long when the hostile count says it is still the old wave.
        public double DoubtSeconds = 30, UnknownSeconds = 4;
        int[] pending; DateTime lastChange, lastSeen, lastCall; DateTime? doubt; bool stale;

        public void Reset() { Known = Finished = Stalled = Gone = false; pending = null; doubt = null; stale = false; }

        // The screen cannot be seen at all: stop every clock until it is back.
        public void Pause(DateTime now) {
            if (!Known) return;
            TimeSpan d = now - lastCall;
            lastChange += d; lastSeen += d; lastCall = now; pending = null; stale = true;
        }

        public string[] Update(int[] r, DateTime now) {
            List<string> say = new List<string>();
            double step = Known ? (now - lastCall).TotalSeconds : 0;
            lastCall = now;
            if (r == null) {
                pending = null;
                if (!Known) return say.ToArray();
                lastChange = lastChange.AddSeconds(step); // unseen time does not count as stalled
                if (!Gone && (now - lastSeen).TotalSeconds >= GoneSeconds) {
                    Gone = true;
                    // The game removes the panel when a site ends.
                    if (!Finished) say.Add(Wave == Waves ? "finished" : "gone");
                    Known = false;
                }
                return say.ToArray();
            }
            // Hostiles unreadable this time: keep the last count while the wave is the same.
            if (r[2] < 0 && Known && r[0] == Wave && r[1] == Waves) { r[2] = Left; r[3] = Total; }
            // Only trust a reading seen twice in a row.
            bool same = pending != null && pending[0] == r[0] && pending[1] == r[1] && pending[2] == r[2] && pending[3] == r[3];
            pending = r;
            lastSeen = now;
            if (!same) return say.ToArray();

            if (Known && r[1] == Waves && r[0] > Wave) {
                // A new wave brings new hostiles: a different total, or more left than before.
                bool fresh = r[2] >= 0 && Left >= 0 && (r[3] != Total || r[2] > Left);
                bool unknown = r[2] < 0 || Left < 0 || stale; // stale: kills may have gone unseen
                if (!fresh || r[0] > Wave + 1) {
                    if (doubt == null) doubt = now;
                    if ((now - doubt.Value).TotalSeconds < (unknown && r[0] == Wave + 1 ? UnknownSeconds : DoubtSeconds)) {
                        r = new int[] { Wave, Waves, r[2] < 0 ? Left : r[2], r[2] < 0 ? Total : r[3] };
                    }
                }
            } else doubt = null;
            if (Known && r[0] > Wave) doubt = null;

            if (!Known || r[1] != Waves || r[0] < Wave) {
                Finished = false; Stalled = false; lastChange = now; // first look, or a different site
            } else if (r[0] != Wave || r[2] != Left || r[3] != Total) {
                lastChange = now; Stalled = false;
                if (r[0] > Wave) say.Add("wave");
            }
            Known = true; Gone = false;
            if (doubt == null) stale = false;
            Wave = r[0]; Waves = r[1]; Left = r[2]; Total = r[3];
            if (Wave == Waves && Left == 0) {
                if (!Finished) { Finished = true; say.Add("finished"); }
            } else {
                Finished = false;
                if (!Stalled && (now - lastChange).TotalSeconds >= StallSeconds) { Stalled = true; say.Add("stalled"); }
            }
            return say.ToArray();
        }
    }

    public class RegionPicker : Form {
        Point start; bool drag; public Rectangle Picked;
        public RegionPicker() {
            AutoScaleMode = AutoScaleMode.None;
            FormBorderStyle = FormBorderStyle.None; StartPosition = FormStartPosition.Manual;
            Bounds = SystemInformation.VirtualScreen; TopMost = true; ShowInTaskbar = false;
            BackColor = Color.Black; Opacity = 0.4; Cursor = Cursors.Cross; DoubleBuffered = true; KeyPreview = true;
        }
        protected override void OnShown(EventArgs e) { base.OnShown(e); Bounds = SystemInformation.VirtualScreen; Activate(); }
        protected override void OnKeyDown(KeyEventArgs e) { if (e.KeyCode == Keys.Escape) DialogResult = DialogResult.Cancel; }
        Rectangle Current() {
            Point p = Cursor.Position;
            return Rectangle.FromLTRB(Math.Min(p.X, start.X), Math.Min(p.Y, start.Y), Math.Max(p.X, start.X), Math.Max(p.Y, start.Y));
        }
        protected override void OnMouseDown(MouseEventArgs e) { start = Cursor.Position; drag = true; }
        protected override void OnMouseMove(MouseEventArgs e) { if (drag) { Picked = Current(); Invalidate(); } }
        protected override void OnMouseUp(MouseEventArgs e) {
            if (!drag) return;
            drag = false; Picked = Current();
            DialogResult = (Picked.Width >= 40 && Picked.Height >= 15) ? DialogResult.OK : DialogResult.Cancel;
        }
        protected override void OnPaint(PaintEventArgs e) {
            if (!drag) return;
            Rectangle r = Picked; r.Offset(-Left, -Top);
            using (SolidBrush b = new SolidBrush(Color.SteelBlue)) e.Graphics.FillRectangle(b, r);
            using (Pen p = new Pen(Color.White, 3)) e.Graphics.DrawRectangle(p, r);
        }
    }
}
'@

$null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime]
$null = [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Foundation, ContentType = WindowsRuntime]

$script:AsTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
} | Select-Object -First 1

function Wait-WinRt($Operation, [type]$ResultType) {
    $task = $script:AsTask.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
    if (-not $task.Wait(5000)) { throw 'Text recognition timed out' }
    $task.Result
}

$script:Ocr = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()

# Returns every word on the picture with its position in screen pixels.
function Read-ScreenWords([System.Drawing.Bitmap]$Image) {
    if ($null -eq $script:Ocr) { throw 'Windows text recognition is not available. Add an English language pack in Windows Settings.' }
    $big = [LocalWatch.Imaging]::Prepare($Image, [int][Windows.Media.Ocr.OcrEngine]::MaxImageDimension)
    $ms = New-Object System.IO.MemoryStream
    try {
        $big.Save($ms, [System.Drawing.Imaging.ImageFormat]::Bmp)
        $ms.Position = 0
        $ras = [System.IO.WindowsRuntimeStreamExtensions]::AsRandomAccessStream($ms)
        $decoder = Wait-WinRt ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($ras)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $soft = Wait-WinRt ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $result = Wait-WinRt ($script:Ocr.RecognizeAsync($soft)) ([Windows.Media.Ocr.OcrResult])
        $soft.Dispose()
        $zoom = $big.Width / $Image.Width
        # With few names, Windows may decide the text is tilted and report positions from a straightened picture.
        # Turn them back around the center to get real positions.
        $angle = 0.0; if ($null -ne $result.TextAngle) { $angle = [double]$result.TextAngle * [Math]::PI / 180 }
        $cos = [Math]::Cos($angle); $sin = [Math]::Sin($angle); $cx = $big.Width / 2; $cy = $big.Height / 2
        foreach ($line in $result.Lines) { foreach ($w in $line.Words) {
            $b = $w.BoundingRect; $dx = $b.X - $cx; $dy = $b.Y + $b.Height / 2 - $cy
            $x = $cx + $dx * $cos - $dy * $sin
            [pscustomobject]@{ X = $x / $zoom; End = ($x + $b.Width * $cos) / $zoom; H = $b.Height / $zoom; Mid = ($cy + $dx * $sin + $dy * $cos) / $zoom; Text = $w.Text }
        } }
    } finally { $big.Dispose(); $ms.Dispose() }
}

function ConvertTo-Count([string]$Text) {
    $s = $Text -creplace '[OoQ]', '0' -creplace '[Il|]', '1' -creplace '[Ss]', '5' -creplace 'B', '8'
    if ($s -match '^\D*(\d{1,3})/(\d{1,3})\D*$' -and [int]$Matches[1] -le [int]$Matches[2]) { "$([int]$Matches[1])/$([int]$Matches[2])" }
}

# Windows skips a very short piece of text such as "2/7" on its own, but reads it as part of a longer number.
# So copy the number right behind some drawn digits, read that, and take the digits off again.
function Read-ShortCount([System.Drawing.Bitmap]$Image, [double]$After, [double]$Mid, [double]$Height) {
    $top = [Math]::Max(0, [int]($Mid - 0.9 * $Height)); $h = [Math]::Min($Image.Height - $top, [int](1.8 * $Height))
    $ink = [LocalWatch.Imaging]::FindInk($Image, [int]($After + 0.5 * $Height), $top, $h, [int](0.7 * $Height))
    if ($null -eq $ink) { return }
    $x = [Math]::Max(0, $ink[0] - 1); $w = [Math]::Min($Image.Width, $ink[1] + 2) - $x
    $font = New-Object System.Drawing.Font('Arial', [single](1.3 * $Height), [System.Drawing.GraphicsUnit]::Pixel)
    $exact = [System.Drawing.StringFormat]::GenericTypographic
    try {
        foreach ($try in @('88', '^88'), @('100/', '^100[/!1]')) {
            $strip = New-Object System.Drawing.Bitmap ([int]($w + 8 * $Height)), ([int](4 * $Height))
            $g = [System.Drawing.Graphics]::FromImage($strip)
            try {
                $g.Clear([System.Drawing.Color]::FromArgb($ink[2], $ink[3], $ink[4])); $g.TextRenderingHint = 'AntiAliasGridFit'
                $pw = [int]$g.MeasureString($try[0], $font, 1000, $exact).Width; $y = [int]$Height
                $g.DrawString($try[0], $font, [System.Drawing.Brushes]::LightGray, [single]$Height, [single]($y + $Mid - $top - 0.8 * $Height), $exact)
                $to = New-Object System.Drawing.Rectangle ([int]$Height + $pw + 1), $y, $w, $h
                $g.DrawImage($Image, $to, (New-Object System.Drawing.Rectangle $x, $top, $w, $h), [System.Drawing.GraphicsUnit]::Pixel)
                $text = (@(Read-ScreenWords $strip | Sort-Object X | ForEach-Object { $_.Text }) -join '') -creplace '[Ss]', '5' -creplace 'g', '9' -creplace '[OoQ]', '0'
            } finally { $g.Dispose(); $strip.Dispose() }
            if ($text -match $try[1]) { $c = ConvertTo-Count ($text -replace $try[1]); if ($c) { return $c } }
        }
    } finally { $font.Dispose() }
}
# Finds "Current Wave 1/6" and "Hostiles remaining 7/7" on the site panel.
# Null when the panel is not there. A number that is there but cannot be read is -1.
function Read-SitePanel([System.Drawing.Bitmap]$Image) {
    $words = @(Read-ScreenWords $Image)
    $found = 0
    $values = foreach ($pattern in '^wave', '^(hosti|remain)') {
        $label = $words | Where-Object { $_.Text -match $pattern } | Sort-Object X | Select-Object -Last 1
        $count = $null
        if ($label) {
            $found++
            $count = ConvertTo-Count ((@($words | Where-Object { $_.X -gt $label.End -and [Math]::Abs($_.Mid - $label.Mid) -lt 0.8 * $label.H } | Sort-Object X) | ForEach-Object { $_.Text }) -join '')
            if (-not $count) {
                $row = @($words | Where-Object { [Math]::Abs($_.Mid - $label.Mid) -lt 0.8 * $label.H -and $_.X -le $label.X })
                $count = Read-ShortCount $Image $label.End $label.Mid (($row | Measure-Object H -Minimum).Minimum)
            }
        }        if ($count) {
            $top = [Math]::Max(0, [int]($label.Mid - 0.9 * $label.H)); $tall = [int](1.8 * $label.H)
            $ink = [LocalWatch.Imaging]::FindInk($Image, [int]($label.End + 0.5 * $label.H), $top, [Math]::Min($tall, $Image.Height - $top), [int](0.7 * $label.H))
            if ($ink) { $count = [LocalWatch.Digits]::Check($Image, $ink[0], $ink[1], $top, $tall, $count); if ($count) { $count = ConvertTo-Count $count } }
        }
        if ($count) { [int[]]($count -split '/') } else { -1; -1 }
    }
    if ($found -eq 0) { return }
    if ($values[0] -eq 0) { $values[0] = $values[1] = -1 }
    [pscustomobject]@{ Wave = $values[0]; Waves = $values[1]; Left = $values[2]; Total = $values[3] }
}
# Returns the names, their box colors, whether the list runs past the bottom of the area,
# and whether the area leaves room for the boxes.
function Read-PilotList([System.Drawing.Bitmap]$Image) {
    $words = @(Read-ScreenWords $Image)
    $names = @(); $colors = @(); $room = $true; $full = $false
    # The star or minus inside a box can be read as a stray character of any height, so measure real words only.
    $real = @($words | Where-Object { $_.Text -match '[A-Za-z0-9]{2}' })
    if ($real.Count -gt 0) {
        $heights = @($real | ForEach-Object { $_.H } | Sort-Object)
        $textH = $heights[[int][Math]::Floor($heights.Count / 2)]
        # Windows sometimes splits one name into two "lines", so rebuild rows from word positions.
        $rows = New-Object System.Collections.ArrayList
        foreach ($w in @($words | Sort-Object { $_.Text.Length } -Descending)) {
            $row = $null
            foreach ($r in $rows) { if ([Math]::Abs($w.Mid - $r.Mid) -lt 0.6 * $textH) { $row = $r; break } }
            if ($row) { $row.Words += $w } else { $null = $rows.Add([pscustomobject]@{ Mid = $w.Mid; Words = @($w) }) }
        }
        $rows = @($rows | Sort-Object Mid)
        foreach ($r in $rows) { $r.Words = @($r.Words | Sort-Object X) }
        # Names all start in one column. Try each likely column and keep the one with real boxes beside it.
        # The second word only counts when it is close enough for the first to be a misread box.
        $starts = @(foreach ($r in $rows) {
            $first = $null
            foreach ($w in @($r.Words | Where-Object { $_.Text -match '[A-Za-z0-9]' } | Select-Object -First 2)) {
                if ($null -eq $first) { $first = $w.X; $w.X } elseif ($w.X - $first -lt 1.8 * $textH) { $w.X }
            }
        })
        $best = $null
        foreach ($x in @($starts | Sort-Object { [Math]::Round($_ / 3) } -Unique)) {
            $near = @($starts | Where-Object { [Math]::Abs($_ - $x) -le 0.25 * $textH } | Sort-Object)
            $col = $near[[int][Math]::Floor($near.Count / 2)]
            $size = [Math]::Max(0.7, $textH / 10)
                $found = [LocalWatch.Boxes]::ClassifyAll($Image, $col, [double[]]@($rows | ForEach-Object { $_.Mid }), $size)
                $bad = @($found | Where-Object { $_ -eq 'unclear' }).Count
                $score = $near.Count + 3 * @($found | Where-Object { $_ -ne 'none' -and $_ -ne 'unclear' }).Count - $bad
                if ($null -eq $best -or $score -gt $best.Score) { $best = [pscustomobject]@{ Score = $score; Left = $col; Size = $size; Colors = $found } }
        }
        if ($best) {
            # measure the boxes again for the column that was picked, so the typical box size is that column's
            $best.Colors = [LocalWatch.Boxes]::ClassifyAll($Image, $best.Left, [double[]]@($rows | ForEach-Object { $_.Mid }), $best.Size)
            $room = $best.Left -ge 1.3 * $textH; $list = @()
            for ($i = 0; $i -lt $rows.Count; $i++) {
                # Drop whatever was read inside the box itself.
                $keep = @($rows[$i].Words | Where-Object { $_.End -gt $best.Left + 1 } | ForEach-Object { $_.Text })
                if ($keep.Count -eq 0) { continue }
                $list += [pscustomobject]@{ Mid = $rows[$i].Mid; Name = $keep -join ' '; Color = $best.Colors[$i] }
            }
            foreach ($o in [LocalWatch.Boxes]::FindOrphans($Image, $best.Left, [double[]]@($list | ForEach-Object { $_.Mid }), $best.Size)) {
                $c, $y = $o -split '@'
                $list += [pscustomobject]@{ Mid = [double]::Parse($y, [Globalization.CultureInfo]::InvariantCulture); Name = '?'; Color = $c }
            }
            $list = @($list | Sort-Object Mid)
            $names = @($list | ForEach-Object { $_.Name }); $colors = @($list | ForEach-Object { $_.Color })
        }
        $full = ($Image.Height - $rows[-1].Mid) -lt 1.5 * $textH
    }
    [pscustomobject]@{ Names = [string[]]$names; Colors = [string[]]$colors; BoxRoom = $room; Full = $full }
}
