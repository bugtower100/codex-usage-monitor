using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;

namespace CodexRateMonitorNative
{
    // Shared by the overlay and appearance preview. Keep one decoded image,
    // release its source file immediately, and do not poll the disk per frame.
    internal static class MascotImageCache
    {
        private const long MaximumFileBytes = 20L * 1024 * 1024;
        private const long MaximumPixels = 16L * 1024 * 1024;
        private const int MaximumImageEdge = 8192;
        private static readonly object Sync = new object();
        private static string cachedPath;
        private static Bitmap cachedImage;
        private static long cachedLength = -1;
        private static DateTime cachedWriteUtc = DateTime.MinValue;
        private static DateTime nextCheckUtc = DateTime.MinValue;

        public static Size GetSize(MascotSettings settings)
        {
            lock (Sync)
            {
                Refresh(settings);
                return cachedImage == null ? Size.Empty : cachedImage.Size;
            }
        }

        public static bool Draw(Graphics graphics, RectangleF bounds, MascotSettings settings)
        {
            if (graphics == null) throw new ArgumentNullException("graphics");
            if (bounds.Width <= 0 || bounds.Height <= 0) return false;
            lock (Sync)
            {
                Refresh(settings);
                if (cachedImage == null) return false;
                GraphicsState state = graphics.Save();
                try
                {
                    graphics.CompositingMode = CompositingMode.SourceOver;
                    graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
                    using (var attributes = new ImageAttributes())
                    {
                        attributes.SetWrapMode(WrapMode.TileFlipXY);
                        var corners = new PointF[]
                        {
                            new PointF(bounds.Left, bounds.Top),
                            new PointF(bounds.Right, bounds.Top),
                            new PointF(bounds.Left, bounds.Bottom)
                        };
                        graphics.DrawImage(cachedImage, corners,
                            new RectangleF(0, 0, cachedImage.Width, cachedImage.Height),
                            GraphicsUnit.Pixel, attributes);
                    }
                }
                finally { graphics.Restore(state); }
                return true;
            }
        }

        public static void Clear()
        {
            lock (Sync) ResetEntry(null);
        }

        private static void Refresh(MascotSettings settings)
        {
            string path = settings == null || !settings.Enabled
                ? null : ResolveLocalPath(settings.ImagePath);
            if (path == null)
            {
                ResetEntry(null);
                return;
            }

            bool changedPath = !string.Equals(path, cachedPath, StringComparison.OrdinalIgnoreCase);
            if (changedPath) ResetEntry(path);
            DateTime now = DateTime.UtcNow;
            if (!changedPath && now < nextCheckUtc) return;
            nextCheckUtc = now.AddSeconds(1);

            try
            {
                string driveRoot = Path.GetPathRoot(path);
                if (Environment.OSVersion.Platform == PlatformID.Win32NT &&
                    !string.IsNullOrEmpty(driveRoot) &&
                    new DriveInfo(driveRoot).DriveType == DriveType.Network)
                {
                    ReplaceImage(null);
                    cachedLength = -1;
                    cachedWriteUtc = DateTime.MinValue;
                    return;
                }
                var file = new FileInfo(path);
                file.Refresh();
                if (!file.Exists || file.Length <= 0 || file.Length > MaximumFileBytes)
                {
                    ReplaceImage(null);
                    cachedLength = -1;
                    cachedWriteUtc = DateTime.MinValue;
                    return;
                }
                if (file.Length == cachedLength && file.LastWriteTimeUtc == cachedWriteUtc)
                    return;
                cachedLength = file.Length;
                cachedWriteUtc = file.LastWriteTimeUtc;

                Bitmap replacement = LoadImage(path);
                ReplaceImage(replacement);
            }
            catch (Exception exception)
            {
                // Bad or changing local files must not stop usage monitoring.
                // GDI+ reports invalid images with several exception types.
                if (!(exception is IOException) && !(exception is UnauthorizedAccessException) &&
                    !(exception is ArgumentException) && !(exception is System.Runtime.InteropServices.ExternalException) &&
                    !(exception is OutOfMemoryException) && !(exception is NotSupportedException) &&
                    !(exception is System.Security.SecurityException))
                    throw;
                ReplaceImage(null);
                if (exception is IOException || exception is UnauthorizedAccessException ||
                    exception is System.Security.SecurityException)
                {
                    // A temporarily locked/replaced file may become readable
                    // without another timestamp change. Retry on the next poll.
                    cachedLength = -1;
                    cachedWriteUtc = DateTime.MinValue;
                }
            }
        }

        private static Bitmap LoadImage(string path)
        {
            using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read,
                FileShare.ReadWrite | FileShare.Delete))
            using (Image source = Image.FromStream(stream, false, true))
            {
                if (source.Width <= 0 || source.Height <= 0 ||
                    source.Width > MaximumImageEdge || source.Height > MaximumImageEdge ||
                    (long)source.Width * source.Height > MaximumPixels)
                    return null;
                Guid format = source.RawFormat.Guid;
                if (format != ImageFormat.Png.Guid && format != ImageFormat.Jpeg.Guid &&
                    format != ImageFormat.Bmp.Guid)
                    return null;

                var image = new Bitmap(source.Width, source.Height, PixelFormat.Format32bppPArgb);
                try
                {
                    using (Graphics graphics = Graphics.FromImage(image))
                    {
                        graphics.CompositingMode = CompositingMode.SourceCopy;
                        graphics.Clear(Color.Transparent);
                        graphics.DrawImage(source, new Rectangle(0, 0, image.Width, image.Height),
                            0, 0, source.Width, source.Height, GraphicsUnit.Pixel);
                    }
                    return image;
                }
                catch { image.Dispose(); throw; }
            }
        }

        private static string ResolveLocalPath(string value)
        {
            if (string.IsNullOrWhiteSpace(value)) return null;
            string path = value.Trim();
            // Do not resolve a theme image through HTTP, a file URL, UNC, or
            // Windows device paths. An ordinary local drive path is allowed.
            if (path.StartsWith("\\\\", StringComparison.Ordinal) ||
                path.StartsWith("//", StringComparison.Ordinal) ||
                path.IndexOf("://", StringComparison.Ordinal) >= 0)
                return null;
            int colon = path.IndexOf(':');
            if (colon >= 0 && (colon != 1 || !char.IsLetter(path[0]) ||
                path.Length < 3 || (path[2] != '\\' && path[2] != '/')))
                return null;
            if (colon >= 0 && path.IndexOf(':', colon + 1) >= 0) return null;

            try
            {
                if (!Path.IsPathRooted(path))
                    path = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, path);
                path = Path.GetFullPath(path);
                if (path.StartsWith("\\\\", StringComparison.Ordinal) ||
                    path.StartsWith("//", StringComparison.Ordinal))
                    return null;
                string extension = Path.GetExtension(path);
                if (!string.Equals(extension, ".png", StringComparison.OrdinalIgnoreCase) &&
                    !string.Equals(extension, ".jpg", StringComparison.OrdinalIgnoreCase) &&
                    !string.Equals(extension, ".jpeg", StringComparison.OrdinalIgnoreCase) &&
                    !string.Equals(extension, ".bmp", StringComparison.OrdinalIgnoreCase))
                    return null;
                return path;
            }
            catch (ArgumentException) { return null; }
            catch (NotSupportedException) { return null; }
            catch (PathTooLongException) { return null; }
            catch (System.Security.SecurityException) { return null; }
        }

        private static void ReplaceImage(Bitmap replacement)
        {
            Bitmap previous = cachedImage;
            cachedImage = replacement;
            if (previous != null) previous.Dispose();
        }

        private static void ResetEntry(string path)
        {
            ReplaceImage(null);
            cachedPath = path;
            cachedLength = -1;
            cachedWriteUtc = DateTime.MinValue;
            nextCheckUtc = DateTime.MinValue;
        }
    }
}
