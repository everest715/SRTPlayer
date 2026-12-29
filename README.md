# 逐句复读播放器 (Sentence Repeater)

面向学生的影子跟读播放器。导入同名 MP3 和 SRT，打开教材，在句子列表右上角点「跟读」，选择「标准跟读」并点「开始跟读」。每句先听一遍 0.8 倍速示范，再随原音以 0.8、0.9、1.0 倍速各读一遍。

[影子跟读使用指南、时间轴格式与验收清单](docs/shadowing.md)

- 支持六种方案，逐遍设置速度、字幕提示和练习方式，可练单句、选段、意群或整篇。
- 可随时加练、标记难句、继续上次训练，按学生查看学习记录和家长报告。
- Android 和 iOS 可主动录音并对比原音。普通训练无须麦克风权限。

## 功能特性

- **逐句播放** — 点击句子卡片即从该句起始播放，播完自动停止或连续下一句
- **单句复读（A-B Loop）** — 双击句子卡片或点击复读按钮，当前句循环播放
- **连续播放开关** — 控制播完一句后是否自动播放下一句（默认开启）
- **变速播放** — 0.5x ~ 2.0x 变速，保持音调不变，设置自动记忆
- **上下句跳转** — 快速切换至前一句或后一句
- **播放进度记忆** — 重新打开时自动定位上次句子，按播放后从保存的位置继续
- **完成状态跟踪** — 已播放过的句子灰显，全部完成的音频显示绿色勾图标
- **单个导入** — 可同时选择一个 MP3 和同名 SRT，单选 MP3 后可补选字幕。桌面端也会查找同目录同名字幕
- **批量导入** — 选择文件夹，自动扫描其中所有 MP3+SRT 配对
- **同名跳过** — 导入时若已存在同名音频，自动跳过并提示
- **文件夹管理** — 新建/删除文件夹，拖拽音频归类；批量导入自动以目录名建文件夹，同名则复用
- **删除管理** — 左滑删除音频文件，关联数据级联清理

- **听写** — 长按句子选择「听写本句」，提交后查看字符差异，重试保留原文

新导入的音频会复制到应用私有目录，字幕写入数据库。删除记录会清理该副本，保留原始文件。旧记录仍引用原路径。批量导入期间需要额外临时空间。

[复核记录及验证范围](docs/issue-review.md)

## 技术栈

| 类别 | 技术 |
|------|------|
| 框架 | Flutter 3.44.0 |
| 状态管理 | Riverpod (AsyncNotifier) |
| 音频引擎 | just_audio + audio_service |
| 数据库 | sqflite |
| 路由 | go_router |
| 文件选择 | file_picker |
| 目录选择 | Android SAF / iOS UIDocumentPicker |
| 提示 | fluttertoast |

## 项目结构

```
lib/
├── main.dart
├── app.dart
├── core/
│   ├── audio/          # 音频播放服务
│   ├── parser/         # SRT 解析器
│   ├── router/         # 路由配置
│   ├── storage/        # 数据库 & Repository
│   └── theme/          # 主题配置
├── features/
│   ├── batch/          # 批量导入
│   ├── dictation/      # 听写模式
│   ├── favorites/      # 收藏 & 标记
│   ├── files/          # 文件管理 & 单个导入
│   ├── folders/        # 文件夹管理
│   ├── shadow/        # 影子跟读、录音对比、学习记录与报告
│   └── player/         # 播放器（状态、控制栏、句子卡片）
├── models/             # 数据模型
└── providers/          # Riverpod providers
```

## 构建

### 环境要求

- Flutter SDK ≥ 3.12.0
- JDK 17
- Android SDK（compileSdk 36）

### 构建 APK

```bash
flutter build apk --release
```

输出路径：`build/app/outputs/flutter-apk/app-release.apk`

### 安装到设备

```bash
adb install -r build/app/outputs/flutter-apk/app-release.apk
```
