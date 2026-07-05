【中文/双语字幕补丁】

你现在播放器能跑起来但没有中文，一般是因为 Argos 的“英->中”语言包没装好。

最傻瓜的两步：
1) 安装语言包：
   - 把下载到的 *.argosmodel 文件放进： english_tool/models/argosmodel/
   - 右键 install_zh_model.command -> 打开

2) 把已有英文字幕批量翻译成中文/双语：
   - 右键 translate_only.command -> 打开
   - 会从 vtt/*.en.vtt 生成 vtt/*.zh.vtt 和 vtt/*.bi.vtt，并自动重建 lessons.js

语言包从哪里下载（任选其一）：
- Argos Open Tech 的 Package Index 页面里找到 English -> Chinese 并下载 .argosmodel
- 或从 GitHub 的 argospm-index/index.json 里找到对应下载链接

提示：
- 若你在公司网络/有代理，建议切到手机热点下载语言包，最省事。
