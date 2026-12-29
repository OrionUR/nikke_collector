using System;
using System.Collections.Generic;
using System.Drawing;

namespace NikkeCollector
{
    // Work only in the normalized game viewport. Do not search the reward or synchronizer panels.
    public static class LevelVision
    {
        private static double Fill(Glyph glyph, int x0, int y0, int x1, int y1)
        {
            int count = 0;
            for (int y = y0; y < y1; y++)
                for (int x = x0; x < x1; x++)
                    if (glyph.Shape[12 * y + x] == '1') count++;
            return (double)count / ((x1 - x0) * (y1 - y0));
        }

        // Narrow 1s have a long stem and a short cap. Normalizing them to 12x16
        // without an aspect check can turn them into a seven-segment 3.
        public static char LevelDigit(Glyph glyph)
        {
            double aspect = (double)glyph.Bounds.Width / glyph.Bounds.Height;
            if (aspect >= 0.23 && aspect <= 0.57)
                return Fill(glyph, 6, 4, 12, 16) >= .55 && Fill(glyph, 0, 5, 4, 15) < .15 &&
                    Fill(glyph, 0, 0, 5, 5) > .12 ? '1' : '?';
            if (aspect < .68 || aspect > 1.45 || Fill(glyph, 3, 3, 8, 6) > .45 ||
                Fill(glyph, 3, 10, 8, 13) > .45) return '?';
            char digit = Glyphs.ReadSegmentDigit(glyph);
            if (digit == '2' || digit == '3')
            {
                // Require a clear top, bar, bottom, and the correct lower stem.
                if (Fill(glyph, 3, 0, 9, 3) < .32 || Fill(glyph, 3, 6, 9, 10) < .28 ||
                    Fill(glyph, 3, 13, 9, 16) < .32 || Fill(glyph, 0, 3, 3, 6) > .15 ||
                    Fill(glyph, 9, 3, 12, 6) < .3) return '?';
                double left = Fill(glyph, 0, 10, 3, 13), right = Fill(glyph, 9, 10, 12, 13);
                if (digit == '2' ? left < .3 || right > .15 : right < .3 || left > .15) return '?';
            }
            return digit;
        }

        public static int OutpostLevel(Bitmap image, int threshold)
        {
            // The blue title carries an LV. prefix. The right-hand REWARD LV. is unrelated.
            Glyph[] prefix = Glyphs.Segment(image, new Rectangle(978, 215, 65, 45), GlyphInk.White, threshold);
            if (prefix.Length < 2 || prefix.Length > 3) return 0;
            Rectangle first = prefix[0].Bounds, dot = prefix[prefix.Length - 1].Bounds;
            Rectangle letters = prefix[prefix.Length - 2].Bounds;
            if (Math.Abs(first.Left - 989) > 3 || Math.Abs(first.Top - 225) > 3 || first.Height < 22 ||
                Math.Abs(letters.Right - 1033) > 4 || letters.Height < 22 || dot.Width > 7 || dot.Height > 7 ||
                Math.Abs(dot.Left - 1036) > 3 || Math.Abs(dot.Top - 247) > 3) return 0;
            Glyph[] digits = Glyphs.Segment(image, new Rectangle(1043, 215, 132, 45), GlyphInk.White, threshold);
            if (digits.Length < 3 || digits.Length > 4 || Math.Abs(digits[0].Bounds.Left - 1047) > 3) return 0;
            Color blue = image.GetPixel(digits.Length == 4 ? 1169 : 1135, 230);
            if (blue.B < 150 || blue.B - blue.R < 80) return 0;
            int level = 0, right = 1043;
            foreach (Glyph glyph in digits)
            {
                Rectangle b = glyph.Bounds;
                if (b.Height < 21 || b.Height > 28 || Math.Abs(b.Top - 226) > 3 || b.Left - right > 9) return 0;
                char digit = LevelDigit(glyph);
                if (digit == '?' || (level == 0 && digit == '0')) return 0;
                level = level * 10 + digit - '0';
                right = b.Right;
            }
            return level;
        }

        public static char RateUnit(Glyph slash, Glyph unit)
        {
            Rectangle a = slash.Bounds, b = unit.Bounds;
            if (a.Width < 3 || a.Width > 8 || a.Height < 15 || a.Height > 23 ||
                b.Width < 5 || b.Width > 12 || b.Height < 13 || b.Height > 20 ||
                b.Left - a.Right > 6 || Math.Abs(a.Top - b.Top) > 3 ||
                Fill(slash, 6, 0, 12, 5) < .24 || Fill(slash, 0, 11, 6, 16) < .24 ||
                Fill(slash, 0, 0, 4, 4) > .16 || Fill(slash, 8, 12, 12, 16) > .16 ||
                Fill(unit, 0, 1, 3, 15) < .60 || Fill(unit, 9, 1, 12, 15) < .60) return '?';
            double center = Fill(unit, 4, 6, 8, 10), lower = Fill(unit, 4, 10, 8, 15);
            if (center >= .55 && lower >= .25 && b.Width >= 8) return 'M';
            if (center >= .20 && lower < .10 && Fill(unit, 4, 1, 8, 6) < .12 && b.Width <= 8) return 'H';
            return '?';
        }

        // Group dark connected components within the skill panel. A layout must contain
        // all three icons and their own level badges at the same threshold.
        private static List<Rectangle> Components(byte[] pixels, Rectangle region, int threshold)
        {
            int w = region.Width, h = region.Height;
            var dark = new bool[w * h];
            var queue = new int[dark.Length];
            var boxes = new List<Rectangle>();
            for (int i = 0; i < dark.Length; i++)
            {
                int p = 4 * i;
                dark[i] = (77 * pixels[p + 2] + 150 * pixels[p + 1] + 29 * pixels[p]) < 256 * threshold;
            }
            for (int start = 0; start < dark.Length; start++)
            {
                if (!dark[start]) continue;
                int left = w, right = 0, top = h, bottom = 0, count = 1;
                queue[0] = start;
                dark[start] = false;
                for (int i = 0; i < count; i++)
                {
                    int pos = queue[i], x = pos % w, y = pos / w;
                    left = Math.Min(left, x); right = Math.Max(right, x);
                    top = Math.Min(top, y); bottom = Math.Max(bottom, y);
                    if (x > 0) Visit(dark, queue, ref count, pos - 1);
                    if (x + 1 < w) Visit(dark, queue, ref count, pos + 1);
                    if (y > 0) Visit(dark, queue, ref count, pos - w);
                    if (y + 1 < h) Visit(dark, queue, ref count, pos + w);
                }
                int width = right - left + 1, height = bottom - top + 1;
                if (width >= 32 && height >= 26 && count >= width * height * .28 && count <= width * height * .86)
                    boxes.Add(new Rectangle(region.X + left, region.Y + top, width, height));
            }
            return boxes;
        }

        private static void Visit(bool[] dark, int[] queue, ref int count, int index)
        {
            if (!dark[index]) return;
            dark[index] = false;
            queue[count++] = index;
        }

        private static Point Center(Rectangle box)
        {
            return new Point(box.X + box.Width / 2, box.Y + box.Height / 2);
        }

        private static Rectangle[] Match(List<Rectangle> boxes, int offset)
        {
            var badges = new Rectangle[3];
            var origins = new Point[] { new Point(2206, 1051), new Point(2206, 1156), new Point(2369, 1115) };
            for (int i = 0; i < origins.Length; i++)
            {
                bool large = i == 2;
                foreach (Rectangle icon in boxes)
                {
                    Point p = Center(icon);
                    if (Math.Abs(p.X - origins[i].X) > 58 || Math.Abs(p.Y - origins[i].Y - offset) > 48 ||
                        Math.Abs(icon.Width - (large ? 148 : 104)) > 15 ||
                        Math.Abs(icon.Height - (large ? 121 : 88)) > 14) continue;
                    foreach (Rectangle badge in boxes)
                    {
                        Point q = Center(badge);
                        if (Math.Abs(badge.Width - (large ? 66 : 40)) > 8 ||
                            Math.Abs(badge.Height - (large ? 53 : 33)) > 7 ||
                            Math.Abs(q.X - p.X - (large ? 47 : 38)) > 9 ||
                            Math.Abs(q.Y - p.Y - (large ? 52 : 44)) > 9) continue;
                        if (!badges[i].IsEmpty) return null;
                        badges[i] = badge;
                    }
                }
                if (badges[i].IsEmpty) return null;
            }
            Point a = Center(badges[0]), b = Center(badges[1]), c = Center(badges[2]);
            if (Math.Abs(a.X - b.X) > 10 || Math.Abs(b.Y - a.Y - 105) > 12 ||
                Math.Abs(c.X - a.X - 172) > 14 || Math.Abs(c.Y - a.Y - 72) > 12) return null;
            return badges;
        }

        public static Rectangle[] LocateSkills(Bitmap image, int offset, out int[] thresholds)
        {
            Rectangle area = new Rectangle(2080, 950 + offset, 450, 345);
            byte[] pixels = Raster.ReadPixels(image, area);
            Rectangle[] selected = null;
            var found = new List<int>();
            thresholds = new int[0];
            foreach (int t in new int[] { 136, 140, 145, 150, 155 })
            {
                var set = Match(Components(pixels, area, t), offset);
                if (set == null) continue;
                found.Add(t);
                if (selected == null) selected = set;
                else for (int i = 0; i < set.Length; i++)
                {
                    Point a = Center(set[i]), b = Center(selected[i]);
                    int limit = Math.Min(set[i].Height, selected[i].Height) / 5;
                    if (Math.Abs(a.X - b.X) > limit || Math.Abs(a.Y - b.Y) > limit ||
                        Math.Abs(set[i].Width - selected[i].Width) > limit ||
                        Math.Abs(set[i].Height - selected[i].Height) > limit) return null;
                }
                if (t == 136) break;
            }
            thresholds = found.ToArray();
            if (found.Count == 0 || (found[0] != 136 && found.Count < 2)) return null;
            var result = new Rectangle[3];
            for (int i = 0; i < 3; i++)
            {
                Point center = Center(selected[i]);
                int width = i == 2 ? 47 : 30, height = i == 2 ? 25 : 19;
                result[i] = new Rectangle(center.X - width / 2, center.Y - height / 2, width, height);
            }
            return result;
        }
    }
}
