using System;
using System.IO;
using System.IO.Compression;

namespace NikkeCollector
{
    public sealed class DataCodeFrame
    {
        public string Code { get; internal set; }
        public string Checksum { get; internal set; }
        public uint Revision { get; internal set; }
    }

    public sealed class ResourceCodeBox
    {
        public int Code { get; set; }
        public int ExtendedHours { get; set; }
        public long Quantity { get; set; }
    }

    public sealed class CharacterCodeRecord
    {
        public int Number { get; internal set; }
        public int Stars { get; internal set; }
        public int[] Skills { get; internal set; }
        public int Collection { get; internal set; }
        public int[] Levels { get; internal set; }
        public int[] Affixes { get; internal set; }
    }

    public static class DataCode
    {
        public static byte[] EncodeRecord(int number, int stars, int[] skills, int collection, int[] levels, int[] affixes)
        {
            if (number < 1 || number > 65535 || stars < 0 || stars > 10 ||
                skills.Length != 3 || Array.Exists(skills, rank => rank < 1 || rank > 10) ||
                levels.Length != 4 || affixes.Length != 12)
                throw new FormatException("角色编号或等级超出数据码范围。");
            int kind = collection >> 4, grade = collection & 15;
            if (kind < 0 || kind > 3 || (kind == 0 && grade != 0) || (kind == 3 && (grade < 1 || grade > 3)))
                throw new FormatException("收藏品类型或等级无效。");

            int word = 0, bitmap = 0, slots = 0, populated = 0;
            for (int part = 0; part < 4; part++)
            {
                int level = levels[part];
                if (level < 0 || level == 6 || level > 7)
                    throw new FormatException("装备等级无效。");
                word |= level << (3 * part);
                if (level <= 5) slots += 3;
                for (int slot = part * 3; slot < part * 3 + 3; slot++)
                {
                    int affix = affixes[slot];
                    if (affix < 0 || affix > 135 || (level == 7 && affix != 0))
                        throw new FormatException("装备词条档位或部位无效。");
                    if (affix != 0)
                    {
                        bitmap |= 1 << slot;
                        populated++;
                    }
                }
            }
            bool sparse = populated + 2 < slots;
            using (MemoryStream data = new MemoryStream())
            {
                if (number < 255)
                    data.WriteByte((byte)number);
                else
                {
                    data.WriteByte(255);
                    WriteVar(data, (uint)number);
                }
                data.WriteByte((byte)((stars << 4) | skills[0]));
                data.WriteByte((byte)((skills[1] << 4) | skills[2]));
                data.WriteByte((byte)collection);
                WriteLittleEndian(data, (uint)(word | (sparse ? 1 << 12 : 0)), 2);
                if (sparse) WriteLittleEndian(data, (uint)bitmap, 2);
                for (int slot = 0; slot < affixes.Length; slot++)
                    if (sparse ? affixes[slot] != 0 : levels[slot / 3] != 7)
                        data.WriteByte((byte)affixes[slot]);
                return data.ToArray();
            }
        }

        public static CharacterCodeRecord DecodeRecord(byte[] data)
        {
            using (BinaryReader reader = new BinaryReader(new MemoryStream(data)))
            {
                int number = reader.ReadByte();
                if (number == 255)
                {
                    number = 0;
                    for (int shift = 0; shift <= 14; shift += 7)
                    {
                        int value = reader.ReadByte();
                        number |= (value & 127) << shift;
                        if ((value & 128) == 0) break;
                        if (shift == 14) throw new FormatException("角色编号无效。");
                    }
                }

                int first = reader.ReadByte(), second = reader.ReadByte();
                int collection = reader.ReadByte();
                int word = reader.ReadUInt16();
                bool sparse = (word & (1 << 12)) != 0;
                int bitmap = sparse ? reader.ReadUInt16() : 0;
                int[] levels = new int[4], affixes = new int[12];
                for (int part = 0; part < levels.Length; part++)
                {
                    levels[part] = (word >> (3 * part)) & 7;
                    if (levels[part] == 7) continue;
                    for (int slot = part * 3; slot < part * 3 + 3; slot++)
                    {
                        if (!sparse || (bitmap & (1 << slot)) != 0)
                            affixes[slot] = reader.ReadByte();
                    }
                }
                if (number < 1 || number > 65535 || reader.BaseStream.Position != data.Length)
                    throw new FormatException("角色数据记录无效。");

                return new CharacterCodeRecord
                {
                    Number = number,
                    Stars = first >> 4,
                    Skills = new[] { first & 15, second >> 4, second & 15 },
                    Collection = collection,
                    Levels = levels,
                    Affixes = affixes
                };
            }
        }

        public static DataCodeFrame EncodeFrame(int dictionary, uint revision, bool delta, byte[][] records)
        {
            if (dictionary < 1 || dictionary > 65535 || revision == uint.MaxValue ||
                records.Length < 1 || records.Length > 65535)
                throw new FormatException("数据码的字典、版本或记录数量无效。");
            byte[] payload;
            using (MemoryStream data = new MemoryStream())
            {
                WriteVar(data, (uint)records.Length);
                foreach (byte[] record in records)
                    data.Write(record, 0, record.Length);
                payload = data.ToArray();
            }
            using (MemoryStream header = new MemoryStream())
            {
                header.WriteByte(delta ? (byte)2 : (byte)0);
                WriteVar(header, (uint)dictionary);
                WriteVar(header, revision);
                DataCodeFrame frame = PackFrame("NK1.", header.ToArray(), payload);
                frame.Revision = revision + 1;
                return frame;
            }
        }

        public static string EncodeResources(int dictionary, long[] values, ResourceCodeBox[] boxes)
        {
            if (dictionary < 1 || dictionary > 65535 || values.Length != 7 || boxes.Length > 65535 ||
                Array.Exists(values, value => value < -1))
                throw new FormatException("资源字段、数量或字典版本无效。");

            int present = 0;
            for (int i = 0; i < values.Length; i++)
                if (values[i] >= 0) present |= 1 << i;

            using (MemoryStream header = new MemoryStream())
            using (MemoryStream payload = new MemoryStream())
            {
                header.WriteByte(0);
                WriteVar(header, (uint)dictionary);
                payload.WriteByte((byte)present);
                foreach (long value in values)
                    if (value >= 0) WriteVar(payload, (ulong)value);
                WriteVar(payload, (uint)boxes.Length);

                int lastCode = -1, lastHours = -1;
                foreach (ResourceCodeBox box in boxes)
                {
                    bool extended = (box.Code & 7) == 7;
                    if (box.Code <= 0 || box.Code > 255 || box.Quantity < 0 ||
                        (extended ? box.ExtendedHours < 1 || box.ExtendedHours > 65535 : box.ExtendedHours != 0) ||
                        box.Code < lastCode || (box.Code == lastCode && box.ExtendedHours <= lastHours))
                        throw new FormatException("资源箱规格、数量或顺序无效。");

                    payload.WriteByte((byte)box.Code);
                    if (extended) WriteVar(payload, (uint)box.ExtendedHours);
                    WriteVar(payload, (ulong)box.Quantity);
                    lastCode = box.Code;
                    lastHours = box.ExtendedHours;
                }
                return PackFrame("NKR1.", header.ToArray(), payload.ToArray()).Code;
            }
        }

        public static string EncodeCapture(string characterCode, string resourceCode)
        {
            if (String.IsNullOrEmpty(characterCode)) return resourceCode ?? String.Empty;
            if (String.IsNullOrEmpty(resourceCode)) return characterCode;

            byte[] characters = ReadTextFrame(characterCode, "NK1.");
            byte[] resources = ReadTextFrame(resourceCode, "NKR1.");
            using (MemoryStream bundle = new MemoryStream())
            {
                WriteVar(bundle, (uint)characters.Length);
                bundle.Write(characters, 0, characters.Length);
                bundle.Write(resources, 0, resources.Length);
                return EncodeTextFrame("NKB1.", bundle.ToArray());
            }
        }

        private static byte[] ReadTextFrame(string code, string prefix)
        {
            if (!code.StartsWith(prefix, StringComparison.Ordinal) || code.Length == prefix.Length)
                throw new FormatException("组合数据码的子帧类型无效。");
            string base64 = code.Substring(prefix.Length).Replace('-', '+').Replace('_', '/');
            return Convert.FromBase64String(base64.PadRight((base64.Length + 3) / 4 * 4, '='));
        }

        private static string EncodeTextFrame(string prefix, byte[] bytes)
        {
            return prefix + Convert.ToBase64String(bytes).TrimEnd('=').Replace('+','-').Replace('/','_');
        }

        private static DataCodeFrame PackFrame(string prefix, byte[] header, byte[] payload)
        {
            byte[] compressed;
            using (MemoryStream storage = new MemoryStream())
            {
                using (DeflateStream deflate = new DeflateStream(storage, CompressionLevel.Optimal, true))
                    deflate.Write(payload, 0, payload.Length);
                compressed = storage.ToArray();
            }
            bool useCompression = compressed.Length < payload.Length;
            if (useCompression) header[0] |= 1;
            byte[] wire = useCompression ? compressed : payload;
            using (MemoryStream frame = new MemoryStream())
            {
                frame.Write(header, 0, header.Length);
                uint checksum = CalculateCrc(header, payload);
                frame.Write(wire, 0, wire.Length);
                WriteLittleEndian(frame, checksum, 4);
                return new DataCodeFrame
                {
                    Code = EncodeTextFrame(prefix, frame.ToArray()),
                    Checksum = checksum.ToString("x8")
                };
            }
        }

        private static void WriteVar(Stream stream, ulong value)
        {
            while (value >= 128)
            {
                stream.WriteByte((byte)((value & 127) | 128));
                value >>= 7;
            }
            stream.WriteByte((byte)value);
        }

        private static void WriteLittleEndian(Stream stream, uint value, int size)
        {
            for (int index = 0; index < size; index++)
            {
                stream.WriteByte((byte)(value & 255));
                value >>= 8;
            }
        }

        private static uint CalculateCrc(byte[] header, byte[] payload)
        {
            uint crc = 0xFFFFFFFF;
            foreach (byte[] segment in new[] { header, payload })
                foreach (byte value in segment)
                {
                    crc ^= value;
                    for (int bit = 0; bit < 8; bit++)
                        crc = (crc >> 1) ^ ((crc & 1) == 0 ? 0u : 0xEDB88320u);
                }
            return ~crc;
        }
    }
}
