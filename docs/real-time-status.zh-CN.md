# VS Code 真实待确认状态：可选桥接

此功能用于 **Windows 原生运行的 Codex VS Code 扩展**。桥接器观察扩展与其原有 Codex CLI 之间的真实消息，让悬浮窗显示“等待批准”或“需要回复”。批准、拒绝和填写答案仍在 VS Code 中完成。

普通会话日志不完整保存待批准事件；监视器自行启动的额度查询进程也不是 VS Code 的运行进程。仅凭长时间没有新日志，不能判断正在等待用户。未启用桥接时，监视器继续提供日志中的任务和 Token 信息，不猜测待批准状态。

## 一次配置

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

5. 重载 VS Code 窗口，启动监视器，正常开始一条 Codex 任务。遇到真实批准或输入请求时，在悬浮窗查看提醒；在 VS Code 中处理后，提醒会随对应消息解除。不要为了测试而降低原有权限限制。

程序不会自动编辑 VS Code 设置、扩展文件、Codex 权限或 Hooks 信任记录。扩展更新后若原 CLI 路径变化，需要更新 `bridge.settings.json`。应使用同一扩展附带的 CLI，避免协议版本不匹配。

## 兼容性与验证范围

OpenAI 将 `chatgpt.cliExecutable` 标记为 **仅供开发使用**，并提示覆盖内置可执行文件可能影响扩展功能。因此这是可选集成，不是 OpenAI 提供的正式监控接口。默认不启用；已有日志统计不依赖它。WSL、远程 VS Code 和非 Windows 客户端不在本版适配范围内。

自动化测试验证协议透明转发、并发管道、参数、退出码、请求生命周期和状态文件边界。真实 VS Code 扩展仍需按本机安装版本完成上述配置并验证；不能把模拟协议测试当作用户本机已经通过的集成测试。

若扩展无法启动或功能异常，恢复此前的 `chatgpt.cliExecutable` 值；此前未设置时删除这一项，然后重载 VS Code。无需修改或重新安装 Codex 扩展。

## 轻量与数据范围

桥接器不额外运行一份 Codex，只转发本来由扩展启动的 CLI。stdin、stdout、stderr 原始字节和命令参数透明传递，不生成、回答或批准协议请求；未知方法直接通过。完整请求先做有界的内存记录再转发，保证极快的客户端回复也能正确解除提醒。状态文件写入在独立后台线程进行，失败不会阻塞模型消息；临时写入失败时保留上一份有效快照并退避重试，恢复后无需等待新任务事件。正常空闲时不定时写入。

监视器只读取 `%LOCALAPPDATA%\CodexRateMonitor\bridge` 下的小型状态快照：进程 ID、启动时间、线程／轮次／请求 ID、请求类别、少量运行状态。文件不包含问题正文、命令内容、工具输出、账号或完整协议日志。每份快照最多 64 KiB，最多保存 64 个待处理请求与 32 个线程；溢出标记为不完整，避免把未覆盖的记录当作已解除。快照不完整时，托盘入口会提示“部分状态待核对”，不会仅显示已连接。启动时清理失效进程记录，并限制同时保存的桥接快照数量。

请求以真实 ID 去重，并单独保留首次收到请求的时间；其它会话更新或请求重放不会刷新这个时间，避免复活已完成轮次的旧提醒。对应客户端回复、`serverRequest/resolved`、匹配轮次完成或线程关闭时解除。非阻塞输入请求显示“需要回复”，不冒充整个任务暂停。桥接进程退出时删除快照；监视器还校验进程启动时间，防止系统复用进程 ID 后误读旧提醒。正常等待可能很长，因此不用固定超时把真实待确认请求清掉。

## 协议依据

- [Codex IDE 设置](https://learn.chatgpt.com/docs/developer-settings?surface=ide)：`chatgpt.cliExecutable` 的用途与开发用途限制。
- [Codex App Server](https://learn.chatgpt.com/docs/app-server.md)：JSONL stdio、审批／输入请求、`serverRequest/resolved` 与线程状态。
- [OpenAI Codex 源码](https://github.com/openai/codex/tree/main/codex-rs/app-server)：运行状态和消息生命周期。

本地验证命令：

```powershell
.\scripts\build.ps1
.\scripts\test-status-bridge.ps1
.\scripts\test-live-status.ps1
```
