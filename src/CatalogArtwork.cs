using System;
using System.IO;
using System.Windows.Media.Imaging;

namespace NikkeCollector
{
    public sealed class CatalogCard
    {
        private string pendingPortrait;
        private BitmapSource avatar;

        public CatalogCard(object row, string name, string portrait, CatalogBadge[] badges)
        {
            Row = row;
            Name = name;
            pendingPortrait = portrait;
            Badges = badges;
        }

        public object Row { get; private set; }
        public string Name { get; private set; }
        public CatalogBadge[] Badges { get; private set; }

        public BitmapSource Avatar
        {
            get
            {
                if (pendingPortrait != null)
                {
                    avatar = DecodePortrait(pendingPortrait);
                    pendingPortrait = null;
                }
                return avatar;
            }
        }

        public static BitmapSource LoadIcon(string path)
        {
            using (var stream = File.OpenRead(path))
                return Decode(stream, 0);
        }

        private static BitmapSource DecodePortrait(string data)
        {
            if (data.Length > 2800000 || !data.StartsWith("iVBORw0KGgo", StringComparison.Ordinal))
                return null;

            try
            {
                using (var stream = new MemoryStream(Convert.FromBase64String(data), false))
                    return Decode(stream, 176);
            }
            catch (FormatException) { return null; }
            catch (IOException) { return null; }
            catch (NotSupportedException) { return null; }
            catch (ArgumentException) { return null; }
        }

        private static BitmapSource Decode(Stream stream, int width)
        {
            var image = new BitmapImage();
            image.BeginInit();
            image.CacheOption = BitmapCacheOption.OnLoad;
            image.DecodePixelWidth = width;
            image.StreamSource = stream;
            image.EndInit();
            image.Freeze();
            return image;
        }
    }

    public sealed class CatalogBadge
    {
        public string Label { get; set; }
        public bool Backed { get; set; }
        public BitmapSource[] Images { get; set; }
    }

    public sealed class CatalogFilterOption
    {
        public string Value { get; set; }
        public bool Backed { get; set; }
        public BitmapSource Icon { get; set; }
    }
}
