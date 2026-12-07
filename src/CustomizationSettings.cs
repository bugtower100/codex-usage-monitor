using System;
using System.Drawing;
using System.Globalization;

namespace CodexRateMonitorNative
{
    internal static class GlassThemeValues
    {
        public const string DefaultTint = "#E5B87445";

        public static string NormalizeMode(string value)
        {
            return string.Equals((value ?? "").Trim(), "acrylic", StringComparison.OrdinalIgnoreCase)
                ? "acrylic" : "none";
        }

        public static Color SafeBackColor(Color color)
        {
            // WinForms BackColor is an opaque GDI fallback. The renderer owns
            // all theme alpha, avoiding unsupported transparent BackColor errors.
            return Color.FromArgb(255, color.R, color.G, color.B);
        }

        public static Color EnsureAlpha(Color color, int minimum)
        {
            return Color.FromArgb(Math.Max(color.A, minimum), color.R, color.G, color.B);
        }
    }

    internal sealed class OverlayLayoutSettings
    {
        public double StackedCardWidth { get; set; }
        public double UsageRowHeight { get; set; }
        public double CreditsRowHeight { get; set; }
        public double RowGap { get; set; }

        public OverlayLayoutSettings()
        {
            StackedCardWidth = 246;
            UsageRowHeight = 33;
            CreditsRowHeight = 22;
            RowGap = 6;
        }

        public void Normalize()
        {
            StackedCardWidth = CustomizationValues.ClampFinite(StackedCardWidth, 180, 640, 246);
            UsageRowHeight = CustomizationValues.ClampFinite(UsageRowHeight, 24, 100, 33);
            CreditsRowHeight = CustomizationValues.ClampFinite(CreditsRowHeight, 22, 120, 22);
            RowGap = CustomizationValues.ClampFinite(RowGap, 0, 32, 6);
        }

        public OverlayLayoutSettings Clone()
        {
            return new OverlayLayoutSettings
            {
                StackedCardWidth = StackedCardWidth,
                UsageRowHeight = UsageRowHeight,
                CreditsRowHeight = CreditsRowHeight,
                RowGap = RowGap
            };
        }
    }

    internal sealed class CountdownSettings
    {
        public bool Enabled { get; set; }
        public bool ShowRemaining { get; set; }
        public double WeeklyWarningHours { get; set; }
        public double CreditsWarningHours { get; set; }
        public string WeeklyColor { get; set; }
        public string CreditsColor { get; set; }

        public CountdownSettings()
        {
            Enabled = true;
            ShowRemaining = true;
            WeeklyWarningHours = 8;
            CreditsWarningHours = 24;
            WeeklyColor = "#93600E";
            CreditsColor = "#80231B";
        }

        public void Normalize()
        {
            WeeklyWarningHours = CustomizationValues.ClampFinite(WeeklyWarningHours, 0, 168, 8);
            CreditsWarningHours = CustomizationValues.ClampFinite(CreditsWarningHours, 0, 720, 24);
            WeeklyColor = CustomizationValues.NormalizeColor(WeeklyColor, "#93600E");
            CreditsColor = CustomizationValues.NormalizeColor(CreditsColor, "#80231B");
        }

        public CountdownSettings Clone()
        {
            return new CountdownSettings
            {
                Enabled = Enabled,
                ShowRemaining = ShowRemaining,
                WeeklyWarningHours = WeeklyWarningHours,
                CreditsWarningHours = CreditsWarningHours,
                WeeklyColor = WeeklyColor,
                CreditsColor = CreditsColor
            };
        }
    }

    internal sealed class MascotSettings
    {
        public bool Enabled { get; set; }
        public string ImagePath { get; set; }
        public double Height { get; set; }
        public double MaxWidth { get; set; }
        public double Gap { get; set; }
        public string Alignment { get; set; }

        public MascotSettings()
        {
            Enabled = false;
            ImagePath = "";
            Height = 100;
            MaxWidth = 260;
            Gap = 0;
            Alignment = "center";
        }

        public void Normalize()
        {
            ImagePath = ImagePath ?? "";
            Height = CustomizationValues.ClampFinite(Height, 32, 320, 100);
            MaxWidth = CustomizationValues.ClampFinite(MaxWidth, 32, 640, 260);
            Gap = CustomizationValues.ClampFinite(Gap, 0, 40, 0);
            Alignment = (Alignment ?? "").Trim().ToLowerInvariant();
            if (Alignment != "left" && Alignment != "center" && Alignment != "right")
                Alignment = "center";
        }

        public MascotSettings Clone()
        {
            return new MascotSettings
            {
                Enabled = Enabled,
                ImagePath = ImagePath,
                Height = Height,
                MaxWidth = MaxWidth,
                Gap = Gap,
                Alignment = Alignment
            };
        }
    }

    internal static class CustomizationValues
    {
        public static double ClampFinite(double value, double minimum, double maximum, double fallback)
        {
            if (double.IsNaN(value) || double.IsInfinity(value)) return fallback;
            return Math.Max(minimum, Math.Min(maximum, value));
        }

        public static string NormalizeColor(string value, string fallback)
        {
            string text = value == null ? null : value.Trim();
            return IsHexColor(text) ? ColorTools.Normalize(text, fallback) : fallback;
        }

        public static bool IsHexColor(string value)
        {
            if (value == null || (value.Length != 7 && value.Length != 9) || value[0] != '#')
                return false;
            for (int i = 1; i < value.Length; i++)
            {
                char c = value[i];
                if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')))
                    return false;
            }
            return true;
        }
    }

    internal static class CountdownDisplay
    {
        public static Color ForWeekly(WindowUsage usage, CountdownSettings config, Color normal, DateTimeOffset now)
        {
            DateTimeOffset deadline;
            if (config == null || !config.Enabled || !TryGetWeeklyDeadline(usage, out deadline))
                return normal;
            double hours = CustomizationValues.ClampFinite(config.WeeklyWarningHours, 0, 168, 8);
            return (deadline - now.ToUniversalTime()).TotalHours <= hours
                ? ColorTools.Parse(CustomizationValues.NormalizeColor(config.WeeklyColor, "#93600E"))
                : normal;
        }

        public static Color ForCredits(DateTime? expiresAt, CountdownSettings config, Color normal, DateTimeOffset now)
        {
            DateTimeOffset deadline;
            if (config == null || !config.Enabled || !TryGetCreditsDeadline(expiresAt, out deadline))
                return normal;
            double hours = CustomizationValues.ClampFinite(config.CreditsWarningHours, 0, 720, 24);
            return (deadline - now.ToUniversalTime()).TotalHours <= hours
                ? ColorTools.Parse(CustomizationValues.NormalizeColor(config.CreditsColor, "#80231B"))
                : normal;
        }

        public static bool TryGetWeeklyDeadline(WindowUsage usage, out DateTimeOffset deadline)
        {
            deadline = default(DateTimeOffset);
            if (usage == null || !usage.ResetsAt.HasValue) return false;
            try
            {
                deadline = DateTimeOffset.FromUnixTimeSeconds(usage.ResetsAt.Value);
                return true;
            }
            catch (ArgumentOutOfRangeException)
            {
                return false;
            }
        }

        public static bool TryGetCreditsDeadline(DateTime? expiresAt, out DateTimeOffset deadline)
        {
            deadline = default(DateTimeOffset);
            if (!expiresAt.HasValue || expiresAt.Value == DateTime.MinValue) return false;
            try
            {
                // ResetCreditsInfo stores local-time snapshots. A legacy
                // Unspecified DateTime has the same local-time meaning; UTC
                // DateTimes retain their explicit offset. Compare only in UTC.
                deadline = new DateTimeOffset(expiresAt.Value).ToUniversalTime();
                return true;
            }
            catch (ArgumentException)
            {
                return false;
            }
        }

        public static string FormatRemaining(DateTimeOffset deadline, DateTimeOffset now, string language)
        {
            string resolved = I18n.ResolveLanguage(language);
            TimeSpan remaining = deadline.ToUniversalTime() - now.ToUniversalTime();
            if (remaining.Ticks <= 0)
                return resolved == "en" ? "Refreshing" : "待刷新";

            // Round up using integer ticks so a positive sub-minute remainder
            // never displays zero, including immediately before a boundary.
            long minutes = remaining.Ticks / TimeSpan.TicksPerMinute;
            if (remaining.Ticks % TimeSpan.TicksPerMinute != 0) minutes++;
            long hours = minutes / 60;
            if (minutes >= 24 * 60)
            {
                long days = hours / 24;
                long dayHours = hours % 24;
                if (resolved == "en")
                    return string.Format(CultureInfo.InvariantCulture, "{0}d {1}h", days, dayHours);
                return string.Format(CultureInfo.InvariantCulture,
                    resolved == "zh-TW" ? "{0}天{1}小時" : "{0}天{1}小时", days, dayHours);
            }
            if (resolved == "en")
                return string.Format(CultureInfo.InvariantCulture, "{0}h {1}m", hours, minutes % 60);
            return string.Format(CultureInfo.InvariantCulture,
                resolved == "zh-TW" ? "{0}小時{1}分" : "{0}小时{1}分", hours, minutes % 60);
        }
    }
}
