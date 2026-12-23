using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;

namespace CodexRateMonitorNative
{
    // This is an allowlisted theme-variable format, not a CSS rendering engine.
    // Import performs no I/O and never changes the supplied settings instance.
    internal static class ThemeCss
    {
        private const int MaximumBytes = 64 * 1024;
        private const int MaximumDeclarations = 64;
        private const int MaximumTokens = 256;
        // A 128-character font name may double in length when quoted.
        private const int MaximumValueLength = 512;

        private sealed class Variable
        {
            public string Name;
            public Func<string, object> Parse;
            public Action<MonitorSettings, object> Set;
            public Func<MonitorSettings, string> Format;
        }

        private sealed class Declaration
        {
            public Variable Variable;
            public object Value;
        }

        private static readonly List<Variable> Variables = CreateVariables();
        private static readonly Dictionary<string, Variable> VariablesByName = CreateIndex();

        public static MonitorSettings Import(string css, MonitorSettings basis)
        {
            // Validate every declaration before even creating the result. No
            // partial theme is applied if a later declaration is malformed.
            List<Declaration> declarations = new Parser(css).Parse();
            MonitorSettings result = basis == null ? new MonitorSettings() : basis.Clone();
            EnsureSections(result);
            foreach (Declaration declaration in declarations)
                declaration.Variable.Set(result, declaration.Value);
            return result;
        }

        public static string Export(MonitorSettings settings)
        {
            MonitorSettings snapshot = settings == null ? new MonitorSettings() : settings.Clone();
            EnsureSections(snapshot);
            var output = new StringBuilder();
            output.Append("/* 仅支持以下 :root 主题变量，不是完整 CSS。\n");
            output.Append("   Supported theme variables only; not a full CSS stylesheet.\n");
            output.Append("   Colors: #RRGGBB or #RRGGBBAA; component colors also accept inherit. */\n:root {\n");
            foreach (Variable variable in Variables)
            {
                string value = variable.Format(snapshot);
                // Exported values obey exactly the same grammar as imports.
                variable.Parse(value);
                output.Append("  ").Append(variable.Name).Append(": ").Append(value).Append(";\n");
            }
            output.Append("}\n");
            return output.ToString();
        }

        private static void EnsureSections(MonitorSettings settings)
        {
            if (settings.Style == null) settings.Style = new StyleSettings();
            if (settings.Layout == null) settings.Layout = new OverlayLayoutSettings();
            if (settings.Countdown == null) settings.Countdown = new CountdownSettings();
            if (settings.Mascot == null) settings.Mascot = new MascotSettings();
        }

        private static List<Variable> CreateVariables()
        {
            var values = new List<Variable>();
            AddColor(values, "--background", s => s.Style.Background, (s, v) => s.Style.Background = v);
            AddColor(values, "--card-background", s => s.Style.CardBackground, (s, v) => s.Style.CardBackground = v);
            AddSurfaceColor(values, "--background-end", s => s.Style.BackgroundEnd, (s, v) => s.Style.BackgroundEnd = v);
            AddSurfaceColor(values, "--card-background-end", s => s.Style.CardBackgroundEnd, (s, v) => s.Style.CardBackgroundEnd = v);
            AddSurfaceColor(values, "--task-card-background", s => s.Style.TaskCardBackground, (s, v) => s.Style.TaskCardBackground = v);
            AddSurfaceColor(values, "--task-row-background", s => s.Style.TaskRowBackground, (s, v) => s.Style.TaskRowBackground = v);
            AddSurfaceColor(values, "--statistics-background", s => s.Style.StatisticsBackground, (s, v) => s.Style.StatisticsBackground = v);
            AddSurfaceColor(values, "--task-token-text", s => s.Style.TaskTokenText, (s, v) => s.Style.TaskTokenText = v);
            AddSurfaceColor(values, "--divider", s => s.Style.Divider, (s, v) => s.Style.Divider = v);
            AddSurfaceColor(values, "--surface-highlight", s => s.Style.SurfaceHighlight, (s, v) => s.Style.SurfaceHighlight = v);
            AddColor(values, "--border", s => s.Style.Border, (s, v) => s.Style.Border = v);
            AddColor(values, "--text", s => s.Style.Text, (s, v) => s.Style.Text = v);
            AddColor(values, "--muted-text", s => s.Style.MutedText, (s, v) => s.Style.MutedText = v);
            AddColor(values, "--track", s => s.Style.Track, (s, v) => s.Style.Track = v);
            AddColor(values, "--primary", s => s.Style.Primary, (s, v) => s.Style.Primary = v);
            AddColor(values, "--secondary", s => s.Style.Secondary, (s, v) => s.Style.Secondary = v);
            AddColor(values, "--warning", s => s.Style.Warning, (s, v) => s.Style.Warning = v);
            AddColor(values, "--danger", s => s.Style.Danger, (s, v) => s.Style.Danger = v);
            values.Add(new Variable
            {
                Name = "--backdrop",
                Parse = value => ParseBackdrop(value),
                Set = (s, value) => s.Style.Backdrop = (string)value,
                Format = s => GlassThemeValues.NormalizeMode(s.Style.Backdrop)
            });
            AddColor(values, "--backdrop-tint", s => s.Style.BackdropTint, (s, v) => s.Style.BackdropTint = v);
            AddNumber(values, "--font-size", s => s.Style.FontSize, (s, v) => s.Style.FontSize = v, 10, 22, true);
            AddNumber(values, "--reset-font-size", s => s.Style.ResetFontSize, (s, v) => s.Style.ResetFontSize = v, 9, 18, true);
            AddNumber(values, "--task-font-size", s => s.Style.TaskFontSize, (s, v) => s.Style.TaskFontSize = v, 12, 22, true);
            values.Add(new Variable
            {
                Name = "--font-family",
                Parse = value => ParseFontFamily(value),
                Set = (s, value) => s.Style.FontFamily = (string)value,
                Format = s => QuoteFontFamily(s.Style.FontFamily)
            });
            values.Add(new Variable
            {
                Name = "--heading-font-family",
                Parse = value => string.Equals(value, "inherit", StringComparison.OrdinalIgnoreCase) ? "" : ParseFontFamily(value),
                Set = (s, value) => s.Style.HeadingFontFamily = (string)value,
                Format = s => string.IsNullOrWhiteSpace(s.Style.HeadingFontFamily) ||
                    string.Equals(s.Style.HeadingFontFamily, "inherit", StringComparison.OrdinalIgnoreCase)
                    ? "inherit" : QuoteFontFamily(s.Style.HeadingFontFamily)
            });
            values.Add(new Variable
            {
                Name = "--heading-font-weight",
                Parse = value => ParseHeadingFontWeight(value),
                Set = (s, value) => s.Style.HeadingFontWeight = (int)value,
                Format = s => s.Style.HeadingFontWeight == 400 ? "400" : "700"
            });
            values.Add(new Variable
            {
                Name = "--ornament",
                Parse = value => ParseOrnament(value),
                Set = (s, value) => s.Style.Ornament = (string)value,
                Format = s => string.Equals(s.Style.Ornament, "botanical", StringComparison.OrdinalIgnoreCase) ? "botanical" : "none"
            });
            AddNumber(values, "--corner-radius", s => s.Style.CornerRadius, (s, v) => s.Style.CornerRadius = v, 0, 20, true);
            AddNumber(values, "--opacity", s => s.Style.Opacity, (s, v) => s.Style.Opacity = v, 0.5, 1, false);
            AddNumber(values, "--scale", s => s.Style.Scale, (s, v) =>
            {
                s.Style.Scale = v;
                s.Style.ScaleBasisVersion = StyleSettings.CurrentScaleBasisVersion;
            }, 0.5, 2, false);
            AddNumber(values, "--stacked-card-width", s => s.Layout.StackedCardWidth, (s, v) => s.Layout.StackedCardWidth = v, 180, 640, true);
            AddNumber(values, "--usage-row-height", s => s.Layout.UsageRowHeight, (s, v) => s.Layout.UsageRowHeight = v, 24, 100, true);
            AddNumber(values, "--credits-row-height", s => s.Layout.CreditsRowHeight, (s, v) => s.Layout.CreditsRowHeight = v, 22, 120, true);
            AddNumber(values, "--row-gap", s => s.Layout.RowGap, (s, v) => s.Layout.RowGap = v, 0, 32, true);
            AddNumber(values, "--weekly-warning-hours", s => s.Countdown.WeeklyWarningHours, (s, v) => s.Countdown.WeeklyWarningHours = v, 0, 168, false);
            AddNumber(values, "--credits-warning-hours", s => s.Countdown.CreditsWarningHours, (s, v) => s.Countdown.CreditsWarningHours = v, 0, 720, false);
            AddColor(values, "--weekly-countdown-color", s => s.Countdown.WeeklyColor, (s, v) => s.Countdown.WeeklyColor = v);
            AddColor(values, "--credits-countdown-color", s => s.Countdown.CreditsColor, (s, v) => s.Countdown.CreditsColor = v);
            AddNumber(values, "--mascot-height", s => s.Mascot.Height, (s, v) => s.Mascot.Height = v, 32, 320, true);
            AddNumber(values, "--mascot-max-width", s => s.Mascot.MaxWidth, (s, v) => s.Mascot.MaxWidth = v, 32, 640, true);
            AddNumber(values, "--mascot-gap", s => s.Mascot.Gap, (s, v) => s.Mascot.Gap = v, 0, 40, true);
            values.Add(new Variable
            {
                Name = "--mascot-alignment",
                Parse = value => ParseAlignment(value),
                Set = (s, value) => s.Mascot.Alignment = (string)value,
                Format = s => s.Mascot.Alignment
            });
            return values;
        }

        private static Dictionary<string, Variable> CreateIndex()
        {
            var result = new Dictionary<string, Variable>(StringComparer.Ordinal);
            foreach (Variable variable in Variables) result.Add(variable.Name, variable);
            return result;
        }

        private static void AddColor(List<Variable> values, string name,
            Func<MonitorSettings, string> get, Action<MonitorSettings, string> set)
        {
            values.Add(new Variable
            {
                Name = name,
                Parse = value => ParseColor(name, value),
                Set = (settings, value) => set(settings, (string)value),
                Format = get
            });
        }

        private static void AddSurfaceColor(List<Variable> values, string name,
            Func<MonitorSettings, string> get, Action<MonitorSettings, string> set)
        {
            values.Add(new Variable
            {
                Name = name,
                Parse = value => string.Equals(value, "inherit", StringComparison.OrdinalIgnoreCase)
                    ? "inherit" : ParseColor(name, value),
                Set = (settings, value) => set(settings, (string)value),
                Format = settings => string.IsNullOrWhiteSpace(get(settings)) ? "inherit" : get(settings)
            });
        }

        private static void AddNumber(List<Variable> values, string name,
            Func<MonitorSettings, double> get, Action<MonitorSettings, double> set,
            double minimum, double maximum, bool pixels)
        {
            values.Add(new Variable
            {
                Name = name,
                Parse = value => ParseNumber(name, value, minimum, maximum, pixels),
                Set = (settings, value) => set(settings, (double)value),
                Format = settings => get(settings).ToString("R", CultureInfo.InvariantCulture) + (pixels ? "px" : "")
            });
        }

        private static string ParseColor(string name, string value)
        {
            if (!CustomizationValues.IsHexColor(value))
                throw Error(name + "：颜色须为 #RRGGBB 或 #RRGGBBAA / Use a six- or eight-digit hex color.");
            return value;
        }

        private static string ParseBackdrop(string value)
        {
            if (string.Equals(value, "none", StringComparison.OrdinalIgnoreCase)) return "none";
            if (string.Equals(value, "acrylic", StringComparison.OrdinalIgnoreCase)) return "acrylic";
            throw Error("--backdrop：只支持 none 或 acrylic / Use none or acrylic.");
        }

        private static int ParseHeadingFontWeight(string value)
        {
            if (value == "400" || string.Equals(value, "normal", StringComparison.OrdinalIgnoreCase)) return 400;
            if (value == "700" || string.Equals(value, "bold", StringComparison.OrdinalIgnoreCase)) return 700;
            throw Error("--heading-font-weight：只支持 normal、bold、400 或 700 / Use normal, bold, 400, or 700.");
        }

        private static string ParseOrnament(string value)
        {
            if (string.Equals(value, "none", StringComparison.OrdinalIgnoreCase)) return "none";
            if (string.Equals(value, "botanical", StringComparison.OrdinalIgnoreCase)) return "botanical";
            throw Error("--ornament：只支持 none 或 botanical / Use none or botanical.");
        }

        private static double ParseNumber(string name, string value, double minimum, double maximum, bool pixels)
        {
            string number = value;
            if (pixels)
            {
                if (!number.EndsWith("px", StringComparison.OrdinalIgnoreCase))
                    throw Error(name + "：尺寸需要 px 单位 / A px unit is required.");
                number = number.Substring(0, number.Length - 2);
            }
            double result;
            if (!IsNumberToken(number) || !double.TryParse(number, NumberStyles.Float,
                CultureInfo.InvariantCulture, out result) || double.IsNaN(result) || double.IsInfinity(result))
                throw Error(name + "：请输入有限数字 / Enter a finite number.");
            if (result < minimum || result > maximum)
                throw Error(string.Format(CultureInfo.InvariantCulture,
                    "{0}：数值须在 {1}–{2} 之间 / Value must be between {1} and {2}.", name, minimum, maximum));
            return result;
        }

        private static bool IsNumberToken(string value)
        {
            if (string.IsNullOrEmpty(value)) return false;
            int i = 0;
            if (value[i] == '+' || value[i] == '-') i++;
            int digits = 0;
            while (i < value.Length && IsDigit(value[i])) { i++; digits++; }
            if (i < value.Length && value[i] == '.')
            {
                i++;
                while (i < value.Length && IsDigit(value[i])) { i++; digits++; }
            }
            if (digits == 0) return false;
            if (i < value.Length && (value[i] == 'e' || value[i] == 'E'))
            {
                i++;
                if (i < value.Length && (value[i] == '+' || value[i] == '-')) i++;
                int exponentStart = i;
                while (i < value.Length && IsDigit(value[i])) i++;
                if (i == exponentStart) return false;
            }
            return i == value.Length;
        }

        private static bool IsDigit(char value)
        {
            return value >= '0' && value <= '9';
        }

        private static string ParseFontFamily(string value)
        {
            string family;
            if (value.Length > 0 && (value[0] == '\'' || value[0] == '"'))
            {
                char quote = value[0];
                var decoded = new StringBuilder();
                int i = 1;
                bool closed = false;
                while (i < value.Length)
                {
                    char c = value[i++];
                    if (c == quote) { closed = true; break; }
                    if (c == '\\')
                    {
                        if (i == value.Length || (value[i] != '\\' && value[i] != quote))
                            throw Error("字体名仅支持转义引号和反斜杠 / Only quote and backslash escapes are supported in font names.");
                        c = value[i++];
                    }
                    decoded.Append(c);
                }
                if (!closed || i != value.Length)
                    throw Error("字体名须为单个完整字符串 / Use one complete font-family string.");
                family = decoded.ToString();
            }
            else
            {
                if (value.IndexOf('"') >= 0 || value.IndexOf('\'') >= 0 || value.IndexOf('\\') >= 0)
                    throw Error("带引号的字体名需要完整包裹 / Quote the entire font-family name.");
                family = value;
            }
            if (string.IsNullOrWhiteSpace(family) || family.Length > 128)
                throw Error("字体名长度须为 1–128 个字符 / Font-family must contain 1–128 characters.");
            foreach (char c in family)
            {
                if (char.IsControl(c) || ";{}()<>:@,!".IndexOf(c) >= 0)
                    throw Error("字体名不能包含列表、函数或代码 / Font-family cannot contain lists, functions, or code.");
            }
            return family;
        }

        private static string QuoteFontFamily(string value)
        {
            if (value == null) throw Error("字体名不能为空 / Font-family cannot be empty.");
            return "\"" + value.Replace("\\", "\\\\").Replace("\"", "\\\"") + "\"";
        }

        private static string ParseAlignment(string value)
        {
            if (value != "left" && value != "center" && value != "right")
                throw Error("--mascot-alignment：仅支持 left、center、right / Use left, center, or right.");
            return value;
        }

        private static FormatException Error(string message)
        {
            return new FormatException(message);
        }

        private sealed class Parser
        {
            private readonly string text;
            private int position;
            private int tokens;

            public Parser(string css)
            {
                if (css == null || css.Length > MaximumBytes || Encoding.UTF8.GetByteCount(css) > MaximumBytes)
                    throw Error("主题内容不能为空且不能超过 64 KiB / Theme input is required and must not exceed 64 KiB.");
                text = css;
                if (text.Length > 0 && text[0] == '\uFEFF') position = 1;
            }

            public List<Declaration> Parse()
            {
                var result = new List<Declaration>();
                var seen = new HashSet<string>(StringComparer.Ordinal);
                SkipTrivia();
                if (position + 5 > text.Length ||
                    string.Compare(text, position, ":root", 0, 5, StringComparison.OrdinalIgnoreCase) != 0)
                    throw Error("主题仅支持 :root { ... } / Only a :root declaration block is supported.");
                position += 5;
                CountToken();
                SkipTrivia();
                Expect('{');
                while (true)
                {
                    SkipTrivia();
                    if (position == text.Length) throw Error("缺少结束括号 } / Missing closing brace.");
                    if (text[position] == '}') { Expect('}'); break; }
                    if (result.Count >= MaximumDeclarations)
                        throw Error("主题变量过多 / Too many theme declarations.");
                    string name = ReadName();
                    Variable variable;
                    if (!VariablesByName.TryGetValue(name, out variable))
                        throw Error("不支持的主题变量 / Unsupported theme variable: " + name);
                    if (!seen.Add(name)) throw Error("主题变量不能重复 / Duplicate theme variable: " + name);
                    SkipTrivia();
                    Expect(':');
                    SkipTrivia();
                    string value = ReadValue();
                    result.Add(new Declaration { Variable = variable, Value = variable.Parse(value) });
                    if (position == text.Length) throw Error("缺少结束括号 } / Missing closing brace.");
                    if (text[position] == ';') Expect(';');
                    else if (text[position] != '}') throw Error("声明之间需要分号 / Separate declarations with semicolons.");
                }
                SkipTrivia();
                if (position != text.Length)
                    throw Error("只支持一个 :root 块，不支持其他选择器或导入 / Only one :root block is supported; no selectors or imports.");
                return result;
            }

            private string ReadName()
            {
                CountToken();
                int start = position;
                while (position < text.Length)
                {
                    char c = text[position];
                    if (!((c >= 'a' && c <= 'z') || IsDigit(c) || c == '-')) break;
                    position++;
                    if (position - start > 64) throw Error("主题变量名过长 / Theme variable name is too long.");
                }
                if (position - start < 3 || text[start] != '-' || text[start + 1] != '-')
                    throw Error("只接受 -- 开头的主题变量 / Expected a supported --theme-variable.");
                return text.Substring(start, position - start);
            }

            private string ReadValue()
            {
                CountToken();
                var value = new StringBuilder();
                char quote = '\0';
                while (position < text.Length)
                {
                    char c = text[position];
                    if (quote == '\0')
                    {
                        if (c == ';' || c == '}') break;
                        if (StartsComment())
                        {
                            SkipComment();
                            value.Append(' ');
                            if (value.Length > MaximumValueLength)
                                throw Error("主题变量值过长 / Theme variable value is too long.");
                            continue;
                        }
                        if (c == '{' || c == '@' || c == '\\')
                            throw Error("不支持嵌套 CSS、导入或转义表达式 / Nested CSS, imports, and escaped expressions are not supported.");
                        if (c == '\'' || c == '"') quote = c;
                    }
                    else if (c == '\\')
                    {
                        value.Append(c);
                        position++;
                        if (position == text.Length) throw Error("字体字符串未结束 / Unterminated font string.");
                        c = text[position];
                    }
                    else if (c == quote)
                    {
                        quote = '\0';
                    }
                    value.Append(c);
                    position++;
                    if (value.Length > MaximumValueLength)
                        throw Error("主题变量值过长 / Theme variable value is too long.");
                }
                if (quote != '\0') throw Error("字体字符串未结束 / Unterminated font string.");
                string result = value.ToString().Trim();
                if (result.Length == 0) throw Error("主题变量值不能为空 / Theme variable value cannot be empty.");
                return result;
            }

            private void SkipTrivia()
            {
                while (position < text.Length)
                {
                    if (char.IsWhiteSpace(text[position])) position++;
                    else if (StartsComment()) SkipComment();
                    else break;
                }
            }

            private bool StartsComment()
            {
                return position + 1 < text.Length && text[position] == '/' && text[position + 1] == '*';
            }

            private void SkipComment()
            {
                CountToken();
                int end = text.IndexOf("*/", position + 2, StringComparison.Ordinal);
                if (end < 0) throw Error("CSS 注释未结束 / Unterminated CSS comment.");
                position = end + 2;
            }

            private void Expect(char expected)
            {
                CountToken();
                if (position == text.Length || text[position] != expected)
                    throw Error("主题语法错误，缺少 / Expected: " + expected);
                position++;
            }

            private void CountToken()
            {
                tokens++;
                if (tokens > MaximumTokens) throw Error("主题内容过于复杂 / Too many theme tokens.");
            }
        }
    }
}
