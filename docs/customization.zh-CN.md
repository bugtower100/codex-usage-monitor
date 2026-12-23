# 默认主题、悬浮任务区与 Token 用量

本分支基于 D1NOOO/codex-usage-monitor v0.3.3，保留原生 Windows 悬浮窗与额度查询方式。新增选项位于托盘菜单的「外观设置」，支持实时预览；「保存并关闭」写入 `settings.json`，取消恢复此前设置。

展开任务栏的正文默认字号为 15px。可在「外观设置 → 排版与尺寸 → 任务字号」调整为 12–22px，展开的悬浮任务栏会实时预览。项目标题、说明、Token 数字和行高随之缩放；内容超出屏幕时可滚动查看。旧配置缺少此字段时采用新的默认字号。JSON 字段为 `Style.TaskFontSize`，CSS 变量为 `--task-font-size`。

## 安装本分支的开发构建

打开本 fork 的 [Actions → CI](https://github.com/bugtower100/codex-usage-monitor/actions/workflows/ci.yml)，选择本功能分支或对应 PR 的成功运行，下载 `CodexRateMonitor-windows` 构建产物。解压到一个新目录，退出旧监视器，再启动其中的 `CodexRateMonitor.exe`。开发构建不是正式 Release，版本号可能与上游相同。

保留原有设置时，将旧的 `settings.json` 复制到新目录。新增字段缺失时有兼容默认值；若想使用新版主题与等高卡片，在外观设置点击「默认预设」，再保存。已有自定义配色不会自动替换；首次安装的配置使用新版默认主题及 36 的重置券行高。

## 默认主题与透光效果

“默认预设”采用新艺术风格的浅象牙色、植物绿和细金线。顶部短标题与项目名使用 A 版「霞鹜文楷轻便版 Medium」，正文与 Token 保持清晰。叶片与中央花苞在独立的顶部留白中绘制，不覆盖额度文字；静态植物曲线直接绘制在原有位图表面，不加载纹理图片、不增加动画或定时器。金色只用于装饰，文字保持不透明。预设默认使用不模糊的透光效果，避免厚重磨砂；需要原生磨砂时，可以在“玻璃效果”中切换。底色与卡片分别控制不透明度，整体不透明度通常保持 100%。这些背景透明度不会再被直接赋给不接受透明色的 WinForms 窗口背景，修复“控件不支持透明的背景色”错误。

桌面悬浮模式的原生玻璃通过 Windows 合成器处理主悬浮窗背后的内容。Windows 11 优先使用系统 Acrylic 材质；Windows 10 尝试原生 Acrylic / Blur。是否可用由系统版本、显卡和系统设置决定。高对比度、远程会话、系统关闭透明效果或原生调用不可用时，自动改用较实的清晰底色。窗口吸附模式也使用清晰底色，保证鼠标点击继续传递到被吸附的应用。伴随背景只覆盖卡片区域，不覆盖顶部图片的透明留白，并随主窗移动、隐藏和销毁。

想先比较透光效果，可以将“背景效果”设为“不模糊”，保留底色和卡片的透明度；想比较原生模糊，则切换到桌面悬浮模式并选择“原生毛玻璃”。整体不透明度保持 100%，文字不会随着背景一起变淡。

构建包在 `resources/fonts` 中提供所选的一款标题字体及完整 OFL 授权文件，无需手动安装到 Windows。程序只在使用该字体时加载一次，并在进程内复用；其它自定义字体仍使用系统已安装字体。请保留整个解压目录，勿只移动 EXE。字体文件缺失时会回退到系统字体，不影响任务和用量显示。构建时从官方固定版本下载并校验 SHA-256；来源与许可见[第三方字体说明](third-party-fonts.md)。

构建包内的 `style-examples/default.css` 与「默认预设」采用同一配色。原 `style-examples/autumn-translucent.css` 和 `style-examples/autumn.css` 作为旧主题保留，仍可单独导入。当前任务卡片、交替行、统计区和 Token 强调色可以独立设置；改条纹颜色不会再连带改变数字颜色。

设置页中的预览用于检查配色和布局；实际背景模糊以桌面的主悬浮窗为准。`--backdrop` 是程序显式支持的主题变量，仍不接受任意浏览器 CSS 或 `backdrop-filter` 规则。

## 同窗展开任务

点击悬浮条底部的任务入口，任务区在同一个窗口内向下展开；再次点击箭头收起。屏幕下方空间不足时，整个悬浮窗向上调整，任务区仍在悬浮条下方；小屏幕可在任务区使用滚轮。窗口和按钮位置不会随每轮扫描重建，相同任务快照不会额外触发重绘。

任务区同时显示所有已识别的活动主对话，分别保留项目、标题、状态和本轮 Token；需要回复或批准的任务优先显示，折叠栏显示活动任务总数及需处理的数量。任务较多时可滚动查看。最近任务另列最多 5 个非活动主对话，同一对话只显示最新一轮，技能调用产生的子代理不单独列入当前或最近任务。最近对话按活动时间排序，再按各自的项目分组；较大的项目标题只显示一次，对话逐行缩进排列，各自最新一轮的 Token 在右侧对齐。工作目录不同但名称相同的项目不会合并。项目名来自日志记录的工作目录，缺失时不从对话内容猜测。对话标题优先使用本机 `session_index.jsonl` 保存的名称，缺失时使用该对话可读取的用户请求。没有进行中的任务时直接显示空闲，不把整个会话的累计值冒充当前轮次用量。

最近任务保留精确 Token 数，并在数字下方显示相对用量条：当前列表中已知的最高值对应满条，其他任务按比例显示。未知用量保持“—”且不绘制用量条，真实零用量显示空条。用量条只用于比较这些任务的 Token 消耗；账户七天额度百分比由独立接口提供，不能据此换算单个任务占用了多少七天额度。

“用量统计”默认收起。点击后显示本周／本月／最高单次三列，以及最高单次用量对应的对话名；再次点击收起。普通刷新、折叠任务区或隐藏后恢复都会保留本次运行中的统计展开选择。长标题按可用空间换行或省略，小屏幕仍可滚动。最高对话从完整的已索引记录中选取，可以不在最近 5 条之内；并列时优先显示较新的任务。

额度详情提示只在鼠标停留于额度区域时出现，任务列表和统计区不会再弹出额度白框。同一次停留期间保持提示内容稳定，下次停留读取最新额度和更新时间；额度卡片照常刷新。置顶检查会避让提示，且仅在窗口顺序确实变化时重新置顶。

底部右侧的减号按钮一键隐藏整个悬浮窗。隐藏后继续统计和发送完成提醒，自动刷新不会将窗口重新显示；通过托盘菜单“显示悬浮窗”或双击托盘图标恢复。折叠任务区和隐藏整个悬浮窗是两个独立操作。

吸附模式平时保持点击穿透；通过托盘“任务与 Token…”展开时，当前悬浮窗暂时成为可操作的任务区，收起后恢复吸附与穿透。程序不再创建独立任务窗口，也不再让两个窗口反复争抢置顶位置。

任务来源是本机 Codex 会话日志：使用 `CODEX_HOME` 指定的目录，否则读取用户目录下 `.codex/sessions`。包括写入这些本机日志的 VS Code Codex 会话；网页对话、其它电脑或未保存到本机的云任务不会出现在这里。

外观设置只保留任务监控和任务完成提醒两个开关。程序识别主对话的真实完成事件后，在原悬浮条中显示对勾和“任务已完成”；点击展开可看项目、对话和本轮 Token，再次收起即已读。仍有当前任务运行或等待操作时，悬浮条优先显示当前状态，其他对话的完成提示不会覆盖它；子代理完成不单独提醒。悬浮窗可见时不另弹系统气泡，隐藏或全屏避让时才使用原有托盘通知兜底。每轮只提醒一次，首次读取历史记录或补扫统计不会批量提醒。长时间没有新记录不会被当作完成。

需要回复、批准命令、批准修改或授予权限时，悬浮条显示深琥珀色感叹号和明确状态，展开后显示简短说明。点击查看不会解除待操作状态；对应请求被处理、取消或任务结束后才解除。问题可以是非阻塞的，因此“需要回复”不等同于整个任务暂停。

普通会话日志不保存全部 VS Code 审批事件。日志模式只显示能够确认的待回复请求，不根据长时间无输出猜测审批。Windows 原生 VS Code 可选用[实时状态连接说明](real-time-status.zh-CN.md)中的桥接器，旁路接收真实请求和解决事件。桥接器不批准、拒绝或代填任何请求；它是通过开发用 CLI 覆盖设置实现的可选集成，需要一次配置，并可随时恢复原设置。

## Token 统计口径

| 项目 | 含义 |
|---|---|
| 当前／最近任务 | 有可靠起始基线时，该轮开始后会话累计快照的差值 |
| 本周 | 本机时间周一零点以来，已索引 Token 事件的增量合计 |
| 本月 | 本机时间当月第一天零点以来，已索引 Token 事件的增量合计 |
| 最高单次 | 已索引任务中，有可靠本轮总量的最大值 |

统计使用独立的分批历史索引，不只汇总显示出来的最近 5 条任务。跨周、跨月的任务按 Token 事件时间分配增量；重复累计快照不会重复相加。未知用量显示“—”，真实的零用量显示“0”。首次索引进行中、日志缺失或达到扫描上限时，显示加载中或部分记录提示；不把尚未覆盖的记录当成零。

日志读取和历史索引在后台分批执行，限制文件数量、每次读取量、行大小与保存的任务摘要数量。只保留短标题、状态和统计需要的数据，不读取登录凭据、不发送提示词、不执行日志里的工具调用。损坏行或尚未写完的末行不会使主窗口崩溃。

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

默认预设中的临期文字使用深赭色 `#76380E` 和深红色 `#64201E`，让小字号提醒在浅背景上更清楚。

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

现成主题：[默认预设](../style-examples/default.css)、[深蓝灰](../style-examples/deep-blue.css)；旧版[浅秋透光](../style-examples/autumn-translucent.css)与[浅秋磨砂](../style-examples/autumn.css)保留供选择。

```css
:root {
  --backdrop: none;
  --backdrop-tint: #E8EED630;
  --background: #F5F2E8C0;
  --background-end: #EAF0E3B8;
  --card-background: #FFFFFF42;
  --card-background-end: #FFFDF328;
  --task-card-background: #FFFDF35C;
  --task-row-background: #58704A10;
  --statistics-background: #FFFFFF48;
  --task-token-text: #294531;
  --divider: #85936A36;
  --surface-highlight: #FFFFFF80;
  --text: #283E31;
  --heading-font-family: "LXGW WenKai Lite Medium";
  --heading-font-weight: 400;
  --ornament: botanical;
  --opacity: 1;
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
| 组件配色 | `--task-card-background`, `--task-row-background`, `--statistics-background`, `--task-token-text`, `--divider` |
| 静态材质 | `--background-end`, `--card-background-end`, `--surface-highlight` |
| 原生玻璃 | `--backdrop`（`none` / `acrylic`）, `--backdrop-tint`（RGBA） |
| 字体与外观 | `--font-size`, `--reset-font-size`, `--task-font-size`（12–22px）, `--font-family`, `--heading-font-family`（字体名 / `inherit`），`--heading-font-weight`（`normal` / `bold` / `400` / `700`）, `--ornament`（`none` / `botanical`）, `--corner-radius`, `--opacity`, `--scale` |
| 布局 | `--stacked-card-width`, `--usage-row-height`, `--credits-row-height`, `--row-gap` |
| 倒计时 | `--weekly-warning-hours`, `--credits-warning-hours`, `--weekly-countdown-color`, `--credits-countdown-color` |
| 图片布局 | `--mascot-height`, `--mascot-max-width`, `--mascot-gap`, `--mascot-alignment` |

尺寸使用 `px`；透明度和缩放使用小数；提醒阈值使用小时数；颜色使用 `#RRGGBB` 或 `#RRGGBBAA`，透明度在最后两位；字体名称可以加引号。图片路径与功能开关通过界面或 JSON 设置，不写入 CSS 主题。

新增的“组件配色”和“静态材质”变量也接受 `inherit`。旧 JSON 中缺少这些字段时会持续继承父颜色，不会复制并锁定导入时的颜色；导入部分 CSS 时，未写的设置仍按原有规则保留。需要清除已有独立配色时，显式写入 `inherit`。

| 变量 | `inherit` 的来源或效果 |
|---|---|
| `--background-end` | 跟随 `--background`，成为纯色底板 |
| `--card-background-end` | 跟随 `--card-background`，成为纯色额度卡片 |
| `--task-card-background`, `--statistics-background` | 跟随 `--card-background`，直接使用其 RGBA |
| `--task-row-background` | 跟随 `--track` |
| `--task-token-text` | 跟随 `--text` |
| `--divider` | 跟随 `--border` |
| `--surface-highlight` | 极淡的白色细亮边 `#FFFFFF28`；设为 `#FFFFFF00` 可关闭 |

两个 `*-end` 颜色仅绘制从上到下的静态渐变，细亮边绘制在原有表面内；没有背景截图、额外纹理位图、动态噪点或新的刷新定时器。任务区不再强加固定的卡片透明度。提醒继续使用独立倒计时文字颜色，在浅底上保留深赭／深锈红的对比度。系统磨砂不可用时的可读性回退仍然生效。

示例主题使用了新增变量，需要本版程序；旧程序会按严格校验提示不支持。`--background-end` 并非模糊强度，`--surface-highlight` 也不会产生真实的背景折射。

## 构建与验证

使用 Windows 10/11、.NET Framework 4.8 和 PowerShell：

```powershell
.\scripts\verify.ps1
.\scripts\build.ps1
.\scripts\test-customization.ps1
.\scripts\test-task-activity.ps1
.\scripts\test-task-panel.ps1
.\scripts\test-task-notifications.ps1
.\scripts\test-glass-backdrop.ps1
```

CI 还运行原有额度刷新、身份恢复、窗口附着、DPI 与布局回归，构建产物包含可运行程序和主题示例。定制版的更新检查指向本 fork，避免被上游原版更新覆盖；fork 尚无正式 Release 时，更新检查可能显示暂时无法检测更新。

`--heading-font-family: inherit` 让项目标题沿用正文字体；`--ornament: none` 关闭植物线饰。新变量缺失的旧 JSON 仍沿用原有字体与无装饰效果，导入旧主题示例也会显式恢复这种表现。新艺术默认主题不包含字体文件或远程资源，系统找不到指定字体时使用本地字体回退。
