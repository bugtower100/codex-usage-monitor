# 第三方字体 / Third-party font

默认预设的顶部短标题与项目名称使用 **霞鹜文楷轻便版 Medium / LXGW WenKai Lite Medium**，版本 **1.530**。正文和 Token 数字继续使用用户设置的界面字体。

- 官方项目：[lxgw/LxgwWenKai-Lite](https://github.com/lxgw/LxgwWenKai-Lite)
- 固定版本字体：[LXGWWenKaiLite-Medium.ttf](https://github.com/lxgw/LxgwWenKai-Lite/releases/download/v1.530/LXGWWenKaiLite-Medium.ttf)
- 授权：SIL Open Font License 1.1，完整文本随包放在 `resources/fonts/OFL-LXGW-WenKai-Lite.txt`。
- 字体与许可版本、来源和 SHA-256 记录在 `assets/fonts/wenkai-manifest.json`；构建包也附有该清单。

字体文件未经修改。构建脚本验证固定 SHA-256 后再打包，不从运行中的监视器下载字体。应用通过进程内的单个字体集合加载所选字形，不向系统安装字体。请保留解压包中的 `resources/fonts` 目录。

The default preset uses the unmodified **LXGW WenKai Lite Medium 1.530** face for short headings and project names. Body text and Token values continue using the configured UI font. The build downloads the pinned official asset, verifies its SHA-256, and includes the complete SIL OFL 1.1 license. Runtime loading is private to this process and does not install the font into Windows. Keep the `resources/fonts` directory beside the executable.
