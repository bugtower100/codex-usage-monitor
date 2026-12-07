# 悬浮窗定制：布局、倒计时、图片与 CSS 主题

本分支基于 D1NOOO/codex-usage-monitor v0.3.3，保留原生 Windows 悬浮窗与额度查询方式。新增选项位于托盘菜单的「外观设置」，支持实时预览；「保存并关闭」写入 `settings.json`，取消恢复此前设置。

## 安装本分支的开发构建

打开本 fork 的 [Actions → CI](https://github.com/bugtower100/codex-usage-monitor/actions/workflows/ci.yml)，选择本功能分支或对应 PR 的成功运行，下载 `CodexRateMonitor-windows` 构建产物。解压到一个新目录，退出旧监视器，再启动其中的 `CodexRateMonitor.exe`。开发构建不是正式 Release，版本号可能与上游相同。

保留原有设置时，将旧的 `settings.json` 复制到新目录。新增字段缺失时有兼容默认值；若想使用本分支的暖色与等高卡片，在外观设置点击「秋日预设」，再保存。首次安装的默认配置已经使用秋日配色及 36 的重置券行高。

## 让重置券框独立变大

「卡片与倒计时」增加四项：

| 界面设置 | JSON 字段 | 范围 | 作用 |
|---|---|---|---|
| 竖排卡片宽度 | `Layout.StackedCardWidth` | 180–640 | 同时控制竖排中的用量与券框宽度 |
| 用量框高度 | `Layout.UsageRowHeight` | 24–100 | 竖排用量框高度 |
| 重置券框高度 | `Layout.CreditsRowHeight` | 22–120 | 独立控制券框高度 |
| 竖排行间距 | `Layout.RowGap` | 0–32 | 竖排各行间距 |

这些尺寸随整体缩放和 Windows 显示缩放变化。建议起点是宽 280、用量高 36、券框高 36、间距 6。若要突出重置券，把券框高度改成 44 或 48；无需一起扩大字号。横排维持原有卡片宽度；券框设置超过 30 时会加高该框及外框，用量框保持原高度并垂直居中。

```json
"Layout": {
  "StackedCardWidth": 280,
  "UsageRowHeight": 36,
  "CreditsRowHeight": 36,
  "RowGap": 6
}
```

## 倒计时与变色

默认在周额度距离下次重置不超过 **8 小时**、最早到期的重置券距离到期不超过 **24 小时**时，改变对应的时间文字颜色。数量、百分比和用量进度条仍沿用各自的颜色规则。

浅色及秋日预设的临期文字使用深赭色 `#93600E` 和深红色 `#80231B`，让小字号提醒在浅背景上更清楚。

- 「接近截止时间时变色」控制颜色提醒。
- 「显示剩余时长」控制周额度和重置券的时间格式。可以关闭它，继续显示日期，同时保留颜色提醒。
- 两个阈值与颜色可以独立调整，阈值单位为小时，包含临界时刻。
- 未知截止时间不会伪造倒计时；到达已知截止时间后显示「待刷新」，等待服务端确认新额度或券状态，不推断额度已经恢复或券已经消耗。
- 每秒在本地检查显示状态，不增加额度和重置券的网络查询频率。时间色提醒是窗口内提示，不是系统弹窗。

```json
"Countdown": {
  "Enabled": true,
  "ShowRemaining": true,
  "WeeklyWarningHours": 8,
  "CreditsWarningHours": 24,
  "WeeklyColor": "#93600E",
  "CreditsColor": "#80231B"
}
```

## 在顶部放小 Q 人

在「顶部图片（小 Q 人）」点击「选择图片」，选择本机的 PNG、JPG 或 BMP。可设置图片高度与宽度上限、左右/居中对齐以及图片到卡片的间距。图片始终保持原比例。

透明 PNG 的透明部分会露出桌面，不会铺上卡片底色。JPG 没有透明通道，原来的黑底或白底会正常保留；程序不自动抠图。图像只从本地读取，不上传，也不请求远程图片地址。不支持动画、SVG 和 WebP。

图片缺失、损坏或路径被移除时，隐藏图片区，保留额度窗口。替换同一路径下的图片后会自动重新读取，源文件不会一直被锁住。桌面模式可拖动组合窗口，窗口吸附模式继续点击穿透。

```json
"Mascot": {
  "Enabled": true,
  "ImagePath": "assets/mascot.png",
  "Height": 100,
  "MaxWidth": 260,
  "Gap": 0,
  "Alignment": "center"
}
```

相对路径以程序所在目录为基准。示例中的 `assets/mascot.png` 需要自行放入；仓库和构建包不包含个人角色图片。用选择按钮时也可选择本机绝对路径，个人设置文件不要提交到公开仓库。

## CSS 主题变量

「导入 CSS 主题」读取一次主题文件，将已支持的变量转换为设置，实时预览，保存后写入 JSON。「导出 CSS 主题」可以将当前配色、字号、布局和提醒色写成主题文件。导入后可以继续用界面修改，CSS 文件不会在后台反复覆盖设置。

**这是原生绘制支持的有限 CSS 主题变量，不是浏览器 CSS 引擎。** 只接受一个 `:root` 声明块和下列变量；不支持选择器布局、Flexbox/Grid、动画、`@import`、`url()`、`var()` 或脚本。未知属性和非法值会报错，整份导入失败时不部分覆盖原主题。文件采用 UTF-8，大小不超过 64 KiB。

现成主题：[秋日](../style-examples/autumn.css)、[深蓝灰](../style-examples/deep-blue.css)。

```css
:root {
  --background: #F1C98E;
  --card-background: #FFF0D6;
  --text: #533A2B;
  --stacked-card-width: 280px;
  --usage-row-height: 36px;
  --credits-row-height: 44px;
  --row-gap: 6px;
  --weekly-warning-hours: 8;
  --credits-warning-hours: 24;
  --weekly-countdown-color: #93600E;
  --credits-countdown-color: #80231B;
}
```

| 类别 | 支持的变量 |
|---|---|
| 配色 | `--background`, `--card-background`, `--border`, `--text`, `--muted-text`, `--track`, `--primary`, `--secondary`, `--warning`, `--danger` |
| 字体与外观 | `--font-size`, `--reset-font-size`, `--font-family`, `--corner-radius`, `--opacity`, `--scale` |
| 布局 | `--stacked-card-width`, `--usage-row-height`, `--credits-row-height`, `--row-gap` |
| 倒计时 | `--weekly-warning-hours`, `--credits-warning-hours`, `--weekly-countdown-color`, `--credits-countdown-color` |
| 图片布局 | `--mascot-height`, `--mascot-max-width`, `--mascot-gap`, `--mascot-alignment` |

尺寸使用 `px`；透明度和缩放使用小数；提醒阈值使用小时数；颜色使用十六进制颜色；字体名称可以加引号。图片路径与功能开关通过界面或 JSON 设置，不写入 CSS 主题。

## 构建与验证

使用 Windows 10/11、.NET Framework 4.8 和 PowerShell：

```powershell
.\scripts\verify.ps1
.\scripts\build.ps1
.\scripts\test-customization.ps1
```

CI 还运行原有额度刷新、身份恢复、窗口附着、DPI 与布局回归，构建产物包含可运行程序和主题示例。定制版的更新检查指向本 fork，避免被上游原版更新覆盖；fork 尚无正式 Release 时，更新检查可能显示暂时无法检测更新。
