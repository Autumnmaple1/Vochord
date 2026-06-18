# Vochord

Vochord 是一个 Android-only 的本地多轨人声创作工具。它的核心目标是：让一个人也能通过逐轨录制，完成主唱、和声、伴唱等多声部叠加，最终生成一首完整的合唱作品。

它面向阿卡贝拉、个人和声创作、简单伴奏参考和移动端快速混音场景，目标是在手机上完成：

```text
创建项目 → 导入/录音 → 叠录监听 → 调整延迟与响度 → 预览 → 导出分享
```

项目当前处于个人 MVP / 原型阶段，所有音频处理都在本地完成，不依赖账号、云端或网络服务。

本项目主要依赖AI编程辅助生成，主要用于解决开发者日常的需求，并且熟悉flutter等安卓应用的开发模式而生，目前此项目有完美的替代品，可以搜索随身乐队，体验更为专业的录制功能，本项目仅为个人学习和练习使用，暂不建议安装使用，且不会进行任何维护和二次开发

## 界面预览

<p>
  <img src="docs/screenshots/home.jpg" width="260" alt="Vochord 首页" />
  <img src="docs/screenshots/project.jpg" width="260" alt="Vochord 项目编辑页" />
  <img src="docs/screenshots/export.jpg" width="260" alt="Vochord 导出页" />
</p>

## 功能

- 项目管理：创建、打开、重命名、删除项目，首页显示最近项目和项目预览波形。
- 单人多声部创作：一个人可以分多次录制主旋律、和声、低声部、伴唱等声部。
- 多轨录音：通过 Android 原生 `AudioRecord` 逐轨录制为项目规范 WAV。
- 叠录监听：录音时可同步播放已有音轨或节拍器作为参考。
- 音频导入：支持常见音频格式导入，统一转换为项目内部 WAV。
- 统一音频规格：项目内部使用 `44100 Hz / mono / 16-bit PCM WAV`。
- 多轨混音：支持静音、独奏、音量、延迟偏移，并做峰值保护。
- 音轨编辑：音轨卡片支持真实波形显示、左滑删除、展开调整延迟和响度。
- 延迟校准：提供按键式延迟校准和验证流程，也支持手动微调。
- 节拍器：支持开关、BPM、点拍设定和 `2/4`、`3/4`、`4/4`、`6/8` 拍号。
- 导出分享：导出最终 WAV，可自定义导出文件名并调用系统分享。

## 当前进展

已完成的主要模块：

- Flutter UI：项目首页、项目编辑页、延迟校准页、导出页。
- Android 原生能力：录音、参考音轨播放、延迟校准播放、音频解码导入。
- Dart 音频管线：WAV 读写、重采样、裁剪、移位、响度、混音、导出。
- 项目持久化：项目元数据、音轨文件、导出文件都保存在本地公共目录。
- 品牌整理：应用名、包名、图标和可见文案已切换到 Vochord。

仍建议重点验证：

- 多种设备上的录音延迟和校准值稳定性。
- 大文件导入时的性能与内存表现。
- 叠录监听、节拍器和已有音轨同时播放时的同步感。
- 导出后的 WAV 在不同播放器中的兼容性。

## 技术方案

Vochord 采用 Flutter + Android Kotlin 混合实现。

| 模块 | 实现 |
|---|---|
| UI | Flutter |
| 录音 | Android `AudioRecord` |
| 播放参考/校准 | Android `AudioTrack` |
| 压缩音频导入 | Android `MediaExtractor` + `MediaCodec` |
| WAV 与混音 | Dart PCM 处理 |
| 本地存储 | 外部公共存储 `Music/Vochord/` |
| 分享 | `share_plus` |
| 文件选择 | `file_selector` |

Android 包名：

```text
com.vochord.vochord
```

原生通信通道：

```text
vochord/native
```

项目目录结构：

```text
Music/Vochord/<项目名>/
├─ project.json
├─ tracks/
└─ exports/
```

## 开发方式

环境要求：

- Flutter SDK，Dart SDK 满足 `^3.12.2`
- Android Studio / Android SDK
- Android 8.0+ 真机或模拟器，推荐真机验证录音与延迟

安装依赖：

```powershell
flutter pub get
```

生成本地化代码：

```powershell
flutter gen-l10n
```

静态检查：

```powershell
flutter analyze
```

构建 Debug APK：

```powershell
flutter build apk --debug
```

运行到设备：

```powershell
flutter run
```

## 权限说明

应用需要：

- 麦克风权限：用于录音。
- 外部存储访问：用于在 `Music/Vochord/` 下创建用户可见的项目文件夹。

当前版本面向个人安装和原型验证，使用 `MANAGE_EXTERNAL_STORAGE` 简化本地文件管理；这不适合作为 Play Store 发布方案。

## 代码结构

```text
lib/
├─ audio/                 音频格式、WAV 读写、PCM 处理
├─ models/                Project / Track 数据模型
├─ services/              存储、混音、原生桥接
├─ ui/home/               首页与项目列表
├─ ui/project/            项目页、延迟校准、导出页
├─ ui/theme/              主题与通用组件
└─ l10n/                  本地化资源

android/app/src/main/kotlin/com/vochord/vochord/
├─ MainActivity.kt        录音、播放、MethodChannel
└─ AudioImporter.kt       原生音频解码与 WAV 转换
```

## 验证建议

基础流程：

1. 新建项目。
2. 导入一条音频或录制第一条音轨。
3. 开启节拍器或参考音轨后继续录音。
4. 展开音轨卡片，调整延迟和响度。
5. 预览混音。
6. 导出 WAV，并修改导出文件名后重新导出。
7. 分享导出的 WAV。

建议覆盖的音频格式：

- PCM WAV
- 非 44100 Hz WAV
- stereo WAV
- MP3
- M4A / AAC
- FLAC
- OGG

建议覆盖的交互：

- 音轨左滑删除。
- 音轨展开卡片调整延迟和响度。
- 延迟校准测量与验证。
- 节拍器开关、BPM、点拍和拍号切换。

## 状态

Vochord 当前是可运行的本地 MVP。核心录音、导入、叠录、混音、导出链路已经具备，已经能够支撑“一个人逐轨录制并生成合唱作品”的基本流程。后续重点是更多真机验证、性能打磨和交互细节收敛。
