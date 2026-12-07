using System;
using System.Drawing;

namespace CodexRateMonitorNative
{
    // All dimensions are logical 96-DPI pixels. The renderer applies the
    // user scale and monitor DPI once to this complete composition.
    internal sealed class OverlayLayout
    {
        internal const int BotanicalHeaderHeight = 24;

        public Size TotalSize { get; private set; }
        public RectangleF PanelBounds { get; private set; }
        public RectangleF StatusBounds { get; private set; }
        public RectangleF[] UsageBounds { get; private set; }
        public RectangleF CreditsBounds { get; private set; }
        public RectangleF MascotBounds { get; private set; }
        public RectangleF TaskToggleBounds { get; private set; }
        public bool HasMascot { get { return !MascotBounds.IsEmpty; } }

        public static OverlayLayout Create(MonitorSettings settings, int usageCount,
            bool hasCredits, Size mascotSourceSize)
        {
            if (settings == null) throw new ArgumentNullException("settings");
            usageCount = Math.Max(1, Math.Min(2, usageCount));
            OverlayLayoutSettings options = settings.Layout ?? new OverlayLayoutSettings();
            MascotSettings mascot = settings.Mascot ?? new MascotSettings();
            int ornamentHeight = settings.Style != null &&
                string.Equals(settings.Style.Ornament, "botanical", StringComparison.OrdinalIgnoreCase)
                ? BotanicalHeaderHeight : 0;
            bool stacked = settings.DisplayLines == "2";
            int cardWidth = Dimension(options.StackedCardWidth, 246, 180, 640);
            int usageHeight = Dimension(options.UsageRowHeight, 33, 24, 100);
            int creditsHeight = Dimension(options.CreditsRowHeight, 22, 22, 120);
            int gap = Dimension(options.RowGap, 6, 0, 32);
            int panelWidth;
            int panelHeight;
            var usageBounds = new RectangleF[usageCount];
            RectangleF creditsBounds = RectangleF.Empty;
            RectangleF statusBounds;

            if (stacked)
            {
                int usageAreaHeight = usageCount * usageHeight + (usageCount - 1) * gap;
                panelWidth = cardWidth + 6;
                panelHeight = 6 + usageAreaHeight + (hasCredits ? gap + creditsHeight : 0);
                for (int index = 0; index < usageCount; index++)
                    usageBounds[index] = new RectangleF(3,
                        3 + index * (usageHeight + gap), cardWidth, usageHeight);
                statusBounds = new RectangleF(3, 3, cardWidth, usageAreaHeight);
                if (hasCredits)
                    creditsBounds = new RectangleF(3, 3 + usageAreaHeight + gap,
                        cardWidth, creditsHeight);
            }
            else
            {
                // Preserve the original inline widths and gutters. A taller
                // credit card only increases this row's height.
                int inlineHeight = hasCredits ? Math.Max(30, creditsHeight) : 30;
                panelWidth = (usageCount + (hasCredits ? 1 : 0)) * 232 + 6;
                panelHeight = inlineHeight + 10;
                float usageTop = 5 + (inlineHeight - 30) / 2f;
                for (int index = 0; index < usageCount; index++)
                    usageBounds[index] = new RectangleF(5 + index * 232, usageTop, 228, 30);
                statusBounds = new RectangleF(5, usageTop, usageCount * 232 - 4, 30);
                if (hasCredits)
                    creditsBounds = new RectangleF(5 + usageCount * 232, 5, 228, inlineHeight);
            }

            // Keep the interactive task footer out of click-through attachment
            // mode. The tray's Tasks command remains available in either mode.
            RectangleF taskToggleBounds = RectangleF.Empty;
            if (settings.OverlayMode == "desktop" && settings.Tasks != null && settings.Tasks.Enabled)
            {
                taskToggleBounds = new RectangleF(3, panelHeight, panelWidth - 6, 26);
                panelHeight += 28;
            }

            int imageWidth = 0;
            int imageHeight = 0;
            int headerHeight = 0;
            if (mascot.Enabled && mascotSourceSize.Width > 0 && mascotSourceSize.Height > 0)
            {
                int maxHeight = Dimension(mascot.Height, 100, 32, 320);
                int maxWidth = Dimension(mascot.MaxWidth, 260, 32, 640);
                double fit = Math.Min((double)maxWidth / mascotSourceSize.Width,
                    (double)maxHeight / mascotSourceSize.Height);
                imageWidth = Math.Max(1, Math.Min(maxWidth,
                    (int)Math.Round(mascotSourceSize.Width * fit)));
                imageHeight = Math.Max(1, Math.Min(maxHeight,
                    (int)Math.Round(mascotSourceSize.Height * fit)));
                headerHeight = imageHeight + Dimension(mascot.Gap, 0, 0, 40);
            }

            int totalWidth = Math.Max(panelWidth, imageWidth);
            float panelLeft = (totalWidth - panelWidth) / 2f;
            // Reserve a separate ornament band inside the panel. Move every
            // content and hit rectangle together; the mascot header stays put.
            int contentTop = headerHeight + ornamentHeight;
            for (int index = 0; index < usageBounds.Length; index++)
                usageBounds[index].Offset(panelLeft, contentTop);
            statusBounds.Offset(panelLeft, contentTop);
            if (hasCredits) creditsBounds.Offset(panelLeft, contentTop);
            if (!taskToggleBounds.IsEmpty) taskToggleBounds.Offset(panelLeft, contentTop);
            panelHeight += ornamentHeight;

            RectangleF imageBounds = RectangleF.Empty;
            if (imageHeight > 0)
            {
                float imageLeft = (totalWidth - imageWidth) / 2f;
                if (string.Equals(mascot.Alignment, "left", StringComparison.OrdinalIgnoreCase))
                    imageLeft = 0;
                else if (string.Equals(mascot.Alignment, "right", StringComparison.OrdinalIgnoreCase))
                    imageLeft = totalWidth - imageWidth;
                imageBounds = new RectangleF(imageLeft, 0, imageWidth, imageHeight);
            }

            return new OverlayLayout
            {
                TotalSize = new Size(totalWidth, panelHeight + headerHeight),
                PanelBounds = new RectangleF(panelLeft, headerHeight, panelWidth, panelHeight),
                StatusBounds = statusBounds,
                UsageBounds = usageBounds,
                CreditsBounds = creditsBounds,
                MascotBounds = imageBounds,
                TaskToggleBounds = taskToggleBounds
            };
        }

        private static int Dimension(double value, int fallback, int minimum, int maximum)
        {
            if (double.IsNaN(value) || double.IsInfinity(value)) value = fallback;
            return (int)Math.Round(Math.Max(minimum, Math.Min(maximum, value)));
        }
    }
}
