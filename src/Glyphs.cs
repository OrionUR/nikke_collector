using System;
using System.Collections.Generic;
using System.Drawing;

namespace NikkeCollector
{
    public sealed class Glyph
    {
        public readonly Rectangle Bounds;
        public readonly string Shape;

        internal Glyph(Rectangle bounds, string shape)
        {
            Bounds = bounds;
            Shape = shape;
        }
    }

    public enum GlyphInk
    {
        GearValue,
        White
    }

    public static class Glyphs
    {
        private const int SampleWidth = 12;
        private const int SampleHeight = 16;

        public static Glyph[] Segment(Bitmap source, Rectangle area, GlyphInk ink)
        {
            return Segment(source, area, ink, 185);
        }

        public static Glyph[] Segment(Bitmap source, Rectangle area, GlyphInk ink, int whiteThreshold)
        {
            bool darkStrip = ink == GlyphInk.GearValue &&
                source.GetPixel(1485, area.Y + area.Height / 2).GetBrightness() < 0.35f;
            byte[] pixels = Raster.ReadPixels(source, area);
            bool[,] mask = new bool[area.Width, area.Height];
            for (int y = 0; y < area.Height; y++)
            {
                for (int x = 0; x < area.Width; x++)
                {
                    int offset = (y * area.Width + x) * 4;
                    int blue = pixels[offset], green = pixels[offset + 1], red = pixels[offset + 2];
                    bool foreground;
                    if (ink == GlyphInk.White)
                        foreground = red >= whiteThreshold && green >= whiteThreshold && blue >= whiteThreshold;
                    else if (darkStrip)
                        foreground = blue >= 125 && blue - red >= 55 && green >= 80;
                    else
                        foreground = red < 161 && green < 185;
                    mask[x, y] = foreground;
                }
            }
            return SegmentMask(mask, area);
        }

        public static Glyph[] SegmentDarkText(Bitmap source, Rectangle area, int threshold)
        {
            byte[] pixels = Raster.ReadPixels(source, area);
            bool[,] mask = new bool[area.Width, area.Height];
            for (int y = 0; y < area.Height; y++)
                for (int x = 0; x < area.Width; x++)
                {
                    int offset = (y * area.Width + x) * 4;
                    mask[x, y] = pixels[offset] <= threshold && pixels[offset + 1] <= threshold && pixels[offset + 2] <= threshold;
                }
            return SegmentMask(mask, area);
        }

        internal static Glyph[] SegmentMask(bool[,] mask, Rectangle area)
        {
            List<Glyph> glyphs = new List<Glyph>();
            int start = -1;
            for (int x = 0; x <= area.Width; x++)
            {
                bool occupied = false;
                if (x < area.Width)
                    for (int y = 0; y < area.Height && !occupied; y++)
                        occupied = mask[x, y];
                if (occupied)
                {
                    if (start < 0)
                        start = x;
                }
                else if (start >= 0)
                {
                    SegmentColumnRun(mask, area, start, x, glyphs);
                    start = -1;
                }
            }
            return glyphs.ToArray();
        }

        public static Glyph DescribeMutedIcon(Bitmap source, Rectangle area)
        {
            byte[] pixels = Raster.ReadPixels(source, area);
            bool[,] mask = new bool[area.Width, area.Height];
            int first = area.Width, last = -1;
            for (int y = 0; y < area.Height; y++)
            {
                for (int x = 0; x < area.Width; x++)
                {
                    int offset = (y * area.Width + x) * 4;
                    if (pixels[offset] > 178 || pixels[offset + 1] > 178 || pixels[offset + 2] > 178)
                        continue;
                    mask[x, y] = true;
                    first = Math.Min(first, x);
                    last = Math.Max(last, x);
                }
            }
            if (last < first)
                return null;
            List<Glyph> result = new List<Glyph>();
            SegmentColumnRun(mask, area, first, last + 1, result);
            return result.Count == 1 ? result[0] : null;
        }

        private static void SegmentColumnRun(bool[,] mask, Rectangle area, int start, int end, List<Glyph> glyphs)
        {
            int top = area.Height, bottom = 0, total = 0;
            for (int y = 0; y < area.Height; y++)
            {
                for (int x = start; x < end; x++)
                {
                    if (!mask[x, y])
                        continue;
                    top = Math.Min(top, y);
                    bottom = Math.Max(bottom, y);
                    total++;
                }
            }
            if (total < 4)
                return;
            Rectangle bounds = new Rectangle(area.X + start, area.Y + top, end - start, bottom - top + 1);
            char[] samples = new char[SampleWidth * SampleHeight];
            for (int y = 0; y < SampleHeight; y++)
            {
                for (int x = 0; x < SampleWidth; x++)
                {
                    int sourceX = start + ((2 * x + 1) * bounds.Width) / (2 * SampleWidth);
                    int sourceY = top + ((2 * y + 1) * bounds.Height) / (2 * SampleHeight);
                    samples[y * SampleWidth + x] = mask[sourceX, sourceY] ? '1' : '0';
                }
            }
            glyphs.Add(new Glyph(bounds, new string(samples)));
        }

        public static double Distance(Glyph glyph, string shape, double aspect)
        {
            if (glyph.Shape.Length != shape.Length)
                throw new ArgumentException("The glyph descriptor has an invalid length.", "shape");
            int different = 0;
            for (int index = 0; index < shape.Length; index++)
            {
                if (shape[index] != glyph.Shape[index])
                    different++;
            }
            double observedAspect = (double)glyph.Bounds.Width / glyph.Bounds.Height;
            return (double)different / shape.Length + Math.Min(0.22, Math.Abs(observedAspect - aspect) * 0.16);
        }

        public static char ReadSegmentDigit(Glyph glyph)
        {
            // The equipment font uses seven strokes even when neighboring strokes join at a corner.
            int[,] areas = {
                { 3, 0, 9, 4 }, { 9, 4, 12, 7 }, { 9, 10, 12, 12 },
                { 3, 12, 9, 16 }, { 0, 10, 3, 12 }, { 0, 4, 3, 7 }, { 3, 6, 9, 10 }
            };
            double[] minimumFill = { 0.31, 0.27, 0.27, 0.31, 0.27, 0.27, 0.18 };
            int mask = 0;
            for (int stroke = 0; stroke < areas.GetLength(0); stroke++)
            {
                int ink = 0;
                for (int y = areas[stroke, 1]; y < areas[stroke, 3]; y++)
                {
                    for (int x = areas[stroke, 0]; x < areas[stroke, 2]; x++)
                        ink += glyph.Shape[y * SampleWidth + x] == '1' ? 1 : 0;
                }
                double fill = (double)ink / ((areas[stroke, 2] - areas[stroke, 0]) * (areas[stroke, 3] - areas[stroke, 1]));
                if (fill >= minimumFill[stroke])
                    mask |= 1 << stroke;
            }
            switch (mask)
            {
                case 0x3F: return '0';
                case 0x5B: return '2';
                case 0x4F: return '3';
                case 0x66: return '4';
                case 0x6D: return '5';
                case 0x7D: return '6';
                case 0x07: return '7';
                case 0x7F: return '8';
                case 0x6F: return '9';
                default: return '?';
            }
        }
    }
}
