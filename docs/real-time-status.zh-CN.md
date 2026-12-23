# VS Code 真实待确认状态：可选桥接

此功能用于 **Windows 原生运行的 Codex VS Code 扩展**。桥接器观察扩展与其原有 Codex CLI 之间的真实消息，让悬浮窗显示“等待批准”或“需要回复”。批准、拒绝和填写答案仍在 VS Code 中完成。

普通会话日志不完整保存待批准事件；监视器自行启动的额度查询进程也不是 VS Code 的运行进程。仅凭长时间没有新日志，不能判断正在等待用户。未启用桥接时，监视器继续提供日志中的任务和 Token 信息，不猜测待批准状态。

## 推荐：一键配置

托盘中的实时提醒状态指的是**审批桥接通道**。VS Code 已打开、能够聊天，或者已经显示任务与 Token，都不代表该通道已经接入。“审批提醒：未检测到桥接 · 点击接入…”表示尚未检测到有效的运行通道，不表示 VS Code 没有启动；“审批提醒：桥接状态待核对 · 接入设置…”表示状态读取或覆盖不完整，应先核对状态，不能据此判断全部请求已经解除。

1. 完整解压程序包。`connect-vscode.ps1`、`connect-vscode.cmd`、`CodexMonitorBridge.exe`、`CodexRateMonitor.exe` 应位于同一目录。如果收到的是单独的接入工具包，把其中两个脚本放入现有程序目录即可；不需要替换 EXE。
2. 打开正在使用的 Windows 原生 VS Code 和 Codex，点击托盘的“点击接入…”或“接入设置…”，或双击 `connect-vscode.cmd`。工具会优先从运行中的 VS Code 找到安装目录，显示将要使用的设置文件、真实 CLI 和桥接器路径。遇到多个安装、配置文件或 CLI 候选时，会要求选择或明确路径；不确定时留空取消。
3. 出现“接入配置已保存”或“配置已正确”后，等待当前任务结束，再在 VS Code 命令面板运行 **Developer: Reload Window（重载窗口）**，重新打开 Codex 并开始任务。配置器不会关闭 VS Code。托盘显示“审批提醒：桥接已连接 · 接入设置…”后，才表示运行通道已接入。

工具只配置 `chatgpt.cliExecutable` 与桥接器的 `realCliPath`：保留 VS Code 设置的注释、尾逗号及其他字段；识别安装目录旁的便携版 `data` 和常规用户目录；尊重原有 CLI 覆盖，排除监视器自身的额度查询进程。它不修改审批权限、全局执行策略或用户环境变量，不需要管理员权限，也不会启动常驻服务。若 `CODEX_MONITOR_REAL_CLI` 与所选 CLI 冲突，会停止并解释原因。

写入前会备份两处原配置，备份位于各自文件旁，名称包含 `.codex-monitor-backup-`。原文件不存在时保存 `.absent` 说明标记；该标记不是 JSON 配置。第二处写入失败时会撤销第一处修改；如果期间检测到其他程序改变文件，会保留外部修改并提示核对备份。重复运行且配置一致时，不会重复写入或新增备份。

安装位置未自动找到时，可以指定目录（将示例路径替换为本机实际路径）：

```powershell
.\connect-vscode.cmd -VsCodeDirectory "C:\Program Files\Microsoft VS Code"
```

只查看计划、不修改配置：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\connect-vscode.ps1 -WhatIf
```

还可使用 `-SettingsPath` 指定当前配置文件的用户 `settings.json`、`-CliPath` 指定原生 CLI、`-ExtensionDirectory` 指定扩展目录。`-NonInteractive` 会在有歧义时直接停止，不自动选择。脚本默认以自身所在目录寻找监视器和桥接器；开发调试可显式传入 `-PackageDirectory`。`bridge.settings.json` 和用户设置文件都可以原先不存在，无需预先复制示例配置。

## 手动配置

1. 将本构建解压到固定目录，例如 `C:\Tools\CodexRateMonitor`。目录中应有 `CodexMonitorBridge.exe` 和 `CodexRateMonitor.exe`。更新时保留原有监视器设置。
2. 找到 **当前 Codex 扩展实际使用的原生 `codex.exe`**。通常位于 `%USERPROFILE%\.vscode\extensions` 中 `openai.chatgpt-...` 扩展目录的 `bin` 子目录。路径和版本以本机为准；不同版本的目录结构可能不同。如果已经设置过 `chatgpt.cliExecutable`，先记录原值并使用该值指向的真实 CLI。不要选择桥接器自身、`codex.cmd` 或 PowerShell 包装脚本，也不要随意换成另一个版本的 CLI。
3. 在桥接器旁复制 `bridge.settings.example.json` 为 `bridge.settings.json`，将 `realCliPath` 替换成上一步找到的绝对路径。JSON 中反斜杠需要写成 `\\`。也可以使用用户环境变量 `CODEX_MONITOR_REAL_CLI` 指定绝对路径；环境变量优先。

```json
{
  "realCliPath": "C:\\Users\\你的用户名\\.vscode\\extensions\\实际扩展目录\\bin\\实际平台目录\\codex.exe"
}
```

4. 在 VS Code 的**用户设置 JSON** 中设置桥接器路径；这是 VS Code 设置，不是 Codex 的 `config.toml`：

```json
{
  "chatgpt.cliExecutable": "C:\\Tools\\CodexRateMonitor\\CodexMonitorBridge.exe"
}
```

5. 等待当前任务结束后，重载 VS Code 窗口，启动监视器，正常开始一条 Codex 任务。遇到真实批准或输入请求时，在悬浮窗查看提醒；在 VS Code 中处理后，提醒会随对应消息解除。不要为了测试而降低原有权限限制。

监视器默认不修改 VS Code 设置。用户主动启动一次性接入工具后，工具才会备份并写入 `chatgpt.cliExecutable` 与 `realCliPath`；仅打开监视器或查看提醒不会执行配置。接入工具和监视器都不修改扩展文件、Codex 权限或 Hooks 信任记录。

## 更新、移动目录与恢复

建议保留固定的程序目录，更新时保留已有的 `bridge.settings.json` 和监视器设置。已配置的 Windows x64 官方扩展路径（`openai.chatgpt-版本-win32-x64/bin/windows-x86_64/codex.exe`）会在桥接器每次启动时自动解析同一扩展目录下的有效版本：优先使用唯一明确登记的版本，安装清单缺失或漏记时只接受唯一非废弃且包身份、版本匹配的候选。不依赖旧版文件仍存在，也不按目录时间猜测最新版本。旧路径仅作为定位锚点，不会在运行时覆盖用户配置；不增加常驻扫描、网络查询或定时器。扩展更新后等待正在执行的任务结束，重载 VS Code 即可使用新版本。

如果登记存在歧义、目录结构变化、只有较旧版本、包信息损坏或找不到可验证的程序，桥接器会明确停止并提示重新接入，可用 `-CliPath` 指定当前版本。自定义 CLI、其他平台目录及 `CODEX_MONITOR_REAL_CLI` 环境变量仍按原路径处理；在桥接配置中设置 `"followExtensionUpdates": false` 可明确固定路径。选择 VS Code 命名配置文件时，配置工具记录其扩展清单（存在时）；不同配置文件若使用不同扩展版本，应分别使用独立桥接目录，避免共享配置歧义。

移动程序文件夹后，VS Code 中保存的桥接器绝对路径也需要更新。先在新目录运行接入工具，等待当前任务结束后重载并确认桥接连接，再移除旧目录。若旧目录已经删除，运行新目录的工具时用 `-CliPath` 明确提供真实 CLI 路径。

需要撤销接入时，分别核对并恢复用户 `settings.json` 和 `bridge.settings.json` 对应的备份；同一次操作的两份备份使用相同时间戳与标识。如果之后还修改过其他设置，应只恢复本次变更的字段，保留后续修改。`.absent` 表示原文件不存在，不能把它当作 JSON 覆盖回去；确认没有后续新增内容时，可以删除工具新建的对应配置文件。恢复后同样应等当前任务结束再重载 VS Code。

## 兼容性与验证范围

OpenAI 将 `chatgpt.cliExecutable` 标记为 **仅供开发使用**，并提示覆盖内置可执行文件可能影响扩展功能。因此这是可选集成，不是 OpenAI 提供的正式监控接口。默认不启用；已有日志统计不依赖它。WSL、远程 VS Code 和非 Windows 客户端不在本版适配范围内。

自动化测试验证协议透明转发、并发管道、参数、退出码、请求生命周期和状态文件边界。真实 VS Code 扩展仍需按本机安装版本完成上述配置并验证；不能把模拟协议测试当作用户本机已经通过的集成测试。

若扩展无法启动或功能异常，恢复此前的 `chatgpt.cliExecutable` 值；此前未设置时删除这一项，然后重载 VS Code。无需修改或重新安装 Codex 扩展。

## 轻量与数据范围

桥接器不额外运行一份 Codex，只转发本来由扩展启动的 CLI。stdin、stdout、stderr 原始字节和命令参数透明传递，不生成、回答或批准协议请求；未知方法直接通过。完整请求先做有界的内存记录再转发，保证极快的客户端回复也能正确解除提醒。状态文件写入在独立后台线程进行，失败不会阻塞模型消息；临时写入失败时保留上一份有效快照并退避重试，恢复后无需等待新任务事件。正常空闲时不定时写入。重复的请求与线程状态不再次分配状态记录或写快照；两个方向的行缓冲从 4 KiB 开始，按需增长至原有 64 KiB 上限，大消息处理完后释放超出 16 KiB 的临时缓冲。非 app-server 命令不建立状态索引。实际内存仍受 .NET 运行库、消息规模和 Windows 工作集管理影响。

监视器只读取 `%LOCALAPPDATA%\CodexRateMonitor\bridge` 下的小型状态快照：进程 ID、启动时间、线程／轮次／请求 ID、请求类别、少量运行状态。文件不包含问题正文、命令内容、工具输出、账号或完整协议日志。每份快照最多 64 KiB，最多保存 64 个待处理请求与 32 个线程；溢出标记为不完整，避免把未覆盖的记录当作已解除。快照不完整或读取异常时，托盘入口会提示“桥接状态待核对”，不会仅显示已连接。启动时清理失效进程记录，并限制同时保存的桥接快照数量。

请求以真实 ID 去重，并单独保留首次收到请求的时间；其它会话更新或请求重放不会刷新这个时间，避免复活已完成轮次的旧提醒。对应客户端回复、`serverRequest/resolved`、匹配轮次完成或线程关闭时解除。非阻塞输入请求显示“需要回复”，不冒充整个任务暂停。桥接进程退出时删除快照；监视器还校验进程启动时间，防止系统复用进程 ID 后误读旧提醒。正常等待可能很长，因此不用固定超时把真实待确认请求清掉。

桥接也读取 `thread/status/changed` 中明确的 `waitingOnApproval` 和 `waitingOnUserInput` 标记。当大消息超出观察上限、未能记录具体请求时，仍可显示通用的“等待你批准”或“需要你回复”；标记解除或对应轮次结束后移除这条状态提醒。具体请求仍按真实 ID 解除，状态标记不会覆盖其非阻塞属性。只有一个任务、会话日志没有新增内容或 Token 不变时，提醒也会独立刷新，折叠和展开使用同一状态。更新此功能需同时替换监视器和桥接器，并在当前任务结束后重载 VS Code。桌面客户端继续使用自身审批弹窗，不在此桥接的接入范围内。

## 协议依据

- [Codex IDE 设置](https://learn.chatgpt.com/docs/developer-settings?surface=ide)：`chatgpt.cliExecutable` 的用途与开发用途限制。
- [Codex App Server](https://learn.chatgpt.com/docs/app-server.md)：JSONL stdio、审批／输入请求、`serverRequest/resolved` 与线程状态。
- [OpenAI Codex 源码](https://github.com/openai/codex/tree/main/codex-rs/app-server)：运行状态和消息生命周期。

本地验证命令：

```powershell
.\scripts\build.ps1
.\scripts\test-status-bridge.ps1
.\scripts\test-live-status.ps1
.\scripts\test-vscode-connection-setup.ps1
```
