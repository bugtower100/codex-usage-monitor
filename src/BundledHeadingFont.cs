using System;
using System.Drawing;
using System.Drawing.Text;
using System.IO;
using System.Runtime.InteropServices;

namespace CodexRateMonitorNative
{
    // One optional face, loaded only when selected. The collection and family
    // outlive every temporary Font returned to a paint pass. Loading never
    // installs the font globally or changes another application's fonts.
    internal static class BundledHeadingFont
    {
        internal const string FamilyName = "LXGW WenKai Lite Medium";
        private static readonly object Gate = new object();
        private static bool attempted;
        private static int attempts;
        private static PrivateFontCollection collection;
        private static FontFamily family;

        internal static bool IsLoaded { get { lock (Gate) return family != null; } }
        internal static int LoadAttempts { get { lock (Gate) return attempts; } }

        internal static bool Matches(string name)
        {
            return string.Equals(name, FamilyName, StringComparison.OrdinalIgnoreCase) ||
                string.Equals(name, "LXGW WenKai Lite", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(name, "霞鹜文楷 轻便版", StringComparison.Ordinal) ||
                string.Equals(name, "霞鹜文楷 轻便版 Medium", StringComparison.Ordinal) ||
                string.Equals(name, "霞鶩文楷 輕便版", StringComparison.Ordinal) ||
                string.Equals(name, "霞鶩文楷 輕便版 Medium", StringComparison.Ordinal);
        }

        internal static Font Create(float size, FontStyle weight)
        {
            lock (Gate)
            {
                if (!attempted) Load();
                if (family == null) return null;
                try
                {
                    FontStyle available = family.IsStyleAvailable(weight) ? weight : FontStyle.Regular;
                    return new Font(family, size, available, GraphicsUnit.Pixel);
                }
                catch (ArgumentException) { return null; }
                catch (ExternalException) { return null; }
            }
        }

        private static void Load()
        {
            attempted = true;
            attempts++;
            PrivateFontCollection candidate = null;
            FontFamily selected = null;
            try
            {
                // A regression harness may load this assembly from a different
                // executable directory; assets belong beside this assembly.
                string root = Path.GetDirectoryName(typeof(BundledHeadingFont).Assembly.Location);
                string path = Path.Combine(root, "resources", "fonts", "LXGWWenKaiLite-Medium.ttf");
                var info = new FileInfo(path);
                if (!info.Exists || info.Length <= 0 || info.Length > 32L * 1024 * 1024) return;
                candidate = new PrivateFontCollection();
                candidate.AddFontFile(path);
                foreach (FontFamily value in candidate.Families)
                {
                    if (selected == null && (Matches(value.Name) || Matches(value.GetName(1033)))) selected = value;
                    else value.Dispose();
                }
                if (selected == null) return;
                // Some malformed faces (or unsupported GDI+ implementations)
                // enumerate a family but cannot provide usable font metrics.
                // Reject that once, before a paint pass can fail repeatedly.
                if (selected.GetEmHeight(FontStyle.Regular) <= 0 ||
                    selected.GetLineSpacing(FontStyle.Regular) <= 0) return;
                collection = candidate;
                family = selected;
                candidate = null;
                selected = null;
                AppDomain.CurrentDomain.ProcessExit += delegate { Release(); };
                AppDomain.CurrentDomain.DomainUnload += delegate { Release(); };
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            catch (ArgumentException) { }
            catch (ExternalException) { }
            finally
            {
                if (selected != null) selected.Dispose();
                if (candidate != null) candidate.Dispose();
            }
        }

        private static void Release()
        {
            lock (Gate)
            {
                if (family != null) { family.Dispose(); family = null; }
                if (collection != null) { collection.Dispose(); collection = null; }
            }
        }
    }
}
