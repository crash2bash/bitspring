using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Capture;
using Windows.Graphics.DirectX;
using Windows.Graphics.DirectX.Direct3D11;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace BitSpring.App;

/// <summary>
/// For development only (<c>--snapshot file.png</c>): once the window has drawn its first frames,
/// takes it as the compositor shows it, Mica and all, writes it as a PNG and closes the app. For
/// putting the app beside the design mock. The picture comes from Windows.Graphics.Capture, which
/// reads the window's own composed surface from the desktop window manager: it needs no window
/// in front, and the user's screen is left alone. (XAML's RenderTargetBitmap leaves the system
/// backdrop out, and copying the screen with GDI gives WinUI 3's content back black.)
/// <para>
/// Where the compositor's picture can't be had (a process in a job that limits its UI, as
/// some agent and CI shells start it, gets its content shown black), <c>--snapshot-xaml</c>
/// takes XAML's own drawing of the content instead: everything but the backdrop, which the
/// brand's ground stands in for, and the caption buttons, which are the system's. A panel open
/// over the window (<c>--open=output</c>) is drawn apart, beside it: <c>file-popup1.png</c>.
/// </para>
/// </summary>
internal static class Snapshot
{
    /// <summary>Long enough for Mica to come in, the cover to decode and the meters to rise.</summary>
    private static readonly TimeSpan Settle = TimeSpan.FromSeconds(3);

    public static async Task TakeAsync(Window window, nint hwnd, string path, bool xaml)
    {
        await Task.Delay(Settle);
        try
        {
            var (bitmap, filled) = xaml ? await DrawAsync(window.Content) : await CaptureAsync(hwnd);
            using (bitmap)
            {
                await WritePngAsync(path, bitmap, filled);
            }
            if (xaml)
            {
                await DrawPopupsAsync(window.Content, path);
            }
        }
        catch (Exception e)
        {
            await File.WriteAllTextAsync(path + ".error.txt", e.ToString());
        }
        window.Close();
    }

    /// <summary>One frame of the window, as a bitmap in memory.</summary>
    private static async Task<(SoftwareBitmap Bitmap, BitmapBounds Filled)> CaptureAsync(nint hwnd)
    {
        var item = Interop.CaptureItemFor(hwnd);
        using var device = Interop.CreateDevice();
        using var pool = Direct3D11CaptureFramePool.CreateFreeThreaded(device, DirectXPixelFormat.B8G8R8A8UIntNormalized, 1, item.Size);
        using var session = pool.CreateCaptureSession(item);
        if (OperatingSystem.IsWindowsVersionAtLeast(10, 0, 19041))
        {
            session.IsCursorCaptureEnabled = false;
        }
        // No yellow frame around the window while it is captured: the window is unseen, and so is
        // this. Windows 10 (before build 20348) has no such switch and draws the frame regardless.
        if (OperatingSystem.IsWindowsVersionAtLeast(10, 0, 20348))
        {
            try
            {
                session.IsBorderRequired = false;
            }
            catch (Exception)
            {
                // Refused (the system's capture settings): the frame stays, in a picture no one sees.
            }
        }
        var arrived = new TaskCompletionSource<Direct3D11CaptureFrame>(TaskCreationOptions.RunContinuationsAsynchronously);
        pool.FrameArrived += (sender, _) =>
        {
            if (sender.TryGetNextFrame() is { } frame && !arrived.TrySetResult(frame))
            {
                frame.Dispose();
            }
        };
        session.StartCapture();
        using var first = await arrived.Task.WaitAsync(TimeSpan.FromSeconds(5));
        var bitmap = await SoftwareBitmap.CreateCopyFromSurfaceAsync(first.Surface, BitmapAlphaMode.Ignore);
        // The pool's texture can be larger than the window: only what the window filled is kept.
        return (bitmap, new BitmapBounds { Width = (uint)first.ContentSize.Width, Height = (uint)first.ContentSize.Height });
    }

    /// <summary>XAML's drawing of the content, laid over the brand's ground where it is see-through.</summary>
    private static async Task<(SoftwareBitmap Bitmap, BitmapBounds Filled)> DrawAsync(UIElement content)
    {
        var target = new RenderTargetBitmap();
        await target.RenderAsync(content);
        var buffer = await target.GetPixelsAsync();
        var pixels = new byte[buffer.Length];
        using (var reader = DataReader.FromBuffer(buffer))
        {
            reader.ReadBytes(pixels);
        }
        // Premultiplied BGRA: what shows through is the ground's colour times what is left.
        var ground = Theme.Palette.Ground;
        for (int i = 0; i < pixels.Length; i += 4)
        {
            int clear = 255 - pixels[i + 3];
            pixels[i] = (byte)(pixels[i] + ground.B * clear / 255);
            pixels[i + 1] = (byte)(pixels[i + 1] + ground.G * clear / 255);
            pixels[i + 2] = (byte)(pixels[i + 2] + ground.R * clear / 255);
            pixels[i + 3] = 255;
        }
        var bitmap = new SoftwareBitmap(BitmapPixelFormat.Bgra8, target.PixelWidth, target.PixelHeight, BitmapAlphaMode.Ignore);
        using (var writer = new DataWriter())
        {
            writer.WriteBytes(pixels);
            bitmap.CopyFromBuffer(writer.DetachBuffer());
        }
        return (bitmap, new BitmapBounds { Width = (uint)target.PixelWidth, Height = (uint)target.PixelHeight });
    }

    /// <summary>The flyouts open over the content (XAML draws them apart from it), each to a file of its own.</summary>
    private static async Task DrawPopupsAsync(UIElement content, string path)
    {
        int n = 0;
        foreach (var popup in VisualTreeHelper.GetOpenPopupsForXamlRoot(content.XamlRoot))
        {
            // (The light-dismiss layer and the like have nothing to draw.)
            if (popup.Child is not { ActualSize: { X: >= 1, Y: >= 1 } } child)
            {
                continue;
            }
            // A flyout's presenter comes back from XAML's renderer empty; the frame its template
            // draws (its first child) comes back whole.
            var drawn = child is Control && VisualTreeHelper.GetChildrenCount(child) > 0 ? (UIElement)VisualTreeHelper.GetChild(child, 0) : child;
            var (bitmap, filled) = await DrawAsync(drawn);
            using (bitmap)
            {
                await WritePngAsync($"{Path.ChangeExtension(path, null)}-popup{++n}.png", bitmap, filled);
            }
        }
    }

    private static async Task WritePngAsync(string path, SoftwareBitmap bitmap, BitmapBounds filled)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        using var memory = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, memory);
        encoder.SetSoftwareBitmap(bitmap);
        encoder.BitmapTransform.Bounds = filled;
        await encoder.FlushAsync();
        var png = new byte[memory.Size];
        memory.Seek(0);
        using var reader = new DataReader(memory);
        await reader.LoadAsync((uint)memory.Size);
        reader.ReadBytes(png);
        await File.WriteAllBytesAsync(path, png);
    }

    /// <summary>The COM side of Windows.Graphics.Capture: a capture item for a window, and a Direct3D device to capture with.</summary>
    private static unsafe class Interop
    {
        private static readonly Guid CaptureItemInterop = new("3628E81B-3CAC-4C60-B7F4-23CE0E0C3356");
        private static readonly Guid CaptureItem = new("79C3F95B-31F7-4EC2-A464-632EF5D30760");
        private static readonly Guid DxgiDevice = new("54EC77FA-1377-44E6-8C32-88FD5F44C84C");

        public static GraphicsCaptureItem CaptureItemFor(nint hwnd)
        {
            const string className = "Windows.Graphics.Capture.GraphicsCaptureItem";
            Marshal.ThrowExceptionForHR(WindowsCreateString(className, (uint)className.Length, out nint name));
            try
            {
                var iid = CaptureItemInterop;
                Marshal.ThrowExceptionForHR(RoGetActivationFactory(name, ref iid, out nint factory));
                try
                {
                    // IGraphicsCaptureItemInterop::CreateForWindow, the first method after IUnknown's three.
                    var createForWindow = (delegate* unmanaged[Stdcall]<nint, nint, Guid*, nint*, int>)(*(nint**)factory)[3];
                    var itemIid = CaptureItem;
                    nint abi;
                    Marshal.ThrowExceptionForHR(createForWindow(factory, hwnd, &itemIid, &abi));
                    try
                    {
                        return GraphicsCaptureItem.FromAbi(abi);
                    }
                    finally
                    {
                        Marshal.Release(abi);
                    }
                }
                finally
                {
                    Marshal.Release(factory);
                }
            }
            finally
            {
                WindowsDeleteString(name);
            }
        }

        public static IDirect3DDevice CreateDevice()
        {
            const int Hardware = 1;
            const uint BgraSupport = 0x20;
            const uint SdkVersion = 7;
            Marshal.ThrowExceptionForHR(D3D11CreateDevice(0, Hardware, 0, BgraSupport, 0, 0, SdkVersion, out nint d3d, out _, out nint context));
            try
            {
                var iid = DxgiDevice;
                Marshal.ThrowExceptionForHR(Marshal.QueryInterface(d3d, in iid, out nint dxgi));
                try
                {
                    Marshal.ThrowExceptionForHR(CreateDirect3D11DeviceFromDXGIDevice(dxgi, out nint inspectable));
                    try
                    {
                        return WinRT.MarshalInterface<IDirect3DDevice>.FromAbi(inspectable);
                    }
                    finally
                    {
                        Marshal.Release(inspectable);
                    }
                }
                finally
                {
                    Marshal.Release(dxgi);
                }
            }
            finally
            {
                Marshal.Release(context);
                Marshal.Release(d3d);
            }
        }
    }

    [DllImport("combase.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int WindowsCreateString(string source, uint length, out nint hstring);

    [DllImport("combase.dll", ExactSpelling = true)]
    private static extern int WindowsDeleteString(nint hstring);

    [DllImport("combase.dll", ExactSpelling = true)]
    private static extern int RoGetActivationFactory(nint classId, ref Guid iid, out nint factory);

    [DllImport("d3d11.dll", ExactSpelling = true)]
    private static extern int D3D11CreateDevice(nint adapter, int driverType, nint software, uint flags, nint featureLevels, uint count, uint sdkVersion, out nint device, out int featureLevel, out nint context);

    [DllImport("d3d11.dll", ExactSpelling = true)]
    private static extern int CreateDirect3D11DeviceFromDXGIDevice(nint dxgiDevice, out nint graphicsDevice);
}

/// <summary>The few Win32 calls the app makes itself.</summary>
internal static partial class Win32
{
    [LibraryImport("user32.dll")]
    public static partial uint GetDpiForWindow(nint hwnd);

    private const int ExStyle = -20;
    private const nint Layered = 0x80000;
    private const nint Transparent = 0x20;
    private const nint NoActivate = 0x08000000;
    private const uint Alpha = 0x2;

    /// <summary>
    /// The window drawn wholly transparent (a layered window at alpha 0), let through by the
    /// pointer (WS_EX_TRANSPARENT) and never activated by a click or by Windows
    /// (WS_EX_NOACTIVATE): on the screen, and never seen there.
    /// </summary>
    public static void MakeUnseen(nint hwnd)
    {
        SetWindowLongPtr(hwnd, ExStyle, GetWindowLongPtr(hwnd, ExStyle) | Layered | Transparent | NoActivate);
        SetLayeredWindowAttributes(hwnd, 0, 0, Alpha);
    }

    [LibraryImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
    private static partial nint GetWindowLongPtr(nint hwnd, int index);

    [LibraryImport("user32.dll", EntryPoint = "SetWindowLongPtrW")]
    private static partial nint SetWindowLongPtr(nint hwnd, int index, nint value);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetLayeredWindowAttributes(nint hwnd, uint key, byte alpha, uint flags);

    /// <summary>The window to the front (allowed: a second start, which had the user's click, let this process: Program.cs).</summary>
    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool SetForegroundWindow(nint hwnd);
}
