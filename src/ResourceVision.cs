using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;

namespace NikkeCollector
{
    public enum ResourceInk
    {
        Gold, Blue, Red, Green
    }

    public static class ResourceVision
    {
        private const int FirstCardX = 132;
        private const int CardSpacing = 129;
        private const int CardColumns = 18;
        private const int CardSize = 104;
        private const int GridTop = 320;
        private const int GridBottom = 1244;
        private const int ItemCloseX = 1595;

        public static bool HasLobbyUnderline(Bitmap image)
        {
            Rectangle area = new Rectangle(1227, 1265, 103, 12);
            byte[] pixels = Raster.ReadPixels(image, area);
            int[] bright = new int[area.Height];
            for (int y = 0; y < area.Height; y++)
                for (int x = 0; x < area.Width; x++)
                    if (Gray(pixels, area.Width, x, y) >= 185)
                        bright[y]++;
            if (bright[0] > 44 || bright[11] > 44)
                return false;
            for (int y = 4; y <= 8; y++)
                if (bright[y] >= 84)
                    return true;
            return false;
        }

        public static Rectangle[] InventoryCards(Bitmap image)
        {
            bool complete;
            Rectangle[] cards = LocateInventory(image, out complete);
            return complete ? cards : new Rectangle[0];
        }

        public static Rectangle[] LocateInventory(Bitmap image, out bool complete)
        {
            Rectangle grid = new Rectangle(0, GridTop - 5, image.Width, GridBottom - GridTop + 10);
            byte[] pixels = Raster.ReadPixels(image, grid);
            // Compare all rows in one raster. The centre of the matching
            // range is less sensitive to antialiasing along either edge.
            var best = new List<Rectangle[]>();
            for (int dx = -8; dx <= 8; dx++)
            {
                Rectangle[] trial = FindCards(pixels, grid, FirstCardX + dx);
                if (best.Count != 0 && trial.Length < best[0].Length) continue;
                if (best.Count != 0 && trial.Length > best[0].Length) best.Clear();
                best.Add(trial);
            }
            Rectangle[] selected = best[best.Count / 2];
            complete = IsPackedGrid(selected, pixels, grid);
            return selected;
        }

        private static bool IsPackedGrid(Rectangle[] cards, byte[] pixels, Rectangle grid)
        {
            if (cards.Length == 0 || cards[0].X > FirstCardX + 8 ||
                cards[0].Y >= GridTop + CardSpacing + 2) return false;
            for (int i = 1; i < cards.Length; i++)
            {
                if (cards[i].X != cards[0].X + (i % CardColumns) * CardSpacing ||
                    Math.Abs(cards[i].Y - cards[0].Y - (i / CardColumns) * CardSpacing) > 2) return false;
            }
            // A final row with both anchors obscured must not disappear.
            int next = cards[cards.Length - 1].Y + CardSpacing;
            for (int y = next - 2; y <= next + 2 && y <= GridBottom - CardSize; y++)
                for (int column = 2; column < CardColumns; column++)
                    if (IsCardTop(pixels, grid, cards[0].X + column * CardSpacing, y)) return false;
            return true;
        }

        private static Rectangle[] FindCards(byte[] pixels, Rectangle grid, int firstX)
        {
            List<Rectangle> cards = new List<Rectangle>();
            for (int y = GridTop; y <= GridBottom - CardSize; y++)
            {
                int anchor = firstX;
                if (!IsCardTop(pixels, grid, anchor, y))
                {
                    // Still expose a row with its leading card missing so
                    // the caller can reject the partial grid and reacquire.
                    anchor += CardSpacing;
                    if (!IsCardTop(pixels, grid, anchor, y)) continue;
                }

                // The dark rim can occupy two rows after rescaling. Keep the darker one.
                if (CardRim(pixels, grid, anchor, y + 1) < CardRim(pixels, grid, anchor, y))
                    y++;
                for (int column = 0; column < CardColumns; column++)
                {
                    int x = firstX + column * CardSpacing;
                    if (IsCardTop(pixels, grid, x, y) || IsCardTop(pixels, grid, x, y - 1) ||
                        IsCardTop(pixels, grid, x, y + 1))
                        cards.Add(new Rectangle(x, y, CardSize, CardSize));
                }
                y += CardSize - 4;
            }
            return cards.ToArray();
        }

        private static bool IsCardTop(byte[] pixels, Rectangle grid, int x, int y)
        {
            int rim = CardRim(pixels, grid, x, y);
            return rim < 191 &&
                CardRim(pixels, grid, x, y - 3) - rim >= 34 &&
                CardRim(pixels, grid, x, y + 3) - rim >= 17 &&
                HasCardSide(pixels, grid, x, y + 12) && HasCardSide(pixels, grid, x, y + 21);
        }

        private static bool HasCardSide(byte[] pixels, Rectangle grid, int x, int y)
        {
            int outer = Gray(pixels, grid.Width, x - 5, y - grid.Y);
            for (int dx = -2; dx <= 2; dx++)
                if (outer - Gray(pixels, grid.Width, x + dx, y - grid.Y) >= 36)
                    return true;
            return false;
        }

        private static int CardRim(byte[] pixels, Rectangle grid, int x, int y)
        {
            int sum = 0;
            for (int offset = 12; offset < 92; offset += 4)
            {
                int index = ((y - grid.Y) * grid.Width + x + offset) * 4;
                sum += Math.Max(pixels[index], Math.Max(pixels[index + 1], pixels[index + 2]));
            }
            return sum / 20;
        }

        public static byte[] DescribeIcon(Bitmap image, Rectangle card)
        {
            // The middle of the artwork excludes the hours label, rarity stripe and quantity.
            Rectangle crop = new Rectangle(card.X + 10, card.Y + 36, 84, 38);
            byte[] pixels = Raster.ReadPixels(image, crop);
            byte[] samples = new byte[12 * 8 * 3 + 3];
            for (int row = 0; row < 8; row++)
            {
                int top = row * crop.Height / 8;
                int bottom = (row + 1) * crop.Height / 8;
                for (int column = 0; column < 12; column++)
                {
                    int left = column * 7;
                    int[] sum = new int[3];
                    for (int y = top; y < bottom; y++)
                        for (int x = left; x < left + 7; x++)
                            for (int channel = 0; channel < 3; channel++)
                                sum[channel] += pixels[(y * crop.Width + x) * 4 + channel];
                    for (int channel = 0; channel < 3; channel++)
                        samples[(row * 12 + column) * 3 + channel] = (byte)(sum[channel] / (7 * (bottom - top)));
                }
            }
            // The challenge and Ark supply boxes share artwork. Their rarity bands differ.
            byte[] band = Raster.ReadPixels(image, new Rectangle(card.X + 9, card.Y + 95, 21, 6));
            for (int channel = 0; channel < 3; channel++)
            {
                int sum = 0;
                for (int offset = channel; offset < band.Length; offset += 4)
                    sum += band[offset];
                samples[samples.Length - 3 + channel] = (byte)(sum / (band.Length / 4));
            }
            return samples;
        }

        public static byte[] DescribeDetailIcon(Bitmap image, Rectangle area)
        {
            if (!new Rectangle(Point.Empty, image.Size).Contains(area))
                throw new ArgumentOutOfRangeException("area");
            // Normalize the enlarged card to the same grid as the inventory artwork.
            using (Bitmap card = new Bitmap(CardSize, CardSize, PixelFormat.Format32bppRgb))
            using (Bitmap crop = image.Clone(area, image.PixelFormat))
            using (ImageAttributes attributes = new ImageAttributes())
            {
                Rectangle bounds = new Rectangle(0, 0, CardSize, CardSize);
                using (Graphics graphics = Graphics.FromImage(card))
                {
                    graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
                    attributes.SetWrapMode(WrapMode.TileFlipXY);
                    graphics.DrawImage(crop, bounds, 0, 0, crop.Width, crop.Height, GraphicsUnit.Pixel, attributes);
                }
                return DescribeIcon(card, bounds);
            }
        }

        private static bool HasMaterialColor(byte[] icon, int i, ResourceInk ink)
        {
            int b = icon[i], g = icon[i + 1], r = icon[i + 2];
            switch (ink)
            {
                case ResourceInk.Red: return r > 120 && r - g >= 55 && r - b >= 45;
                case ResourceInk.Blue: return b > 120 && b - r >= 45 && g - r >= 25;
                case ResourceInk.Gold: return r > 130 && r - b >= 45 && g - b >= 20 && r - g < 55;
                default: throw new ArgumentOutOfRangeException("ink");
            }
        }

        public static double MaterialColorOverlap(byte[] icon, byte[] reference, ResourceInk ink)
        {
            // Intersection over union of the colored cells, excluding the rarity band.
            // Boxes can have the same amount of red as core dust in different locations.
            const int artwork = 12 * 8 * 3;
            if (icon.Length != artwork + 3 || reference.Length != artwork + 3)
                throw new ArgumentException("Invalid inventory icon descriptor.");
            int intersection = 0, union = 0;
            for (int i = 0; i < artwork; i += 3)
            {
                bool actual = HasMaterialColor(icon, i, ink);
                bool expected = HasMaterialColor(reference, i, ink);
                if (actual || expected) union++;
                if (actual && expected) intersection++;
            }
            return union == 0 ? 0 : intersection / (double)union;
        }

        public static double IconDistance(byte[] first, byte[] second)
        {
            if (first.Length != second.Length || first.Length <= 3)
                throw new ArgumentException("Invalid inventory icon descriptor.");
            int artworkSize = first.Length - 3;
            int artwork = 0, band = 0;
            for (int i = 0; i < artworkSize; i++)
                artwork += Math.Abs(first[i] - second[i]);
            for (int i = artworkSize; i < first.Length; i++)
                band += Math.Abs(first[i] - second[i]);
            return (0.90 * artwork / artworkSize + 0.10 * band / 3) / 255;
        }

        public static int FindItemClose(Bitmap image)
        {
            Rectangle stripe = new Rectangle(ItemCloseX - 36, 92, 73, 555);
            byte[] pixels = Raster.ReadPixels(image, stripe);
            for (int y = 18; y < stripe.Height - 18; y++)
            {
                if (Gray(pixels, stripe.Width, 9, y) < 190 || Gray(pixels, stripe.Width, 63, y) < 190)
                    continue;
                int crossed = 0;
                for (int radius = 6; radius <= 12; radius += 3)
                {
                    for (int side = -1; side <= 1; side += 2)
                    {
                        if (DarkNear(pixels, stripe.Width, 36 + side * radius, y - radius))
                            crossed++;
                        if (DarkNear(pixels, stripe.Width, 36 + side * radius, y + radius))
                            crossed++;
                    }
                }
                if (crossed >= 11 && DarkNear(pixels, stripe.Width, 36, y) &&
                    Gray(pixels, stripe.Width, 36, y - 12) >= 180 && Gray(pixels, stripe.Width, 36, y + 12) >= 180)
                    return stripe.Y + y;
            }
            return 0;
        }

        private static bool DarkNear(byte[] pixels, int width, int x, int y)
        {
            for (int dy = -2; dy <= 2; dy++)
                for (int dx = -2; dx <= 2; dx++)
                    if (Gray(pixels, width, x + dx, y + dy) < 147)
                        return true;
            return false;
        }

        private static int Gray(byte[] pixels, int width, int x, int y)
        {
            int offset = (y * width + x) * 4;
            return (77 * pixels[offset + 2] + 150 * pixels[offset + 1] + 29 * pixels[offset]) >> 8;
        }

        public static Glyph[] RateDigits(Bitmap image, Rectangle area, ResourceInk ink, int strength)
        {
            return Glyphs.SegmentMask(NumberMask(image, area, ink, strength), area);
        }

        public static Glyph[] Digits(Bitmap image, Rectangle area, ResourceInk ink, int strength, int minHeight)
        {
            return Array.FindAll(RateDigits(image, area, ink, strength), g => g.Bounds.Height >= minHeight);
        }

        // Estimate the background and the bright ink from this field, excluding
        // neutral whites (including the synchronizer cap) and isolated hot pixels.
        public static int[] DigitThresholds(Bitmap image, Rectangle area, ResourceInk ink)
        {
            byte[] pixels = Raster.ReadPixels(image, area);
            int[] histogram = new int[256];
            int brightest = 0, colored = 0;
            for (int i = 0; i < pixels.Length; i += 4)
            {
                int b = pixels[i], g = pixels[i + 1], r = pixels[i + 2];
                int contrast = Math.Max(0, Contrast(ink, r, g, b));
                histogram[contrast]++;
                if (contrast < 70) continue;
                brightest += Math.Max(r, Math.Max(g, b));
                colored++;
            }
            if (colored < 12) return new int[0];
            int background = 0, peak = 255, n = 0;
            while (background < 255 && (n += histogram[background]) < pixels.Length / 8) background++;
            n = 0;
            while (peak > 0 && (n += histogram[peak]) < Math.Max(6, colored / 6)) peak--;
            int span = Math.Min(200, Math.Min(peak, brightest / colored) - background);
            if (span < 80) return new int[0];
            return Array.ConvertAll(new int[] { 30, 45, 60, 75 },
                percent => background + (span * percent + 50) / 100);
        }

        private static int Contrast(ResourceInk ink, int r, int g, int b)
        {
            switch (ink)
            {
                case ResourceInk.Gold: return (g - b) * 4 >= r - b ? r - b : 0;
                case ResourceInk.Blue: return b - r;
                case ResourceInk.Red: return r - g;
                default: return g - b;
            }
        }

        // Use the original colour gradient, not the normalized binary template.
        // Check each side of the waist separately for 0, 5, 6, 8 and 9.
        // An indistinct stroke is not a vote for any digit.
        public static char RateStroke(Bitmap image, Glyph glyph, ResourceInk ink)
        {
            Rectangle b = glyph.Bounds;
            bool wide = b.Width >= 10;
            if (b.Width < 5 || b.Width > 27 || b.Height < 13 || b.Height > (wide ? 29 : 21)) return '?';
            if (wide && (b.Width < b.Height * .60 || b.Width > b.Height * 1.2)) return '?';
            int top = 0, bottom = 0, waist = 0, upperLeft = 255, upperRight = 255;
            int lowerLeft = 255, lowerRight = 255, centerPeak = 0;
            for (int y = 0; y < b.Height; y++)
            {
                int left = 0, right = 0, center = 0, count = 0;
                for (int x = 0; x < b.Width; x++)
                {
                    Color pixel = image.GetPixel(b.Left + x, b.Top + y);
                    int contrast = Math.Max(0, Contrast(ink, pixel.R, pixel.G, pixel.B));
                    int cx = (2 * x + 1) * 50 / b.Width;
                    if (wide && Math.Abs(x - b.Width / 2) <= 1 && (y + .5) / b.Height >= .35 &&
                        (y + .5) / b.Height <= .65) centerPeak = Math.Max(centerPeak, contrast);
                    if (cx < 36) left = Math.Max(left, contrast);
                    else if (cx > 64) right = Math.Max(right, contrast);
                    else { center += contrast; count++; }
                }
                int cy = (2 * y + 1) * 50 / b.Height;
                center /= count;
                if (cy < 21) top = Math.Max(top, center);
                if (cy > 78) bottom = Math.Max(bottom, center);
                if (cy >= 39 && cy <= 58) waist = Math.Max(waist, center);
                if (cy >= 22 && cy <= 36)
                {
                    upperLeft = Math.Min(upperLeft, left);
                    upperRight = Math.Min(upperRight, right);
                }
                if (cy >= 61 && cy <= 74)
                {
                    lowerLeft = Math.Min(lowerLeft, left);
                    lowerRight = Math.Min(lowerRight, right);
                }
            }
            int peak = Math.Max(top, bottom);
            if (peak < 115 || Math.Min(top, bottom) < peak * .55 ||
                Math.Min(upperLeft, lowerRight) < peak * .60) return '?';
            if (upperRight > peak * .60 && lowerLeft > peak * .60)
            {
                // A thick side can enter the binary waist mask. A faint real
                // bridge in the central columns must still veto a zero.
                if (waist < peak * .43 && (!wide || centerPeak < Math.Min(35, peak * .20))) return '0';
                if (waist > peak * .72) return '8';
            }
            if (waist > peak * .66 && lowerLeft > peak * .60 && upperRight < peak * .44) return '6';
            if (waist > peak * .66 && lowerLeft < peak * .44)
            {
                if (upperRight > peak * .60) return '9';
                if (upperRight < peak * .44) return '5';
            }
            return '?';
        }

        private static bool[,] NumberMask(Bitmap image, Rectangle area, ResourceInk ink, int strength)
        {
            byte[] pixels = Raster.ReadPixels(image, area);
            bool[,] mask = new bool[area.Width, area.Height];
            for (int y = 0; y < area.Height; y++)
                for (int x = 0; x < area.Width; x++)
                {
                    int index = (y * area.Width + x) * 4;
                    int b = pixels[index], g = pixels[index + 1], r = pixels[index + 2];
                    mask[x, y] = Contrast(ink, r, g, b) >= strength;
                }
            return mask;
        }
    }
}
