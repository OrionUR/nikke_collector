using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.ExceptionServices;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

namespace NikkeCollector
{
    public sealed class WindowFrame : IDisposable
    {
        private static long frameSequence;
        public readonly long FrameId = System.Threading.Interlocked.Increment(ref frameSequence);
        public readonly IntPtr Window;
        public readonly Rectangle Client;
        public readonly Rectangle Viewport;
        public readonly Bitmap Image;

        internal WindowFrame(IntPtr window, Rectangle client, Rectangle viewport, Bitmap image)
        {
            Window = window;
            Client = client;
            Viewport = viewport;
            Image = image;
        }

        internal Point ReferencePoint(int x, int y)
        {
            return new Point(Viewport.X + (int)((long)x * Viewport.Width / Desktop.ReferenceWidth),
                Viewport.Y + (int)((long)y * Viewport.Height / Desktop.ReferenceHeight));
        }

        public void Dispose()
        {
            Image.Dispose();
        }
    }

    public static class Desktop
    {
        public const int ReferenceWidth = 2560;
        public const int ReferenceHeight = 1440;
        public const int PauseHotkeyId = 0x4E50;
        private const uint MouseLeftDown = 0x0002;
        private const uint MouseLeftUp = 0x0004;
        private const uint MouseWheel = 0x0800;
        private const uint MouseAbsoluteMove = 0xC001;
        private const uint KeyboardInputType = 1;
        private const uint KeyUnicode = 0x0004;
        private const uint KeyUp = 0x0002;
        private const uint RootWindow = 2;
        private const int ExtendedWindowStyle = -20;
        private const int TransparentToInput = 0x20;
        private const int NoActivation = 0x08000000;
        private const uint MoveWithoutResizingOrActivating = 0x0015;

        public static void UsePhysicalPixels()
        {
            if (SetThreadDpiAwarenessContext(new IntPtr(-4)) == IntPtr.Zero)
                throw new Win32Exception(Marshal.GetLastWin32Error());
        }

        public static string ForegroundProcessName()
        {
            return ProcessName(GetForegroundWindow());
        }

        public static IntPtr ForegroundGame()
        {
            IntPtr window = GetForegroundWindow();
            return String.Equals(ProcessName(window), "nikke", StringComparison.OrdinalIgnoreCase)
                ? window : IntPtr.Zero;
        }

        public static bool IsStopKeyDown()
        {
            return (GetAsyncKeyState(0x77) & 0x8000) != 0;
        }

        public static bool RegisterPauseHotkey(IntPtr window)
        {
            return RegisterHotKey(window, PauseHotkeyId, 0x4000, 0x76);
        }

        public static void UnregisterPauseHotkey(IntPtr window)
        {
            UnregisterHotKey(window, PauseHotkeyId);
        }

        public static void ConfigureCaptureNotice(IntPtr window)
        {
            int style = GetWindowLong(window, ExtendedWindowStyle);
            SetWindowLong(window, ExtendedWindowStyle, style | TransparentToInput | NoActivation);
        }

        public static bool PlaceCaptureNotice(IntPtr window, IntPtr game, bool keepVisible)
        {
            NativeRect notice;
            if (game == IntPtr.Zero || !GetWindowRect(window, out notice))
                return false;

            Rectangle client = Rectangle.Empty;
            if (GetForegroundWindow() == game)
            {
                try { client = GetGameClient(game); }
                catch (InvalidOperationException) { }
                catch (Win32Exception) { }
            }
            if (client.Width <= 0 || client.Height <= 0)
            {
                if (!keepVisible)
                    return false;
                client = Screen.FromHandle(game).WorkingArea;
            }

            int width = notice.Right - notice.Left;
            int left = Math.Max(client.Left, client.Right - width - 16);
            int top = client.Top + 16;
            return (left == notice.Left && top == notice.Top) ||
                SetWindowPos(window, IntPtr.Zero, left, top, 0, 0, MoveWithoutResizingOrActivating);
        }

        public static bool BringGameToFront()
        {
            if (ForegroundGame() != IntPtr.Zero)
                return true;
            List<IntPtr> candidates = new List<IntPtr>();
            EnumWindows(delegate(IntPtr window, IntPtr unused)
            {
                if (IsWindowVisible(window) && GetWindowTextLength(window) > 0 &&
                    String.Equals(ProcessName(window), "nikke", StringComparison.OrdinalIgnoreCase))
                    candidates.Add(window);
                return true;
            }, IntPtr.Zero);
            if (candidates.Count != 1)
                return false;
            return BringGameToFront(candidates[0]);
        }

        public static bool BringGameToFront(IntPtr target)
        {
            if (!String.Equals(ProcessName(target), "nikke", StringComparison.OrdinalIgnoreCase))
                return false;
            if (target == GetForegroundWindow())
                return true;
            if (IsIconic(target))
                ShowWindowAsync(target, 9);
            return SetForegroundWindow(target);
        }

        public static WindowFrame Capture(IntPtr window)
        {
            Rectangle client = GetGameClient(window);
            if (!SupportsClientSize(client.Size))
                throw new InvalidOperationException(String.Format(
                    "游戏内容区为 {0}×{1}，当前采集支持 16:9 和 16:10 横屏布局。", client.Width, client.Height));
            Bitmap bitmap = new Bitmap(client.Width, client.Height, PixelFormat.Format32bppRgb);
            try
            {
                using (Graphics graphics = Graphics.FromImage(bitmap))
                    graphics.CopyFromScreen(client.Location, Point.Empty, client.Size, CopyPixelOperation.SourceCopy);
                if (GetGameClient(window) != client)
                    throw new InvalidOperationException("The NIKKE window moved during capture.");
                WindowFrame frame = NormalizeFrame(window, client, bitmap);
                if (frame.Image == bitmap)
                    bitmap = null;
                return frame;
            }
            finally
            {
                if (bitmap != null)
                    bitmap.Dispose();
            }
        }

        internal static bool SupportsClientSize(Size size)
        {
            return size.Width > 0 && size.Height > 0 &&
                (MatchesAspect(size, 9) || MatchesAspect(size, 10));
        }

        private static bool MatchesAspect(Size size, int heightRatio)
        {
            return Math.Abs((long)size.Width * heightRatio - (long)size.Height * 16) <= 16;
        }

        internal static WindowFrame NormalizeFrame(IntPtr window, Rectangle client, Bitmap bitmap)
        {
            Rectangle source = new Rectangle(Point.Empty, bitmap.Size);
            if (MatchesAspect(bitmap.Size, 10))
            {
                int contentHeight = (int)Math.Round(bitmap.Width * (double)ReferenceHeight / ReferenceWidth);
                int top = (bitmap.Height - contentHeight) / 2;
                int bottom = top + contentHeight;
                if (top >= 4 && bitmap.Height - bottom >= 4 &&
                    HasHorizontalBars(bitmap, top, bottom))
                    source = new Rectangle(0, top, bitmap.Width, contentHeight);
            }

            Rectangle viewport = source;
            viewport.Offset(client.Location);
            if (source.Size == new Size(ReferenceWidth, ReferenceHeight))
            {
                Bitmap image = source.Size == bitmap.Size ? bitmap : bitmap.Clone(source, PixelFormat.Format32bppRgb);
                return new WindowFrame(window, client, viewport, image);
            }

            Bitmap scaled = new Bitmap(ReferenceWidth, ReferenceHeight, PixelFormat.Format32bppRgb);
            try
            {
                using (Graphics graphics = Graphics.FromImage(scaled))
                using (ImageAttributes attributes = new ImageAttributes())
                {
                    graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
                    attributes.SetWrapMode(WrapMode.TileFlipXY);
                    graphics.DrawImage(bitmap, new Rectangle(0, 0, ReferenceWidth, ReferenceHeight),
                        source.X, source.Y, source.Width, source.Height, GraphicsUnit.Pixel, attributes);
                }
                return new WindowFrame(window, client, viewport, scaled);
            }
            catch
            {
                scaled.Dispose();
                throw;
            }
        }

        private static bool HasHorizontalBars(Bitmap bitmap, int top, int bottom)
        {
            // Keep the top samples clear of the floating capture notice.
            if (!IsBlackBand(bitmap, 0, top, bitmap.Width / 2) ||
                !IsBlackBand(bitmap, bottom, bitmap.Height - bottom, bitmap.Width))
                return false;

            // The artwork can be dark near both edges. Check farther inside for a visible page.
            for (int row = 1; row <= 3; row++)
                if (HasVisiblePixels(bitmap, top + (bottom - top) * row / 4, bitmap.Width))
                    return true;
            return false;
        }

        private static bool IsBlackBand(Bitmap bitmap, int start, int height, int sampleWidth)
        {
            for (int row = 1; row <= 7; row++)
                if (HasVisiblePixels(bitmap, start + (height - 1) * row / 8, sampleWidth))
                    return false;
            return true;
        }

        private static bool HasVisiblePixels(Bitmap bitmap, int y, int sampleWidth)
        {
            int nonBlack = 0;
            for (int column = 1; column <= 48; column++)
            {
                Color pixel = bitmap.GetPixel(sampleWidth * column / 49, y);
                if ((pixel.R > 20 || pixel.G > 20 || pixel.B > 20) && ++nonBlack >= 3)
                    return true;
            }
            return false;
        }

        public static void Click(WindowFrame frame, int x, int y)
        {
            AimAt(frame, x, y);
            SendMouse(new MouseInput { Flags = MouseLeftDown });
            try { Thread.Sleep(65); }
            finally { SendMouse(new MouseInput { Flags = MouseLeftUp }); }
        }

        public static void Scroll(WindowFrame frame, int x, int y, int notches)
        {
            AimAt(frame, x, y);
            SendMouse(new MouseInput { Flags = MouseWheel, Data = unchecked((uint)(notches * 120)) });
        }

        public static string FindWindowObstruction(WindowFrame frame, Rectangle referenceArea)
        {
            for (int row = 1; row <= 3; row++)
                for (int column = 1; column <= 3; column++)
                {
                    int x = referenceArea.X + referenceArea.Width * column / 4;
                    int y = referenceArea.Y + referenceArea.Height * row / 4;
                    IntPtr hit = GetAncestor(WindowFromPoint(frame.ReferencePoint(x, y)), RootWindow);
                    if (hit != IntPtr.Zero && hit != frame.Window)
                        return ProcessName(hit) ?? "其他窗口";
                }
            return null;
        }

        private static void AimAt(WindowFrame frame, int x, int y)
        {
            Rectangle client = GetGameClient(frame.Window);
            if (client != frame.Client)
                throw new InvalidOperationException("The NIKKE window moved after capture.");
            if (x < 0 || x >= ReferenceWidth || y < 0 || y >= ReferenceHeight)
                throw new ArgumentOutOfRangeException("x", "The click target must be inside the reference image.");
            Point target = frame.ReferencePoint(x, y);
            if (!frame.Viewport.Contains(target) || GetAncestor(WindowFromPoint(target), RootWindow) != frame.Window)
                throw new InvalidOperationException("The click target is outside the visible NIKKE window.");
            int screenLeft = GetSystemMetrics(76);
            int screenTop = GetSystemMetrics(77);
            int screenWidth = GetSystemMetrics(78);
            int screenHeight = GetSystemMetrics(79);
            SendMouse(new MouseInput {
                X = (int)(((long)(target.X - screenLeft) * 65536 + screenWidth / 2) / screenWidth),
                Y = (int)(((long)(target.Y - screenTop) * 65536 + screenHeight / 2) / screenHeight),
                Flags = MouseAbsoluteMove
            });
            Thread.Sleep(55);
            Point cursor;
            if (GetGameClient(frame.Window) != client ||
                !GetCursorPos(out cursor) || Math.Abs(cursor.X - target.X) > 2 || Math.Abs(cursor.Y - target.Y) > 2 ||
                GetAncestor(WindowFromPoint(cursor), RootWindow) != frame.Window)
                throw new InvalidOperationException("The click target changed before input.");

        }

        public static void TypeText(WindowFrame frame, string text)
        {
            Input[] inputs = new Input[text.Length * 2];
            for (int i = 0; i < text.Length; i++)
            {
                inputs[2 * i] = new Input {
                    Type = KeyboardInputType,
                    Data = new InputData { Keyboard = new KeyboardInput { Scan = text[i], Flags = KeyUnicode } }
                };
                inputs[2 * i + 1] = new Input {
                    Type = KeyboardInputType,
                    Data = new InputData { Keyboard = new KeyboardInput { Scan = text[i], Flags = KeyUnicode | KeyUp } }
                };
            }
            if (GetGameClient(frame.Window) != frame.Client)
                throw new InvalidOperationException("The NIKKE window moved before typing.");
            SendInputs(inputs);
        }

        public static bool TryPasteText(WindowFrame frame, string text, CancellationToken cancellation)
        {
            bool sent = false;
            Exception failure = null;
            Thread worker = new Thread(delegate()
            {
                try { sent = PasteUnicodeText(frame, text, cancellation); }
                catch (Exception error) { failure = error; }
            });
            worker.IsBackground = true;
            worker.SetApartmentState(ApartmentState.STA);
            worker.Start();
            worker.Join();
            if (failure != null)
                ExceptionDispatchInfo.Capture(failure).Throw();
            return sent;
        }

        private static bool PasteUnicodeText(WindowFrame frame, string text, CancellationToken cancellation)
        {
            cancellation.ThrowIfCancellationRequested();
            UsePhysicalPixels();
            if (GetGameClient(frame.Window) != frame.Client)
                throw new InvalidOperationException("The NIKKE window moved before pasting.");
            uint previousSequence = GetClipboardSequenceNumber();
            if (previousSequence == 0)
                return false;
            IDataObject previous;
            DataObject temporary = new DataObject();
            temporary.SetText(text, TextDataFormat.UnicodeText);
            try
            {
                previous = Clipboard.GetDataObject();
                if (GetClipboardSequenceNumber() != previousSequence)
                    return false;
                Clipboard.SetDataObject(temporary, false, 2, 40);
            }
            catch (ExternalException)
            {
                return false;
            }

            uint sequence = GetClipboardSequenceNumber();
            try
            {
                // Render the text so the game can paste it while the STA thread is waiting.
                if (OleFlushClipboard() < 0)
                    return false;
                sequence = GetClipboardSequenceNumber();
                try
                {
                    if (!String.Equals(Clipboard.GetText(TextDataFormat.UnicodeText), text, StringComparison.Ordinal))
                    {
                        sequence = 0;
                        return false;
                    }
                }
                catch (ExternalException) { return false; }
                cancellation.ThrowIfCancellationRequested();
                if (GetGameClient(frame.Window) != frame.Client)
                    throw new InvalidOperationException("The NIKKE window moved before pasting.");
                if (sequence == 0 || GetClipboardSequenceNumber() != sequence)
                    return false;

                SendInputs(new[] {
                    KeyboardKey(0x11, 0), KeyboardKey(0x56, 0),
                    KeyboardKey(0x56, KeyUp), KeyboardKey(0x11, KeyUp)
                });
                cancellation.WaitHandle.WaitOne(400);
                cancellation.ThrowIfCancellationRequested();
                return true;
            }
            finally
            {
                if (sequence != 0 && GetClipboardSequenceNumber() == sequence)
                {
                    if (previous == null)
                        Clipboard.Clear();
                    else
                        Clipboard.SetDataObject(previous, true, 4, 50);
                }
            }
        }

        private static Input KeyboardKey(ushort key, uint flags)
        {
            return new Input {
                Type = KeyboardInputType,
                Data = new InputData { Keyboard = new KeyboardInput { Key = key, Flags = flags } }
            };
        }

        private static void SendMouse(MouseInput mouse)
        {
            SendInputs(new[] { new Input { Data = new InputData { Mouse = mouse } } });
        }

        private static void SendInputs(Input[] inputs)
        {
            if (SendInput((uint)inputs.Length, inputs, Marshal.SizeOf(typeof(Input))) != inputs.Length)
                throw new InvalidOperationException("SendInput failed. Check the process elevation of NIKKE and the collector.");
        }

        private static Rectangle GetGameClient(IntPtr window)
        {
            IntPtr foreground = GetForegroundWindow();
            string process = ProcessName(foreground);
            if (window == IntPtr.Zero || window != foreground || !String.Equals(process, "nikke", StringComparison.OrdinalIgnoreCase))
            {
                process = process ?? "未知";
                var failure = new InvalidOperationException("NIKKE 已失去前台。当前前台进程「" + process + "」。");
                failure.Data["NikkeForegroundProcess"] = process;
                throw failure;
            }
            NativeRect bounds;
            Point origin = Point.Empty;
            if (!GetClientRect(window, out bounds) || !ClientToScreen(window, ref origin))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            return new Rectangle(origin.X, origin.Y, bounds.Right - bounds.Left, bounds.Bottom - bounds.Top);
        }

        private static string ProcessName(IntPtr window)
        {
            uint processId;
            if (window == IntPtr.Zero || GetWindowThreadProcessId(window, out processId) == 0)
                return null;
            try
            {
                using (Process process = Process.GetProcessById((int)processId))
                    return process.ProcessName;
            }
            catch (ArgumentException)
            {
                return null;
            }
            catch (Win32Exception)
            {
                return null;
            }
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct NativeRect
        {
            public int Left, Top, Right, Bottom;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct MouseInput
        {
            public int X, Y;
            public uint Data, Flags, Time;
            public UIntPtr ExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct KeyboardInput
        {
            public ushort Key, Scan;
            public uint Flags, Time;
            public UIntPtr ExtraInfo;
        }

        [StructLayout(LayoutKind.Explicit)]
        private struct InputData
        {
            [FieldOffset(0)] public MouseInput Mouse;
            [FieldOffset(0)] public KeyboardInput Keyboard;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct Input
        {
            public uint Type;
            public InputData Data;
        }

        private delegate bool EnumerateWindow(IntPtr window, IntPtr argument);

        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumerateWindow callback, IntPtr argument);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetWindowTextLength(IntPtr window);
        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr window);
        [DllImport("user32.dll")]
        private static extern bool IsIconic(IntPtr window);
        [DllImport("user32.dll")]
        private static extern bool ShowWindowAsync(IntPtr window, int show);
        [DllImport("user32.dll")]
        private static extern bool SetForegroundWindow(IntPtr window);
        [DllImport("user32.dll")]
        private static extern short GetAsyncKeyState(int key);
        [DllImport("user32.dll")]
        private static extern uint GetClipboardSequenceNumber();
        [DllImport("ole32.dll")]
        private static extern int OleFlushClipboard();
        [DllImport("user32.dll")]
        private static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);
        [DllImport("user32.dll")]
        private static extern bool UnregisterHotKey(IntPtr window, int id);
        [DllImport("user32.dll")]
        private static extern int GetSystemMetrics(int index);
        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
        [DllImport("user32.dll", SetLastError = true)]
        private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool GetClientRect(IntPtr window, out NativeRect rectangle);
        [DllImport("user32.dll")]
        private static extern bool GetWindowRect(IntPtr window, out NativeRect rectangle);
        [DllImport("user32.dll", EntryPoint = "GetWindowLongW")]
        private static extern int GetWindowLong(IntPtr window, int index);
        [DllImport("user32.dll", EntryPoint = "SetWindowLongW")]
        private static extern int SetWindowLong(IntPtr window, int index, int value);
        [DllImport("user32.dll")]
        private static extern bool SetWindowPos(IntPtr window, IntPtr insertAfter, int x, int y, int width, int height, uint flags);
        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool ClientToScreen(IntPtr window, ref Point point);
        [DllImport("user32.dll")]
        private static extern IntPtr WindowFromPoint(Point point);
        [DllImport("user32.dll")]
        private static extern IntPtr GetAncestor(IntPtr window, uint flags);
        [DllImport("user32.dll")]
        private static extern bool GetCursorPos(out Point point);
        [DllImport("user32.dll", SetLastError = true)]
        private static extern uint SendInput(uint count, Input[] inputs, int size);
    }
}
