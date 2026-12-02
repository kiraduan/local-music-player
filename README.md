# 本地音乐

一个用 Flutter + Material 3 写的本地音乐播放器（Android）。

只播放手机本地存储里的音乐文件：不联网、没有账号、没有广告。界面是 Material 3 风格，跟随系统的浅色/深色模式。

## 功能

- 通过系统 MediaStore 读取本地歌曲列表，显示封面、歌名、歌手和时长
- 播放 / 暂停、进度条拖动、上一首 / 下一首
- 随机播放与循环模式（关闭 / 全部循环 / 单曲循环）
- 后台播放，支持通知栏与锁屏控制
- 底部迷你播放条 + 全屏播放页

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
