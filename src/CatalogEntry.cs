using System.ComponentModel;

namespace NikkeCollector
{
    public sealed class CatalogEntry : INotifyPropertyChanged
    {
        private bool selected;

        public string Id { get; set; }
        public string Name { get; set; }
        public string SearchText { get; set; }
        public string Rarity { get; set; }
        public string Element { get; set; }
        public string[] Elements { get; set; }
        public string Manufacturer { get; set; }
        public string Stage { get; set; }
        public string Weapon { get; set; }
        public string Profession { get; set; }
        public string AvatarPngBase64 { get; set; }

        public CatalogEntry Copy()
        {
            var copy = (CatalogEntry)MemberwiseClone();
            copy.PropertyChanged = null;
            return copy;
        }

        public bool Selected
        {
            get { return selected; }
            set
            {
                if (selected == value)
                    return;
                selected = value;
                PropertyChangedEventHandler changed = PropertyChanged;
                if (changed != null)
                    changed(this, new PropertyChangedEventArgs("Selected"));
            }
        }

        public event PropertyChangedEventHandler PropertyChanged;
    }
}
