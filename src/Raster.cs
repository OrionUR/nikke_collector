using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

namespace NikkeCollector
{
    public enum Ink
    {
        Original,
        Light,
        Dark,
        SoftDark
    }

    public static class Raster
    {
        public static bool HasRosterCard(Bitmap source, int x, int y)
        {
            byte[] pixels = ReadPixels(source, new Rectangle(x, y, 34, 35));
            int colored = 0, dark = 0;
            for (int i = 0; i < pixels.Length; i += 4)
            {
                int blue = pixels[i], green = pixels[i + 1], red = pixels[i + 2];
                int lightest = Math.Max(red, Math.Max(green, blue));
                int darkest = Math.Min(red, Math.Min(green, blue));
                if (lightest - darkest > 65)
                    colored++;
                if (lightest < 125)
                    dark++;
            }
            return colored >= 45 && dark >= 60;
        }

        public static byte[] OcrPixels(Bitmap source, Rectangle area, int scale, Ink ink)
        {
            if (area.Width < 1 || area.Height < 1 || !new Rectangle(Point.Empty, source.Size).Contains(area))
                throw new ArgumentOutOfRangeException("area");
            int width = area.Width * scale;
            int height = area.Height * scale;
            using (Bitmap crop = new Bitmap(width, height, PixelFormat.Format32bppRgb))
            {
                using (Graphics graphics = Graphics.FromImage(crop))
                {
                    graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
                    graphics.DrawImage(source, new Rectangle(0, 0, width, height), area, GraphicsUnit.Pixel);
                }
                byte[] pixels = ReadPixels(crop, new Rectangle(0, 0, width, height));
                if (ink != Ink.Original)
                {
                    for (int index = 0; index < pixels.Length; index += 4)
                    {
                        int blue = pixels[index];
                        int green = pixels[index + 1];
                        int red = pixels[index + 2];
                        int luminance = (77 * red + 150 * green + 29 * blue) >> 8;
                        bool isInk;
                        switch (ink)
                        {
                            case Ink.Light: isInk = luminance >= 185; break;
                            case Ink.Dark: isInk = luminance <= 118; break;
                            default: isInk = luminance <= 178; break;
                        }
                        int gray = isInk ? 0 : 255;
                        pixels[index] = pixels[index + 1] = pixels[index + 2] = (byte)gray;
                    }
                }
                return pixels;
            }
        }

        public static byte[] ReadPixels(Bitmap source, Rectangle area)
        {
            BitmapData data = source.LockBits(area, ImageLockMode.ReadOnly, PixelFormat.Format32bppRgb);
            try
            {
                int rowSize = area.Width * 4;
                byte[] pixels = new byte[rowSize * area.Height];
                for (int y = 0; y < area.Height; y++)
                    Marshal.Copy(IntPtr.Add(data.Scan0, y * data.Stride), pixels, y * rowSize, rowSize);
                return pixels;
            }
            finally
            {
                source.UnlockBits(data);
            }
        }

        // Small fixed-size labels (MAX and the hour badge) often merge into
        // one connected component. Compare their luminance at native scale.
        public static byte[] LabelLuma(Bitmap image, Rectangle area)
        {
            byte[] pixels = ReadPixels(image, area);
            byte[] result = new byte[pixels.Length / 4];
            for (int i = 0; i < result.Length; i++)
                result[i] = (byte)((77 * pixels[i * 4 + 2] + 150 * pixels[i * 4 + 1] + 29 * pixels[i * 4]) >> 8);
            return result;
        }

        // Keep the width and the distribution of ink, independent of strip colour
        // and the horizontal shift caused by different lengths of percentage.
        public static byte[] TextMark(Bitmap image, Rectangle area, bool lightLetters)
        {
            const int columns = 80, rows = 12;
            byte[] pixels = LabelLuma(image, area);
            int left = area.Width, right = -1, top = area.Height, bottom = -1;
            for (int y = 0; y < area.Height; y++)
                for (int x = 0; x < area.Width; x++)
                {
                    int i = y * area.Width + x;
                    int contrast = lightLetters ? pixels[i] - 78 : 201 - pixels[i];
                    pixels[i] = (byte)Math.Max(0, Math.Min(255, contrast * 2));
                    if (contrast < 58) continue;
                    left = Math.Min(x, left);
                    right = Math.Max(x, right);
                    top = Math.Min(y, top);
                    bottom = Math.Max(y, bottom);
                }
            int w = right - left + 1, h = bottom - top + 1;
            if (w < 50 || w > 190 || h < 13 || h > 48 || left < 1 || right >= area.Width - 1)
                return null;
            byte[] mark = new byte[3 + columns * rows];
            mark[0] = (byte)w;
            mark[1] = (byte)h;
            mark[2] = (byte)left;
            for (int y = 0; y < rows; y++)
                for (int x = 0; x < columns; x++)
                {
                    int total = 0, count = 0;
                    for (int yy = y * h / rows; yy < ((y + 1) * h + rows - 1) / rows; yy++)
                        for (int xx = x * w / columns; xx < ((x + 1) * w + columns - 1) / columns; xx++)
                        {
                            total += pixels[(top + yy) * area.Width + left + xx];
                            count++;
                        }
                    mark[3 + y * columns + x] = (byte)(total / count);
                }
            return mark;
        }

        public static double TextMarkDistance(byte[] observed, byte[] sample, int horizontalTolerance)
        {
            if (observed == null || observed.Length != sample.Length ||
                Math.Abs(observed[0] - sample[0]) > 4 || Math.Abs(observed[1] - sample[1]) > 4 ||
                Math.Abs(observed[2] - sample[2]) > horizontalTolerance) return 1;
            long sum = 0;
            for (int i = 3; i < sample.Length; i++)
            {
                int d = observed[i] - sample[i];
                sum += d * d;
            }
            return Math.Sqrt((double)sum / (sample.Length - 3)) / 255.0;
        }

        public static double LabelDistance(Bitmap image, Rectangle area, byte[] sample)
        {
            if (sample.Length != area.Height * area.Width) throw new ArgumentException("Label dimensions");
            Rectangle search = area;
            search.Inflate(2, 2);
            byte[] observed = LabelLuma(image, search);
            long best = long.MaxValue;
            for (int dy = 0; dy <= 4; dy++)
                for (int dx = 0; dx <= 4; dx++)
                {
                    long error = 0;
                    for (int y = 0; y < area.Height && error < best; y++)
                        for (int x = 0; x < area.Width; x++)
                        {
                            int diff = observed[(dy + y) * search.Width + dx + x] - sample[y * area.Width + x];
                            error += diff * diff;
                        }
                    best = Math.Min(best, error);
                }
            return Math.Sqrt((double)best / sample.Length) / 255.0;
        }

        public static int CountGold(Bitmap source, Rectangle area)
        {
            int count = 0;
            byte[] pixels = ReadPixels(source, area);
            for (int i = 0; i < pixels.Length; i += 4)
            {
                int blue = pixels[i], green = pixels[i + 1], red = pixels[i + 2];
                if (red >= 195 && green >= 120 && red - green >= 19 && green - blue >= 58)
                    count++;
            }
            return count;
        }

        public static Bitmap Straighten(Bitmap source, Rectangle area, int rise)
        {
            Bitmap result = new Bitmap(area.Width, area.Height + rise, PixelFormat.Format32bppRgb);
            using (Graphics graphics = Graphics.FromImage(result))
            {
                graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
                Point[] corners = { Point.Empty, new Point(area.Width, rise), new Point(0, area.Height) };
                graphics.DrawImage(source, corners, area, GraphicsUnit.Pixel);
            }
            return result;
        }

        public static Bitmap AddNameContext(Bitmap label, double verticalScale)
        {
            Bitmap result = new Bitmap(285, 122, PixelFormat.Format32bppRgb);
            using (Graphics graphics = Graphics.FromImage(result))
            using (Font font = new Font("Microsoft YaHei UI", 34, FontStyle.Regular, GraphicsUnit.Pixel))
            {
                graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
                graphics.Clear(Color.FromArgb(64, 64, 64));
                graphics.DrawString("\u89D2\u8272", font, Brushes.White, 6, 29);
                int height = (int)Math.Round(label.Height * verticalScale);
                graphics.DrawImage(label, new Rectangle(89, (104 - height) / 2, label.Width, height));
            }
            return result;
        }

        public static Rectangle GetSearchTextBounds(Bitmap source)
        {
            Rectangle field = new Rectangle(994, 400, 440, 38);
            byte[] pixels = ReadPixels(source, field);
            int left = field.Width, right = -1;
            for (int x = 0; x < field.Width; x++)
            {
                int dark = 0;
                for (int y = 0; y < field.Height; y++)
                {
                    if (pixels[(y * field.Width + x) * 4 + 1] < 142)
                        dark++;
                }
                if (dark >= 3)
                {
                    left = Math.Min(left, x);
                    right = x;
                }
            }
            return right < left || left == 0 || right == field.Width - 1
                ? Rectangle.Empty
                : new Rectangle(field.X + left, field.Y, right - left + 1, field.Height);
        }

        public static Bitmap AddSearchTextContext(Bitmap source, Rectangle query, bool latin, out Rectangle placedQuery)
        {
            string prefix = latin ? "CODE" : "\u89D2\u8272";
            string suffix = latin ? "END" : "\u8D44\u6599";
            int queryX = prefix.Length * (latin ? 20 : 27) + 4;
            int suffixX = queryX + query.Width + 1;
            placedQuery = new Rectangle(queryX, 7, query.Width, query.Height);
            Bitmap result = new Bitmap(suffixX + suffix.Length * 27 + 3, 52, PixelFormat.Format32bppRgb);
            using (Graphics graphics = Graphics.FromImage(result))
            using (Font font = new Font("Microsoft YaHei UI", 25, FontStyle.Bold, GraphicsUnit.Pixel))
            {
                graphics.Clear(Color.FromArgb(220, 220, 220));
                graphics.DrawString(prefix, font, Brushes.Black, 1, 9);
                graphics.DrawImage(source, placedQuery, query, GraphicsUnit.Pixel);
                graphics.DrawString(suffix, font, Brushes.Black, suffixX, 9);
            }
            return result;
        }

        public static int CountFavoriteStars(Bitmap source)
        {
            Rectangle area = new Rectangle(895, 875, 260, 85);
            byte[] pixels = ReadPixels(source, area);
            int left = area.Width, right = -1, top = area.Height, bottom = -1, orange = 0;
            for (int y = 0; y < area.Height; y++)
            {
                for (int x = 0; x < area.Width; x++)
                {
                    int pixel = 4 * (y * area.Width + x);
                    int blue = pixels[pixel], green = pixels[pixel + 1], red = pixels[pixel + 2];
                    if (red < 185 || green < 80 || red - green < 35 || red - blue < 95)
                        continue;
                    left = Math.Min(left, x);
                    right = Math.Max(right, x);
                    top = Math.Min(top, y);
                    bottom = Math.Max(bottom, y);
                    orange++;
                }
            }
            int width = right - left + 1, height = bottom - top + 1;
            if (orange < 350 || width < 40 || height < 19 || height > 54 || orange * 2 < width * height)
                return 0;

            // The badge can slide while the page opens. Count white shapes inside the orange bounds.
            int stars = 0, run = 0;
            for (int x = left + 8; x <= right - 7; x++)
            {
                int white = 0;
                for (int y = top + 5; y <= bottom - 5; y++)
                {
                    int pixel = 4 * (y * area.Width + x);
                    if (pixels[pixel] >= 212 && pixels[pixel + 1] >= 220 && pixels[pixel + 2] >= 230)
                        white++;
                }
                if (white >= 5)
                {
                    run++;
                }
                else
                {
                    if (run >= 8)
                        stars++;
                    run = 0;
                }
            }
            if (run >= 8)
                stars++;
            return stars <= 3 ? stars : 0;
        }

        public static bool HasEmptyCollection(Bitmap source)
        {
            return source.GetPixel(59, 268).GetBrightness() > 0.73f &&
                source.GetPixel(68, 257).GetBrightness() > 0.73f &&
                source.GetPixel(69, 267).GetBrightness() > 0.73f &&
                source.GetPixel(56, 256).GetBrightness() < 0.52f &&
                source.GetPixel(81, 278).GetBrightness() < 0.52f;
        }

        public static bool HasTierTitle(Bitmap source, int closeY)
        {
            const int width = 202;
            byte[] pixels = ReadPixels(source, new Rectangle(1179, closeY - 21, width, 52));
            int orange = 0;
            int left = width, right = -1;
            for (int i = 0; i < pixels.Length; i += 4)
            {
                int blue = pixels[i], green = pixels[i + 1], red = pixels[i + 2];
                if (red < 205 || red - green < 80 || red - blue < 105)
                    continue;
                orange++;
                int x = i / 4 % width;
                left = Math.Min(left, x);
                right = Math.Max(right, x);
            }
            return orange >= 180 && right - left < 110;
        }

        public static int CountPurple(Bitmap source, Rectangle area, bool redTint = false)
        {
            int purple = 0;
            byte[] pixels = ReadPixels(source, area);
            for (int i = 0; i < pixels.Length; i += 4)
            {
                int blue = pixels[i], green = pixels[i + 1], red = pixels[i + 2];
                if (blue > 105 && blue - green > 65 && red - green > 35 && (!redTint || red >= blue))
                    purple++;
            }
            return purple;
        }

        public static string CollectionBadgeQuality(Bitmap source)
        {
            int cyan = 0, purple = 0;
            byte[] pixels = ReadPixels(source, new Rectangle(960, 960, 205, 37));
            for (int i = 0; i < pixels.Length; i += 4)
            {
                int blue = pixels[i], green = pixels[i + 1], red = pixels[i + 2];
                if (blue >= 145 && green - red >= 55 && blue - green >= 20)
                    cyan++;
                if (blue > 105 && blue - green > 65 && red - green > 35)
                    purple++;
            }
            if (cyan >= 1800 && cyan > 2 * purple)
                return "R";
            if (purple >= 1800 && purple > 2 * cyan)
                return "SR";
            return null;
        }

        public static bool SameVisibleContent(Bitmap before, Bitmap after, Rectangle area)
        {
            byte[] first = ReadPixels(before, area), second = ReadPixels(after, area);
            const int tile = 48, step = 3;
            for (int top = 0; top < area.Height; top += tile)
            {
                for (int left = 0; left < area.Width; left += tile)
                {
                    int changed = 0, samples = 0;
                    for (int y = top; y < Math.Min(top + tile, area.Height); y += step)
                    {
                        for (int x = left; x < Math.Min(left + tile, area.Width); x += step)
                        {
                            int pixel = 4 * (y * area.Width + x);
                            if (Math.Abs(first[pixel] - second[pixel]) > 40 ||
                                Math.Abs(first[pixel + 1] - second[pixel + 1]) > 40 ||
                                Math.Abs(first[pixel + 2] - second[pixel + 2]) > 40)
                                changed++;
                            samples++;
                        }
                    }
                    if (changed > Math.Max(3, samples / 8))
                        return false;
                }
            }
            return true;
        }

        public static bool HasCloseMark(Bitmap source, int centerX, int centerY)
        {
            Color background = source.GetPixel(centerX + 21, centerY);
            if (background.R < 205 || background.G < 205 || background.B < 205)
                return false;

            for (int x = centerX - 2; x <= centerX + 2; x++)
            {
                for (int y = centerY - 2; y <= centerY + 2; y++)
                {
                    int descending = 0, ascending = 0;
                    for (int offset = -11; offset <= 11; offset++)
                    {
                        if (source.GetPixel(x + offset, y + offset).GetBrightness() < 0.54f)
                            descending++;
                        if (source.GetPixel(x + offset, y - offset).GetBrightness() < 0.54f)
                            ascending++;
                    }
                    if (descending >= 15 && ascending >= 15)
                        return true;
                }
            }
            return false;
        }

        public static string RoleShape(Bitmap source, int offsetY)
        {
            int digits;
            string stats = Shape(source, new Rectangle(2355, 575 + offsetY, 127, 112), delegate(int red, int green, int blue)
            {
                bool boosted = red >= 175 && green >= 105 && green - blue >= 44 && red - green >= 12;
                bool ordinary = Math.Max(red, Math.Max(green, blue)) <= 110;
                return boosted || ordinary;
            }, out digits);
            if (digits < 36)
                return null;

            int unused;
            string squad = Shape(source, new Rectangle(2246, 783 + offsetY, 200, 32),
                (red, green, blue) => Math.Min(red, Math.Min(green, blue)) >= 175, out unused);
            string weapon = Shape(source, new Rectangle(2229, 849 + offsetY, 43, 37),
                (red, green, blue) => Math.Max(red, Math.Max(green, blue)) <= 125, out unused);
            return String.Join(":", stats, squad, weapon);
        }

        private static string Shape(Bitmap source, Rectangle area, Func<int, int, int, bool> foreground, out int count)
        {
            byte[] pixels = ReadPixels(source, area);
            byte[] mask = new byte[pixels.Length / 4];
            count = 0;
            for (int i = 0; i < mask.Length; i++)
            {
                int pixel = i * 4;
                if (!foreground(pixels[pixel + 2], pixels[pixel + 1], pixels[pixel]))
                    continue;
                mask[i] = 1;
                count++;
            }
            return Convert.ToBase64String(mask);
        }

        public static bool SameRoleShape(string first, string second)
        {
            if (String.IsNullOrEmpty(first) || String.IsNullOrEmpty(second))
                return false;
            if (String.Equals(first, second, StringComparison.Ordinal))
                return true;
            string[] a = first.Split(':'), b = second.Split(':');
            return SameShape(a[0], b[0], 14) && SameShape(a[1], b[1], 20) && SameShape(a[2], b[2], 22);
        }

        private static bool SameShape(string first, string second, int tolerance)
        {
            byte[] a = Convert.FromBase64String(first);
            byte[] b = Convert.FromBase64String(second);
            if (a.Length != b.Length)
                return false;
            int changes = 0, total = 0;
            for (int i = 0; i < a.Length; i++)
            {
                if (a[i] != b[i])
                    changes++;
                if (a[i] != 0 || b[i] != 0)
                    total++;
            }
            return changes * 100 <= total * tolerance;
        }
    }
}
