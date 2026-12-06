# 本地音乐

一个用 Flutter 写的本地音乐播放器（Android）。

只播放手机本地存储里的音乐文件：不联网、没有账号、没有广告。

## v2.0：三套 Juice 主题

v2.0 的界面按 [Juice](https://tryjuice.ai)（Juice-1 设计模型）生成的三套设计稿一比一重做，三套主题可在设置里随时切换：

| 主题 · Vibe（默认） | 主题 · Window | 主题 · Night Drive |
| --- | --- | --- |
| ![Vibe 主题预览](previews/vibe.png) | ![Window 主题预览](previews/window.png) | ![Night Drive 主题预览](previews/nightdrive.png) |
| 深炭底 + 红色强调，波形胶囊进度条，标题旁红色均衡器 | 纯黑、全直角，白色方块播放键，2px 细进度线 | 深黑底 + 紫色强调，大号紫色播放圆，胶囊工具按钮 |

- **Vibe**：深灰胶囊里的 27 柱波形进度条（已播变白）、红色迷你均衡器、Arimo + Roboto Mono 字体
- **Window**：全局零圆角的黑白编辑风；主页选歌列表滑动时有机械刻度音效（可在设置里关）
- **Night Drive**：紫色进度条与播放键、歌曲格式徽章（FLAC / MP3…）、卡片式队列

每个主题都包含：播放页、选歌主页、底部上滑的**歌词抽屉**与**队列抽屉**，以及与原稿一致的动效（暂停时封面缩放、切歌淡入、抽屉上滑等）。

## 功能

- 通过系统 MediaStore 读取本地歌曲列表，显示封面、歌名、歌手和时长
- 播放 / 暂停、进度条拖动、上一首 / 下一首、随机与循环（关闭 / 全部 / 单曲）
- 后台播放，支持通知栏与锁屏控制
- 歌词：读取歌曲文件内嵌歌词（ID3 / Vorbis），带时间轴的歌词会高亮当前行
- 队列：点任意一首即切歌播放
- 迷你播放条（通栏 / 悬浮两种形态）+ 全屏播放页，点迷你条展开为播放页
- 设置：主题切换、列表分隔线、圆角风格、迷你条形态、动效开关、音效开关

## 构建

需要 Flutter（stable）和 JDK 17：

```bash
flutter pub get
flutter build apk --release
```

生成的 APK 位于 `build/app/outputs/flutter-apk/app-release.apk`。

本仓库的 GitHub Actions 工作流会在推送到 `main` 分支或手动触发时自动构建 APK，并把产物上传为名为 `local-music-apk` 的 artifact。

> 说明：仓库里没有包含应用图标等二进制资源和 Gradle Wrapper 的 jar 包；在本地或 CI 首次构建前，运行一次 `flutter create --platforms=android .` 即可自动补齐这些由模板生成的文件（不会覆盖已有源码）。

## 许可

MIT License。这是一个个人开源项目，欢迎参考和修改。
