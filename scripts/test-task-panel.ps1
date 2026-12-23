[CmdletBinding()]
param(
    [string]$MonitorPath = '',
    [string]$CaptureDirectory = ''
)

$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$monitorExe = if ([string]::IsNullOrWhiteSpace($MonitorPath)) {
    Join-Path $repoRoot 'artifacts\CodexRateMonitor\CodexRateMonitor.exe'
} else { [IO.Path]::GetFullPath($MonitorPath) }
if (-not (Test-Path -LiteralPath $monitorExe)) { throw 'Build the monitor first.' }
$testDirectory = Join-Path $repoRoot '.build\task-panel-test'
New-Item -ItemType Directory -Path $testDirectory -Force | Out-Null
$testSource = Join-Path $testDirectory 'TaskDrawerRegression.cs'
$testExe = Join-Path $testDirectory 'TaskDrawerRegression.exe'
@'
using System;
using System.Collections;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Windows.Forms;
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]

internal static class TaskDrawerRegression
{
    private const BindingFlags Instance = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;
    private const BindingFlags Static = BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic;
    private static Assembly assembly;
    private static Type drawerType, overlayType, toggleType;
    private static int assertions;
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr window, out NativeRect bounds);
    [DllImport("user32.dll")] private static extern bool GetClientRect(IntPtr window, out NativeRect bounds);
    [StructLayout(LayoutKind.Sequential)]
    private struct NativeRect
    {
        public int Left, Top, Right, Bottom;
        public override string ToString() { return Rectangle.FromLTRB(Left, Top, Right, Bottom).ToString(); }
    }
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] private static extern int GetWindowLong(IntPtr window, int index);

    private static object New(string name) { return Activator.CreateInstance(assembly.GetType("CodexRateMonitorNative." + name, true), true); }
    private static void Set(object item, string property, object value) { item.GetType().GetProperty(property, Instance).SetValue(item, value, null); }
    private static object Get(object item, string property) { return item.GetType().GetProperty(property, Instance).GetValue(item, null); }
    private static object Field(object item, string name) { return item.GetType().GetField(name, Instance).GetValue(item); }
    private static object Call(object item, string method, params object[] args) { return item.GetType().GetMethod(method, Instance).Invoke(item, args); }
    private static void Check(bool condition, string message) { if (!condition) throw new Exception(message); assertions++; }
    private static string T(string key, string language)
    {
        return (string)assembly.GetType("CodexRateMonitorNative.I18n", true).GetMethod("Translate", Static)
            .Invoke(null, new object[] { key, language });
    }

    private static object Sample(string language)
    {
        object view = New("TaskDrawerView");
        Set(view, "CurrentProject", language == "en" ? "Codex Monitor" : "悬浮监视器");
        Set(view, "CurrentTitle", language == "en" ? "Refine autumn glass and the task drawer" :
            language == "zh-TW" ? "優化秋日玻璃主題與工作面板" : "优化秋日玻璃主题与任务面板");
        Set(view, "CurrentStatus", T("TaskStateRunning", language));
        Set(view, "CurrentTokens", "12,864");
        Set(view, "WeekTokens", "1,265,438");
        Set(view, "MonthTokens", "6,843,991");
        Set(view, "MaxTokens", "128,604");
        Set(view, "MaxTaskTitle", language == "en" ? "Improve the codebase architecture" : "改进项目架构与显示稳定性");
        Set(view, "StatisticsNote", T("TaskDrawerStatisticsLocal", language));
        string[] names = language == "en" ? new[] { "Fix high-DPI layout", "Add weekly usage", "Check task status", "Reduce overlay repaints", "Export theme" } :
            language == "zh-TW" ? new[] { "修復高 DPI 版面", "新增本週用量統計", "檢查背景工作狀態", "改善懸浮窗重新整理", "匯出主題樣式" } :
            new[] { "修复高 DPI 布局", "添加本周用量统计", "检查后台任务状态", "优化悬浮窗刷新", "导出主题样式" };
        string[] tokens = { "8,450", "18,420", "6,231", "12,756", "3,950" };
        IList rows = (IList)Get(view, "Recent");
        for (int index = 0; index < names.Length; index++)
        {
            object row = New("TaskDrawerRow");
            Set(row, "Project", language == "en" ? "Project " + (index + 1) : new[] { "龙岗", "OC", "环境评估", "任务监控", "主题设计" }[index]);
            Set(row, "Title", names[index]); Set(row, "Tokens", tokens[index]); rows.Add(row);
        }
        return view;
    }

    private static MethodInfo DrawerMethod(string name, int parameterCount)
    {
        foreach (MethodInfo method in drawerType.GetMethods(Static))
            if (method.Name == name && method.GetParameters().Length == parameterCount) return method;
        throw new MissingMethodException(name);
    }

    private static MethodInfo TogglePaintMethod(int parameterCount)
    {
        foreach (MethodInfo method in toggleType.GetMethods(Static))
            if (method.Name == "Paint" && method.GetParameters().Length == parameterCount) return method;
        throw new MissingMethodException("TaskToggleRenderer.Paint");
    }

    private static object NoticeKind(string name)
    { return Enum.Parse(assembly.GetType("CodexRateMonitorNative.TaskNoticeKind", true), name); }

    private static object NoticeSample(string language, string kind)
    {
        object view = Sample(language);
        Set(view, "NoticeKind", NoticeKind(kind));
        Set(view, "NoticeTitle", T(kind == "Attention" ? "TaskNoticeInput" : "TaskNotificationCompleted", language));
        Set(view, "NoticeDetail", T("TaskNoticeReturnVsCode", language) + ": " +
            (language == "en" ? "Choose the preferred output format" : "请选择导出格式与保存位置"));
        return view;
    }

    private static int Height(object view, bool expanded = false, object settings = null)
    {
        return (int)DrawerMethod("GetLogicalHeight", 3).Invoke(null, new object[] { view, expanded, settings });
    }

    private static RectangleF StatisticsBounds(object view, RectangleF bounds, float scroll, object settings = null)
    {
        return (RectangleF)DrawerMethod("GetStatisticsToggleBounds", 4).Invoke(null, new object[] { view, bounds, scroll, settings });
    }

    private static void Paint(Graphics graphics, object settings, object view, RectangleF bounds,
        float scale, float scroll, bool expanded = false)
    {
        DrawerMethod("Paint", 7).Invoke(null, new object[] { graphics, settings, view, bounds, scale, scroll, expanded });
    }

    private static bool SamePixels(Bitmap left, Bitmap right)
    {
        if (left.Size != right.Size) return false;
        for (int y = 0; y < left.Height; y++)
            for (int x = 0; x < left.Width; x++)
                if (left.GetPixel(x, y) != right.GetPixel(x, y)) return false;
        return true;
    }

    private static int ChangedPixels(Bitmap left, Bitmap right, Rectangle area)
    {
        int changed = 0;
        area = Rectangle.Intersect(area, new Rectangle(Point.Empty, left.Size));
        area = Rectangle.Intersect(area, new Rectangle(Point.Empty, right.Size));
        for (int y = area.Top; y < area.Bottom; y++)
            for (int x = area.Left; x < area.Right; x++)
                if (left.GetPixel(x, y) != right.GetPixel(x, y)) changed++;
        return changed;
    }

    private static Bitmap Render(object settings, object view, int width, float scale, bool expanded = false)
    {
        var bitmap = new Bitmap((int)Math.Ceiling(width * scale), (int)Math.Ceiling(Height(view, expanded, settings) * scale), PixelFormat.Format32bppPArgb);
        using (Graphics graphics = Graphics.FromImage(bitmap))
        {
            graphics.Clear(Color.FromArgb(247, 230, 201));
            Paint(graphics, settings, view, new RectangleF(0, 0, width, Height(view, expanded, settings)), scale, 0, expanded);
        }
        return bitmap;
    }

    private static void VerifyProjectGroups()
    {
        object settings = New("MonitorSettings"), grouped = Sample("zh-CN"), original = Sample("zh-CN");
        IList recent = (IList)Get(grouped, "Recent");
        string[] projects = { "OC", "环境评估", "OC", "环境评估", "OC" };
        for (int i = 0; i < recent.Count; i++)
        {
            Set(recent[i], "Project", projects[i]);
            Set(recent[i], "ProjectKey", i % 2 == 0 ? "windows:C:/WORK/OC" : "windows:C:/WORK/ENVIRONMENT");
        }
        IList groups = (IList)DrawerMethod("GroupRecent", 1).Invoke(null, new object[] { grouped });
        Check(groups.Count == 2 && (string)Get(groups[0], "Project") == "OC" &&
            (string)Get(groups[1], "Project") == "环境评估", "groups did not follow each project's newest task");
        IList first = (IList)Get(groups[0], "Rows"), second = (IList)Get(groups[1], "Rows");
        Check(first.Count == 3 && second.Count == 2 && ReferenceEquals(first[0], recent[0]) &&
            ReferenceEquals(first[1], recent[2]) && ReferenceEquals(first[2], recent[4]) &&
            ReferenceEquals(second[0], recent[1]) && ReferenceEquals(second[1], recent[3]),
            "grouping lost tasks, combined tokens, or reordered conversations within a project");
        Check((string)Get(first[1], "Tokens") == "6,231" && (string)Get(first[2], "Tokens") == "3,950",
            "grouping replaced individual token values with project totals");
        Check(Height(grouped) < Height(original), "duplicate project headings still occupy layout space");
        float heightSaved = Height(original) - Height(grouped);
        RectangleF originalToggle = StatisticsBounds(original, new RectangleF(0, 0, 280, 600), 0);
        RectangleF groupedToggle = StatisticsBounds(grouped, new RectangleF(0, 0, 280, 600), 0);
        Check(Math.Abs(originalToggle.Top - groupedToggle.Top - heightSaved) <= 1,
            "grouped height and the statistics click target diverged");
        RectangleF scrolledToggle = StatisticsBounds(grouped, new RectangleF(0, 0, 280, 100), groupedToggle.Top - 50);
        Check(Math.Abs(scrolledToggle.Top - 50) < 0.01 && Math.Abs(scrolledToggle.Height - groupedToggle.Height) < 0.01,
            "project grouping broke the scrolled statistics target");
        using (Bitmap five = Render(settings, grouped, 280, 1, true))
        {
            object sixth = New("TaskDrawerRow");
            Set(sixth, "Project", "OC"); Set(sixth, "ProjectKey", "windows:C:/WORK/OC");
            Set(sixth, "Title", "Sixth task must stay hidden"); Set(sixth, "Tokens", "999,999");
            recent.Add(sixth); recent.Insert(0, null);
            using (Bitmap capped = Render(settings, grouped, 280, 1, true))
                Check(SamePixels(five, capped), "grouping allowed a sixth task or counted a null record as a task");
            recent.RemoveAt(0); recent.RemoveAt(recent.Count - 1);
            Set(recent[4], "Tokens", "987,654");
            using (Bitmap revised = Render(settings, grouped, 280, 1, true))
                Check(!SamePixels(five, revised), "the final conversation's own token value was not painted");
        }
        foreach (float scale in new[] { 1f, 1.25f, 1.5f, 2f })
        using (Bitmap narrow = Render(settings, grouped, 180, scale, true))
            Check(narrow.Height == (int)Math.Ceiling(Height(grouped, true) * scale),
                "project grouping did not keep its measured extent at a different DPI");
        object identities = New("TaskDrawerView");
        IList identityRows = (IList)Get(identities, "Recent");
        foreach (string path in new[] { "windows:C:/WORK/OC", "windows:D:/WORK/OC", "", "windows:C:/WORK/OC" })
        {
            object row = New("TaskDrawerRow"); Set(row, "Project", "OC"); Set(row, "ProjectKey", path);
            Set(row, "Title", "Same conversation title"); Set(row, "Tokens", "12"); identityRows.Add(row);
        }
        groups = (IList)DrawerMethod("GroupRecent", 1).Invoke(null, new object[] { identities });
        Check(groups.Count == 3 && ((IList)Get(groups[0], "Rows")).Count == 2,
            "equal basenames from different paths or missing paths were incorrectly merged");
        Set(identityRows[0], "Project", "");
        groups = (IList)DrawerMethod("GroupRecent", 1).Invoke(null, new object[] { identities });
        Check((string)Get(groups[0], "Project") == "OC", "a newer row with missing project metadata hid a known group heading");
        Set(identityRows[0], "Project", "OC");
        Set(identityRows[0], "ProjectKey", ""); Set(identityRows[1], "ProjectKey", ""); Set(identityRows[3], "ProjectKey", "");
        groups = (IList)DrawerMethod("GroupRecent", 1).Invoke(null, new object[] { identities });
        Check(groups.Count == 1 && ((IList)Get(groups[0], "Rows")).Count == 4,
            "legacy project-only views did not group or equal task titles were deduplicated");
        foreach (object row in identityRows) Set(row, "Project", "");
        groups = (IList)DrawerMethod("GroupRecent", 1).Invoke(null, new object[] { identities });
        Check(groups.Count == 4, "unknown projects were manufactured into one common project");
    }

    private static void VerifyRenderer(string captures)
    {
        VerifyProjectGroups();
        Check(!typeof(Control).IsAssignableFrom(drawerType), "drawer renderer became a control");
        Check(assembly.GetType("CodexRateMonitorNative.TaskPanelForm", false) == null,
            "old independent task form is still part of the application");
        foreach (string language in new[] { "zh-CN", "zh-TW", "en" })
        {
            object settings = New("MonitorSettings"); Set(settings, "Language", language);
            object sample = Sample(language);
            Check(Height(sample) <= 480 && Height(sample, true) <= 650,
                "five project/conversation rows exceeded the bounded height budget");
            Check((int)DrawerMethod("GetLogicalHeight", 1).Invoke(null, new object[] { sample }) == Height(sample),
                "default drawer layout expanded statistics");
            Check(Height(sample, true) - Height(sample) >= 100, "collapsed statistics did not release their layout space");
            var fullBounds = new RectangleF(8, 10, 280, Height(sample, true));
            RectangleF statistics = StatisticsBounds(sample, fullBounds, 0);
            Check(statistics.Height >= 24 && statistics.Width >= 200 && fullBounds.Contains(statistics),
                "statistics has no usable full-row click target");
            Check(StatisticsBounds(sample, new RectangleF(8, 10, 280, 100), 0).IsEmpty,
                "off-screen statistics still accepts clicks");
            RectangleF scrolled = StatisticsBounds(sample, new RectangleF(8, 10, 280, 100), statistics.Top - 20);
            Check(scrolled.Height > 0 && scrolled.Top >= 10 && scrolled.Bottom <= 110,
                "statistics hit target did not track viewport scrolling");
            Check(Height(New("TaskDrawerView")) > 0 && Height(null) > 0, "empty drawer has no useful layout");
            foreach (bool expanded in new[] { false, true })
            foreach (int width in new[] { 180, 280, 462 })
            foreach (float scale in new[] { 1f, 1.25f, 1.5f, 2f })
            {
                var bounds = new RectangleF(8, 10, width, 120);
                using (var bitmap = new Bitmap((int)Math.Ceiling((width + 16) * scale),
                    (int)Math.Ceiling(140 * scale), PixelFormat.Format32bppPArgb))
                using (Graphics graphics = Graphics.FromImage(bitmap))
                {
                    graphics.Clear(Color.FromArgb(249, 241, 229));
                    using (Bitmap before = (Bitmap)bitmap.Clone())
                    using (Matrix transform = graphics.Transform)
                    {
                        RectangleF clip = graphics.ClipBounds;
                        Paint(graphics, settings, sample, bounds, scale, 37, expanded);
                        Check(graphics.ClipBounds == clip, "renderer changed the caller's clip");
                        using (Matrix after = graphics.Transform)
                        {
                            float[] left = transform.Elements, right = after.Elements;
                            for (int index = 0; index < left.Length; index++)
                                Check(left[index] == right[index], "renderer changed the caller's transform");
                        }
                        var allowed = new RectangleF(bounds.X * scale, bounds.Y * scale,
                            bounds.Width * scale, bounds.Height * scale);
                        int changed = 0; bool contained = true; Point escaped = Point.Empty;
                        for (int y = 0; y < bitmap.Height; y++)
                        for (int x = 0; x < bitmap.Width; x++)
                        {
                            if (before.GetPixel(x, y) == bitmap.GetPixel(x, y)) continue;
                            changed++;
                            if (!allowed.IntersectsWith(new RectangleF(x, y, 1, 1))) { contained = false; escaped = new Point(x, y); }
                        }
                        Check(contained, "drawer paint escaped its viewport: " + language + " / " + width + "px / scale " + scale + " / at " + escaped + " / clip " + allowed);
                        Check(changed > 100, "drawer renderer produced no content");
                    }
                }
            }
            using (Bitmap five = Render(settings, sample, 280, 1))
            {
                IList recent = (IList)Get(sample, "Recent");
                object extra = New("TaskDrawerRow"); Set(extra, "Title", "must not appear"); Set(extra, "Tokens", "9,999");
                recent.Add(extra);
                using (Bitmap six = Render(settings, sample, 280, 1))
                    Check(SamePixels(five, six), "a sixth recent task affected the compact drawer");
            }
            object changedStatistics = Sample(language);
            Set(changedStatistics, "WeekTokens", "9,999,999");
            Set(changedStatistics, "MonthTokens", "99,999,999");
            Set(changedStatistics, "MaxTokens", "1,999,999");
            Set(changedStatistics, "MaxTaskTitle", "Changed maximum conversation");
            using (Bitmap folded = Render(settings, sample, 280, 1))
            using (Bitmap changedFolded = Render(settings, changedStatistics, 280, 1))
                Check(SamePixels(folded, changedFolded), "collapsed statistics leaked values or maximum title");
            using (Bitmap opened = Render(settings, sample, 280, 1, true))
            using (Bitmap changedOpened = Render(settings, changedStatistics, 280, 1, true))
                Check(!SamePixels(opened, changedOpened), "expanded statistics did not show changed values");
            object changedMaximum = Sample(language);
            Set(changedMaximum, "MaxTaskTitle", "Another maximum conversation");
            using (Bitmap opened = Render(settings, sample, 280, 1, true))
            using (Bitmap changedTitle = Render(settings, changedMaximum, 280, 1, true))
                Check(!SamePixels(opened, changedTitle), "maximum conversation title was not rendered");
            object shortMaximum = Sample(language), longMaximum = Sample(language);
            Set(shortMaximum, "MaxTaskTitle", "A");
            Set(longMaximum, "MaxTaskTitle", "A long conversation name about the project, permissions, task progress and reporting");
            RectangleF maximumToggle = StatisticsBounds(longMaximum,
                new RectangleF(0, 0, 180, Height(longMaximum, true)), 0);
            using (Bitmap singleLine = Render(settings, shortMaximum, 180, 2, true))
            using (Bitmap twoLines = Render(settings, longMaximum, 180, 2, true))
                Check(ChangedPixels(singleLine, twoLines,
                    new Rectangle(16, (int)((maximumToggle.Bottom + (78 + 19) * 15 / 11.5) * 2), 328, 34)) > 5,
                    "long maximum conversation did not occupy its second line");
            object noProjects = Sample(language);
            Set(noProjects, "CurrentProject", null);
            foreach (object row in (IList)Get(noProjects, "Recent")) Set(row, "Project", null);
            Check(Height(noProjects) < Height(sample), "missing projects left blank heading rows");
            using (Bitmap plain = Render(settings, noProjects, 180, 1, true))
                Check(plain.Width == 180, "missing project metadata failed to render");
            foreach (string kind in new[] { "Attention", "Completed" })
            {
                object notice = NoticeSample(language, kind);
                Check(Math.Abs(Height(notice) - Height(sample) - 40 * 15 / 11.5) <= 1 && Height(notice, true) <= 710,
                    "inline notice did not reserve exactly its bounded two-line space");
                RectangleF shifted = StatisticsBounds(notice,
                    new RectangleF(8, 10, 280, Height(notice, true)), 0);
                Check(Math.Abs(shifted.Y - statistics.Y - 40 * 15 / 11.5) < 0.01, "notice detail moved the statistics drawing without its click target");
                using (Bitmap renderedNotice = Render(settings, notice, 180, 2, true))
                {
                    Check(renderedNotice.Height == Height(notice, true) * 2, "notice render height does not match its layout");
                    if (!string.IsNullOrEmpty(captures))
                        renderedNotice.Save(Path.Combine(captures, "drawer-" + language + "-" + kind.ToLowerInvariant() + ".png"));
                }
                object shortNotice = NoticeSample(language, kind);
                Set(shortNotice, "NoticeDetail", "A");
                using (Bitmap singleLine = Render(settings, shortNotice, 180, 2))
                using (Bitmap twoLines = Render(settings, notice, 180, 2))
                    Check(ChangedPixels(singleLine, twoLines, new Rectangle(16, 235, 328, 34)) > 5,
                        "inline notice detail did not use its second line");
                Set(notice, "NoticeDetail", "");
                Check(Height(notice) == Height(sample), "an empty notice reserved blank vertical space");
                Set(notice, "NoticeKind", NoticeKind("None")); Set(notice, "NoticeDetail", "outdated hidden details");
                Check(Height(notice) == Height(sample), "inactive notice details expanded the current card");
            }
            object unavailable = Sample(language), zero = Sample(language);
            Set(unavailable, "CurrentTokens", null); Set(zero, "CurrentTokens", "0");
            using (Bitmap missing = Render(settings, unavailable, 180, 1))
            using (Bitmap suppliedZero = Render(settings, zero, 180, 1))
                Check(!SamePixels(missing, suppliedZero), "unavailable tokens were rendered as zero");
            if (!string.IsNullOrEmpty(captures))
            {
                object huge = Sample(language);
                foreach (string property in new[] { "CurrentTokens", "WeekTokens", "MonthTokens", "MaxTokens" })
                    Set(huge, property, "9,223,372,036,854,775,807");
                foreach (object row in (IList)Get(huge, "Recent")) Set(row, "Tokens", "9,223,372,036,854,775,807");
                using (Bitmap normal = Render(settings, Sample(language), 280, 2))
                    normal.Save(Path.Combine(captures, "drawer-" + language + "-normal.png"));
                using (Bitmap opened = Render(settings, Sample(language), 280, 2, true))
                    opened.Save(Path.Combine(captures, "drawer-" + language + "-statistics.png"));
                using (Bitmap narrow = Render(settings, huge, 180, 2, true))
                    narrow.Save(Path.Combine(captures, "drawer-" + language + "-narrow-full-numbers.png"));
            }
        }
    }

    private static void VerifyFooter()
    {
        Type renderer = assembly.GetType("CodexRateMonitorNative.OverlayRenderer", true);
        MethodInfo fit = toggleType.GetMethod("FitSummary", Static);
        foreach (string language in new[] { "zh-CN", "zh-TW", "en" })
        foreach (int width in new[] { 180, 280 })
        foreach (int dpi in new[] { 96, 192 })
        {
            object settings = New("MonitorSettings");
            Set(settings, "Language", language); Set(settings, "OverlayMode", "desktop");
            Set(settings, "DisplayLines", "2"); Set(Get(settings, "Layout"), "StackedCardWidth", (double)width);
            string summary = T("TaskStateRunning", language) + " · 12,864 Token";
            using (Bitmap baseline = (Bitmap)renderer.GetMethod("CreateBitmap", Static).Invoke(null,
                new object[] { settings, null, null, "sample", dpi }))
            using (Bitmap painted = (Bitmap)baseline.Clone())
            using (Graphics graphics = Graphics.FromImage(painted))
            {
                Rectangle footer = Footer(settings, dpi, false);
                TogglePaintMethod(7).Invoke(null,
                    new object[] { graphics, settings, null, null, dpi, summary, false });
                bool contained = true; int changed = 0;
                for (int y = 0; y < painted.Height; y++)
                for (int x = 0; x < painted.Width; x++)
                {
                    if (baseline.GetPixel(x, y) == painted.GetPixel(x, y)) continue;
                    changed++; contained &= footer.Contains(x, y);
                }
                Check(contained && changed > 0, "task footer painted over quota content or outside its bounds");
                object style = Get(settings, "Style");
                using (var font = new Font((string)Get(style, "FontFamily"), 13, FontStyle.Regular, GraphicsUnit.Pixel))
                using (var format = new StringFormat(StringFormat.GenericTypographic))
                {
                    format.FormatFlags = StringFormatFlags.NoWrap;
                    float available = width - 72;
                    string fitted = (string)fit.Invoke(null, new object[] { graphics, summary, font, format, available });
                    Check(fitted.Contains("12,864 Token"), "narrow footer dropped an ordinary complete token count");
                    Check(graphics.MeasureString(fitted, font, int.MaxValue, format).Width <= available,
                        "footer summary cannot fit without cutting a glyph");
                    string enormous = T("TaskStateRunning", language) + " · 9,223,372,036,854,775,807 Token";
                    fitted = (string)fit.Invoke(null, new object[] { graphics, enormous, font, format, available });
                    bool fullCountFits = graphics.MeasureString("9,223,372,036,854,775,807 Token",
                        font, int.MaxValue, format).Width <= available;
                    Check((fullCountFits ? fitted.Contains("9,223,372,036,854,775,807 Token") :
                        fitted.EndsWith("…", StringComparison.Ordinal)) &&
                        graphics.MeasureString(fitted, font, int.MaxValue, format).Width <= available,
                        "very long footer values were cut instead of fitting or safely shortening");
                }
            }
        }
    }

    private static void VerifyNoticeFooter()
    {
        Type renderer = assembly.GetType("CodexRateMonitorNative.OverlayRenderer", true);
        foreach (string language in new[] { "zh-CN", "zh-TW", "en" })
        foreach (int width in new[] { 180, 280 })
        foreach (string kind in new[] { "Attention", "Completed" })
        {
            object settings = New("MonitorSettings");
            Set(settings, "Language", language); Set(settings, "OverlayMode", "desktop");
            Set(settings, "DisplayLines", "2"); Set(Get(settings, "Layout"), "StackedCardWidth", (double)width);
            string noticeTitle = T(kind == "Attention" ? "TaskNoticeInput" : "TaskNotificationCompleted", language);
            using (Bitmap baseline = (Bitmap)renderer.GetMethod("CreateBitmap", Static).Invoke(null,
                new object[] { settings, null, null, "sample", 192 }))
            using (Bitmap normal = (Bitmap)baseline.Clone())
            using (Bitmap notice = (Bitmap)baseline.Clone())
            {
                using (Graphics graphics = Graphics.FromImage(normal))
                    TogglePaintMethod(7).Invoke(null, new object[] { graphics, settings, null, null, 192, noticeTitle, false });
                using (Graphics graphics = Graphics.FromImage(notice))
                    TogglePaintMethod(8).Invoke(null, new object[] { graphics, settings, null, null, 192, noticeTitle, false, NoticeKind(kind) });
                Rectangle footer = Footer(settings, 192, false);
                int changed = 0; bool contained = true;
                for (int y = 0; y < notice.Height; y++)
                for (int x = 0; x < notice.Width; x++)
                {
                    if (notice.GetPixel(x, y) == normal.GetPixel(x, y)) continue;
                    changed++; contained &= footer.Contains(x, y);
                }
                Check(changed > 50 && contained, "notice was invisible or painted outside its fixed footer");
                Check(notice.Size == normal.Size, "semantic footer notification changed the window size");
            }
        }
    }

    private sealed class VisibilityObserver : NativeWindow, IDisposable
    {
        public int Hides;
        public VisibilityObserver(IntPtr handle) { AssignHandle(handle); }
        protected override void WndProc(ref Message message)
        {
            if (message.Msg == 0x18 && message.WParam == IntPtr.Zero) Hides++;
            base.WndProc(ref message);
        }
        public void Dispose() { ReleaseHandle(); }
    }

    private static Rectangle Footer(object settings, int dpi, bool hide)
    {
        return (Rectangle)toggleType.GetMethod(hide ? "HideButtonPixelBounds" : "PixelBounds", Static)
            .Invoke(null, new object[] { settings, null, null, dpi });
    }

    private static void Mouse(Form overlay, string method, Point point, int delta = 0)
    {
        Call(overlay, method, new MouseEventArgs(MouseButtons.Left, 1, point.X, point.Y, delta));
    }

    private static void Click(Form overlay, Point point)
    {
        Mouse(overlay, "OnMouseDown", point); Mouse(overlay, "OnMouseUp", point);
    }

    private static Point Center(Rectangle bounds) { return new Point(bounds.Left + bounds.Width / 2, bounds.Top + bounds.Height / 2); }

    private static void CapturePair(Form overlay, string path)
    {
        if (!(bool)Get(overlay, "TaskDrawerExpanded")) Call(overlay, "ToggleTaskDrawer");
        if ((bool)Get(overlay, "TaskStatisticsExpanded")) Call(overlay, "ToggleTaskStatistics");
        using (Bitmap collapsed = (Bitmap)Call(overlay, "CreateComposedBitmap", true))
        {
            Call(overlay, "ToggleTaskStatistics");
            using (Bitmap expanded = (Bitmap)Call(overlay, "CreateComposedBitmap", true))
            using (var image = new Bitmap(collapsed.Width + expanded.Width + 72, expanded.Height + 104))
            using (Graphics graphics = Graphics.FromImage(image))
            using (var label = new Font("Microsoft YaHei UI", 14, FontStyle.Regular, GraphicsUnit.Pixel))
            using (var title = new Font("Microsoft YaHei UI", 18, FontStyle.Bold, GraphicsUnit.Pixel))
            using (var brush = new SolidBrush(Color.FromArgb(48, 41, 31)))
            {
                graphics.Clear(Color.FromArgb(249, 241, 229));
                graphics.DrawString("实际绘制 · 演示数据 / Actual rendering · Sample data", title, brush, 20, 14);
                graphics.DrawString("统计收起 / Statistics collapsed", label, brush, 24, 48);
                graphics.DrawString("统计展开 / Statistics expanded", label, brush, collapsed.Width + 48, 48);
                graphics.DrawImageUnscaled(collapsed, 24, 76);
                graphics.DrawImageUnscaled(expanded, collapsed.Width + 48, 76);
                image.Save(path, ImageFormat.Png);
            }
            Call(overlay, "ToggleTaskStatistics");
            Call(overlay, "ToggleTaskDrawer");
        }
    }

    private static void VerifyOverlay(string captures)
    {
        object settings = New("MonitorSettings");
        Set(settings, "OverlayMode", "desktop"); Set(settings, "DisplayLines", "2");
        Set(settings, "ShowResetCredits", false); Set(settings, "Language", "zh-CN");
        object style = Get(settings, "Style"); Set(style, "Backdrop", "none");
        Set(Get(settings, "Layout"), "StackedCardWidth", 280d);
        Rectangle work = Screen.PrimaryScreen.WorkingArea;
        Set(settings, "DesktopX", work.Left + 32); Set(settings, "DesktopY", work.Top + 40);
        using (var normal = new Form { FormBorderStyle = FormBorderStyle.FixedToolWindow,
            StartPosition = FormStartPosition.Manual, Bounds = new Rectangle(work.Left + 10, work.Top + 10, 360, 240),
            ShowInTaskbar = false, TopMost = true })
        using (var overlay = (Form)Activator.CreateInstance(overlayType, new object[] { settings }))
        {
            normal.Show(); normal.BringToFront();
            Call(overlay, "SetTaskDrawerView", Sample("zh-CN"));
            Call(overlay, "EnsureDesktopVisible"); Application.DoEvents();
            IntPtr handle = overlay.Handle;
            Check(IsWindowVisible(handle), "desktop overlay failed to show before testing");
            Check(overlay.Controls.Count == 0, "drawer introduced native child controls");
            Size collapsedSize = overlay.Size;
            int forms = Application.OpenForms.Count;
            using (var observer = new VisibilityObserver(handle))
            {
                int hidden = observer.Hides;
                for (int index = 0; index < 24; index++)
                {
                    Call(overlay, "ToggleTaskDrawer");
                    Check((bool)Get(overlay, "TaskDrawerExpanded"), "drawer did not expand");
                    Rectangle drawer = (Rectangle)Get(overlay, "TaskDrawerBounds");
                    int dpi = (int)Get(overlay, "OverlayDpi");
                    Rectangle fixedFooter = Footer(settings, dpi, false);
                    NativeRect nativeWindow, nativeClient;
                    bool hasNativeWindow = GetWindowRect(handle, out nativeWindow);
                    bool hasNativeClient = GetClientRect(handle, out nativeClient);
                    Check(drawer.Top >= fixedFooter.Bottom && overlay.ClientRectangle.Contains(drawer),
                        "drawer overlaps the fixed footer or escapes its window: drawer=" + drawer +
                        " footer=" + fixedFooter + " client=" + overlay.ClientRectangle + " bounds=" + overlay.Bounds +
                        " nativeWindow=" + (hasNativeWindow ? nativeWindow.ToString() : "unavailable") +
                        " nativeClient=" + (hasNativeClient ? nativeClient.ToString() : "unavailable") + " dpi=" + dpi);
                    Check(overlay.Handle == handle && IsWindowVisible(handle), "expansion replaced or hid the main HWND");
                    Check(overlay.Width == collapsedSize.Width && overlay.Height > collapsedSize.Height,
                        "expansion did not extend the same window downward");
                    Call(overlay, "ToggleTaskDrawer");
                    Check(!(bool)Get(overlay, "TaskDrawerExpanded") && overlay.Size == collapsedSize,
                        "collapse did not restore the original size");
                    Check(overlay.Handle == handle && IsWindowVisible(handle), "collapse replaced or hid the main HWND");
                }
                Check(observer.Hides == hidden, "opening or closing sent a transient hide message");
            }
            Check(Application.OpenForms.Count == forms && overlay.Controls.Count == 0,
                "opening created an independent task window or controls");
            Call(overlay, "ToggleTaskDrawer"); Application.DoEvents();
            Check(!(bool)Get(overlay, "TaskStatisticsExpanded"), "statistics were expanded by default");
            Size foldedStatisticsSize = overlay.Size;
            using (var observer = new VisibilityObserver(handle))
            {
                for (int index = 0; index < 16; index++)
                {
                    Call(overlay, "ToggleTaskStatistics");
                    Check((bool)Get(overlay, "TaskStatisticsExpanded") && overlay.Handle == handle && IsWindowVisible(handle),
                        "statistics expansion replaced or hid the overlay");
                    Check(overlay.Width == foldedStatisticsSize.Width && overlay.Height >= foldedStatisticsSize.Height,
                        "statistics expansion corrupted the main-window bounds");
                    Call(overlay, "SetTaskDrawerView", Sample("zh-CN"));
                    Check((bool)Get(overlay, "TaskStatisticsExpanded"), "task data refresh collapsed statistics");
                    Call(overlay, "ToggleTaskStatistics");
                    Check(!(bool)Get(overlay, "TaskStatisticsExpanded") && overlay.Size == foldedStatisticsSize,
                        "statistics collapse did not restore the previous bounds");
                }
                Check(observer.Hides == 0, "statistics toggles sent transient hide messages");
            }
            Rectangle statisticsButton = (Rectangle)Get(overlay, "TaskStatisticsBounds");
            Check(!statisticsButton.IsEmpty && ((Rectangle)Get(overlay, "TaskDrawerBounds")).Contains(statisticsButton),
                "statistics click target is outside the drawer");
            Click(overlay, Center(statisticsButton));
            Check((bool)Get(overlay, "TaskStatisticsExpanded") && !(bool)Field(overlay, "dragging"),
                "statistics header did not expand in place or began a drag");
            Call(overlay, "ToggleTaskDrawer"); Call(overlay, "ToggleTaskDrawer");
            Check((bool)Get(overlay, "TaskStatisticsExpanded"), "closing and reopening the drawer reset the statistics choice");
            Call(overlay, "HideByUser"); Call(overlay, "ShowByUser");
            Check((bool)Get(overlay, "TaskStatisticsExpanded"), "hide and restore reset the statistics choice");
            Click(overlay, Center((Rectangle)Get(overlay, "TaskStatisticsBounds")));
            Check(!(bool)Get(overlay, "TaskStatisticsExpanded"), "statistics header failed to collapse by mouse");
            statisticsButton = (Rectangle)Get(overlay, "TaskStatisticsBounds");
            Mouse(overlay, "OnMouseDown", Center(statisticsButton));
            Mouse(overlay, "OnMouseUp", new Point(statisticsButton.Left, statisticsButton.Top - 10));
            Check(!(bool)Get(overlay, "TaskStatisticsExpanded"), "releasing outside statistics activated the control");
            using (var observer = new VisibilityObserver(handle))
            {
                Call(overlay, "SetTaskDrawerView", NoticeSample("zh-CN", "Attention"));
                long noticePresentations = (long)Field(overlay, "surfacePresentations");
                for (int index = 0; index < 12; index++) Call(overlay, "SetTaskDrawerView", NoticeSample("zh-CN", "Attention"));
                Check((long)Field(overlay, "surfacePresentations") == noticePresentations,
                    "unchanged attention notice repainted the window");
                Check(overlay.Handle == handle && observer.Hides == 0,
                    "showing an inline attention notice replaced or hid the window");
                Call(overlay, "SetTaskDrawerView", Sample("zh-CN"));
            }
            long presentations = (long)Field(overlay, "surfacePresentations");
            for (int index = 0; index < 12; index++) Call(overlay, "SetTaskDrawerView", Sample("zh-CN"));
            Check((long)Field(overlay, "surfacePresentations") == presentations, "identical task content repainted the layered surface");
            Point inside = Center((Rectangle)Get(overlay, "TaskDrawerBounds"));
            Point location = overlay.Location;
            Mouse(overlay, "OnMouseDown", inside); Mouse(overlay, "OnMouseMove", new Point(inside.X + 5, inside.Y + 5));
            Check(!(bool)Field(overlay, "dragging") && !overlay.Capture && overlay.Location == location,
                "clicking the drawer started a window drag");
            Mouse(overlay, "OnMouseUp", inside);
            int currentDpi = (int)Get(overlay, "OverlayDpi");
            Rectangle footer = Footer(settings, currentDpi, false), hide = Footer(settings, currentDpi, true);
            Point toggle = new Point(footer.Left + 8, footer.Top + footer.Height / 2);
            Check(!hide.Contains(toggle), "toggle and hide hit targets overlap");
            Click(overlay, toggle);
            Check(!(bool)Get(overlay, "TaskDrawerExpanded") && !(bool)Get(overlay, "UserHidden"),
                "footer toggle hid the overlay instead of collapsing");
            Click(overlay, Center(hide));
            Check((bool)Get(overlay, "UserHidden") && !IsWindowVisible(handle), "hide button did not hide the overlay");
            for (int index = 0; index < 5; index++)
            {
                Call(overlay, "EnsureDesktopVisible"); Call(overlay, "ReassertTopmost");
                Call(overlay, "ApplySettings", settings);
                object updated = Sample("zh-CN"); Set(updated, "CurrentTokens", (12000 + index).ToString("N0"));
                Call(overlay, "SetTaskDrawerView", updated);
                Check(!IsWindowVisible(handle), "background update resurrected a user-hidden overlay");
            }
            Call(overlay, "ShowByUser");
            Check(!(bool)Get(overlay, "UserHidden") && IsWindowVisible(handle), "tray restore failed");
            Call(overlay, "SetTaskDrawerView", Sample("zh-CN"));
            foreach (int dpi in new[] { 96, 144, 192 })
            {
                Call(overlay, "ApplyDpi", dpi, overlay.Location);
                Call(overlay, "ToggleTaskDrawer");
                Rectangle drawer = (Rectangle)Get(overlay, "TaskDrawerBounds");
                Check(overlay.Handle == handle && overlay.ClientRectangle.Contains(drawer), "DPI update moved the drawer outside its HWND");
                using (Bitmap bitmap = (Bitmap)Call(overlay, "CreateComposedBitmap", true))
                    Check(bitmap.Size == overlay.Size, "composed bitmap differs from the HWND at DPI " + dpi);
                Call(overlay, "ToggleTaskDrawer");
                if (dpi == 96 && !string.IsNullOrEmpty(captures))
                    CapturePair(overlay, Path.Combine(captures, "drawer-integrated-preview.png"));
            }
            Set(style, "Scale", 2d); Set(Get(settings, "Layout"), "StackedCardWidth", 180d);
            Call(overlay, "ApplySettings", settings); Call(overlay, "ShowTaskDrawer");
            Call(overlay, "ApplyDpi", 384, overlay.Location);
            Rectangle clipped = (Rectangle)Get(overlay, "TaskDrawerBounds");
            Mouse(overlay, "OnMouseWheel", Center(clipped), -1200);
            Check((float)Field(overlay, "taskDrawerScroll") > 0, "short viewport could not scroll to later content");
            Call(overlay, "ToggleTaskStatistics");
            Mouse(overlay, "OnMouseWheel", Center((Rectangle)Get(overlay, "TaskDrawerBounds")), -12000);
            Check((float)Field(overlay, "taskDrawerScroll") > 0, "expanded statistics could not scroll within a clipped viewport");
            Call(overlay, "ToggleTaskStatistics");
            float foldedScroll = (float)Field(overlay, "taskDrawerScroll");
            Mouse(overlay, "OnMouseWheel", Center((Rectangle)Get(overlay, "TaskDrawerBounds")), -12000);
            Check((float)Field(overlay, "taskDrawerScroll") == foldedScroll,
                "collapsing statistics left the scroll offset beyond the shorter content");
            Mouse(overlay, "OnMouseWheel", Center(clipped), 12000);
            Check((float)Field(overlay, "taskDrawerScroll") == 0, "scrolling above the start was not clamped");
            Call(overlay, "ToggleTaskDrawer");
            Set(style, "Scale", 1d); Set(settings, "OverlayMode", "attach");
            Call(overlay, "ApplySettings", settings); Call(overlay, "AttachTo", normal.Handle);
            Check((GetWindowLong(handle, -20) & 0x20) != 0, "collapsed attachment lost input passthrough");
            Call(overlay, "ShowTaskDrawer");
            Check(overlay.Handle == handle && (bool)Get(overlay, "TaskDrawerExpanded") &&
                (GetWindowLong(handle, -20) & 0x20) == 0, "attached drawer did not use the same interactive HWND");
            Call(overlay, "ToggleTaskDrawer");
            Check(overlay.Handle == handle && (GetWindowLong(handle, -20) & 0x20) != 0,
                "collapsing attached drawer did not restore passthrough in place");
        }
    }

    private static void VerifyConcurrentCardsAndBars(string captures)
    {
        foreach (string language in new[] { "zh-CN", "zh-TW", "en" })
        {
            object settings = New("MonitorSettings"); Set(settings, "Language", language);
            object view = Sample(language);
            int originalHeight = Height(view);
            RectangleF originalToggle = StatisticsBounds(view, new RectangleF(0, 0, 280, 2000), 0);
            object other = New("TaskDrawerCurrentView");
            Set(other, "CurrentProject", "Another project"); Set(other, "CurrentTitle", "Concurrent document review");
            Set(other, "CurrentStatus", T("TaskStateRunning", language)); Set(other, "CurrentTokens", "2,345,678");
            ((IList)Get(view, "OtherActive")).Add(other);
            string summary = String.Format(T("TaskSummaryActiveMany", language), 2);
            Set(view, "ActiveSummary", summary);
            Check(Math.Abs(Height(view) - originalHeight - 76 * 15 / 11.5) <= 1, "a concurrent card was omitted from the drawer height");
            IList rows = (IList)Get(view, "Recent");
            for (int i = 0; i < rows.Count; i++) Set(rows[i], "UsageRatio", (double?)(i / 4d));
            Check(Height(view) == originalHeight + 120, "relative usage explanation was omitted from the drawer height");
            RectangleF moved = StatisticsBounds(view, new RectangleF(0, 0, 280, 2000), 0);
            Check(Math.Abs(moved.Top - originalToggle.Top - 120) < 0.01, "statistics hit testing did not follow concurrent cards and usage bars");
            RectangleF bottom = StatisticsBounds(view, new RectangleF(0, 0, 280, 160), Height(view) - 160);
            Check(!bottom.IsEmpty && bottom.Bottom <= 160, "the statistics toggle became unreachable after scrolling parallel cards");
            foreach (int width in new[] { 180, 280 })
            foreach (float scale in new[] { 1f, 1.5f, 2f })
            using (Bitmap bitmap = Render(settings, view, width, scale))
            {
                Check(bitmap.Height == (int)Math.Ceiling(Height(view) * scale), "parallel cards clipped at a different DPI");
                if (!string.IsNullOrEmpty(captures) && width == 280 && scale == 2)
                    bitmap.Save(Path.Combine(captures, "drawer-parallel-bars-" + language + ".png"));
            }
            MethodInfo keyMethod = overlayType.GetMethod("DrawerContentKey", Static);
            string before = (string)keyMethod.Invoke(null, new[] { view });
            Set(other, "CurrentTokens", "2,345,679");
            string changed = (string)keyMethod.Invoke(null, new[] { view });
            Check(before != changed, "a secondary active card was missing from the overlay content key");
            Set(rows[0], "UsageRatio", (double?)0.5);
            Check(changed != (string)keyMethod.Invoke(null, new[] { view }), "usage bar changes did not repaint the overlay");
            using (Form overlay = (Form)Activator.CreateInstance(overlayType, new object[] { settings }))
            {
                Call(overlay, "SetTaskDrawerView", view);
                Check((string)Field(overlay, "taskSummary") == summary, "collapsed status omitted the number of active tasks");
            }
            using (Bitmap half = Render(settings, view, 280, 1))
            {
                Set(rows[0], "UsageRatio", (double?)1);
                using (Bitmap full = Render(settings, view, 280, 1))
                    Check(!SamePixels(half, full), "relative usage bars were measured but not painted");
            }
        }
    }

    private static void VerifyTaskTypography(string captures)
    {
        object settings = New("MonitorSettings"); Set(settings, "Language", "zh-CN");
        object view = Sample("zh-CN");
        IList rows = (IList)Get(view, "Recent");
        for (int i = 0; i < rows.Count; i++) Set(rows[i], "UsageRatio", (double?)(i / 4d));
        int previousHeight = 0;
        foreach (double size in new[] { 12d, 15d, 22d })
        {
            Set(Get(settings, "Style"), "TaskFontSize", size);
            int height = Height(view, true, settings);
            Check(height > previousHeight, "Increasing task font did not allocate taller rows");
            previousHeight = height;
            foreach (int width in new[] { 180, 280 })
            foreach (float scale in new[] { 1f, 1.5f, 2f })
            using (Bitmap bitmap = Render(settings, view, width, scale, true))
            {
                RectangleF toggle = StatisticsBounds(view, new RectangleF(0, 0, width, height), 0, settings);
                Check(!toggle.IsEmpty && toggle.Bottom < height, "Font change clipped the statistics toggle");
                RectangleF scrolled = StatisticsBounds(view, new RectangleF(0, 0, width, 100), toggle.Top - 10, settings);
                Check(Math.Abs(scrolled.Top - 10) < 0.01 && scrolled.Bottom <= 100, "Font change desynchronized scrolling and hit testing");
                if (!string.IsNullOrEmpty(captures) && width == 280)
                    bitmap.Save(Path.Combine(captures, "drawer-font-" + size + "-scale-" + scale + ".png"));
            }
        }
        using (Form overlay = (Form)Activator.CreateInstance(overlayType, new object[] { settings }))
        {
            Call(overlay, "SetTaskDrawerView", view); Call(overlay, "SetTaskDrawerExpanded", true);
            Rectangle larger = (Rectangle)Get(overlay, "TaskDrawerBounds");
            overlayType.GetField("taskDrawerScroll", Instance).SetValue(overlay, 100000f);
            object smaller = Call(settings, "Clone"); Set(Get(smaller, "Style"), "TaskFontSize", 12d);
            Call(overlay, "ApplySettings", smaller);
            Rectangle reduced = (Rectangle)Get(overlay, "TaskDrawerBounds");
            Check(reduced.Width == larger.Width && reduced.Height < larger.Height,
                "Live task-font preview did not reflow the drawer independently of its width");
            Check((float)Field(overlay, "taskDrawerScroll") < 100000f && !((Rectangle)Get(overlay, "TaskStatisticsBounds")).IsEmpty,
                "Reducing task size left a stale scroll offset or an unreachable statistics toggle");
        }
    }

    [STAThread]
    private static int Main(string[] args)
    {
        IntPtr foreground = GetForegroundWindow();
        try
        {
            Application.EnableVisualStyles(); Application.SetCompatibleTextRenderingDefault(false);
            Application.SetUnhandledExceptionMode(UnhandledExceptionMode.ThrowException);
            assembly = Assembly.LoadFrom(args[0]);
            drawerType = assembly.GetType("CodexRateMonitorNative.TaskDrawerRenderer", true);
            overlayType = assembly.GetType("CodexRateMonitorNative.OverlayForm", true);
            toggleType = assembly.GetType("CodexRateMonitorNative.TaskToggleRenderer", true);
            string captures = args.Length > 1 ? args[1] : "";
            if (!string.IsNullOrEmpty(captures)) Directory.CreateDirectory(captures);
            VerifyRenderer(captures); VerifyFooter(); VerifyNoticeFooter(); VerifyConcurrentCardsAndBars(captures); VerifyTaskTypography(captures); VerifyOverlay(captures);
            Console.WriteLine("PASS " + assertions + " task drawer assertions: one HWND, 24 drawer cycles, 16 statistics cycles, project hierarchy, max conversation, inline notices, no transient hide, content deduplication, input, hide/restore, clipping, scrolling and DPI.");
            return 0;
        }
        catch (Exception error) { Console.Error.WriteLine(error); return 1; }
        finally { if (GetForegroundWindow() != foreground) SetForegroundWindow(foreground); }
    }
}
'@ | Set-Content -LiteralPath $testSource -Encoding UTF8

$csc = @(
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) { throw '.NET Framework C# compiler was not found.' }
& $csc /nologo /target:exe /win32manifest:"$(Join-Path $repoRoot 'src\app.manifest')" /out:$testExe /reference:System.dll /reference:System.Core.dll /reference:System.Drawing.dll /reference:System.Windows.Forms.dll $testSource
if ($LASTEXITCODE -ne 0) { throw 'Task drawer regression compilation failed.' }
Copy-Item -LiteralPath ($monitorExe + '.config') -Destination ($testExe + '.config')
& $testExe $monitorExe $CaptureDirectory
if ($LASTEXITCODE -ne 0) { throw 'Task drawer regression failed.' }
