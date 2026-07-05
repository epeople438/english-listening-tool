一键清空/换资料脚本（v1）

这个包里只有一个脚本：reset_library.command

用途
- 当你想把整套学习资料从一个资料源换成另一个资料源时：
  1) 双击 reset_library.command
  2) 旧资料会被“移动”到 _backup_library_时间戳/（不会直接删除，避免误操作）
  3) mp3/pdf/vtt/logs 会重新变成空文件夹
  4) 然后你放入新的 mp3/pdf，再双击 run.command 生成字幕与索引
  5) 最后双击 build_share_pack.command 生成 share_pack 给朋友
  6) 如需 mac App，再双击 build_mac_app.command 生成 dist/EnglishListeningTool.app

不会影响的部分
- models/（Whisper 模型）
- tools/（脚本工具）

安装方式（放到哪里）
- 把 reset_library.command 放到 english_tool 文件夹的“第一层”（和 run.command 同一层）

如果 mac 弹“没有权限/无法执行”
- 打开终端，进入 english_tool：
    cd /path/to/english_tool
    xattr -dr com.apple.quarantine .
    chmod +x reset_library.command
- 然后再双击 reset_library.command
