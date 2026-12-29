# 影子阅读开发交接

基线为 `master` 的 `17c79fe`。目标是让学生反复跟随原音练习，能听清句首句尾、逐步减少提示，并在中断后准确续练。

**建议下一位 agent 先完成一次真实教材闭环。** 用获准使用的短英语 MP3 在电脑生成字幕和逐词时间轴，导入 Android 测试版，核对逐句复读、逐词高亮和断点续练。记录样本时长、模型、耗时、问题和复测结果。仓库未跟踪 MP3 样本。缺少样本时先补脚本离线测试，并说明真实识别仍未验证。移动端 Whisper 已明确延期。

## 当前可复用的成果

| 范围 | 已实现 | 入口 |
| --- | --- | --- |
| 基础训练 | 按遍次播放、速度和提示设置、加练、暂停续练、录音对比、自评、学生记录与导出恢复 | [训练说明](shadowing.md)、[播放控制](../lib/features/shadow/training.dart)、[学习记录](../lib/features/shadow/journal.dart) |
| 进阶训练 | 逐词时间轴、意群再整句、校准、渐进脱稿、反馈调速、训练预览 | [方案和时间片](../lib/features/shadow/plan.dart)、[意群](../lib/features/shadow/groups.dart)、[校准](../lib/features/shadow/calibration.dart) |
| 跨教材训练 | 统一难句本、按第 1/3/7/14 天复习、每日任务、不同任务独立续练 | [复习](../lib/features/shadow/revision.dart)、[今日任务](../lib/features/shadow/today.dart)、[训练队列](../lib/features/shadow/study.dart) |
| Android | 已修正目录查询的 MIME 列和两个插件的编译 SDK。原包名通用 APK 与独立 ARM64 测试包均构建成功 | [原生入口](../android/app/src/main/kotlin/com/srtplayer/srt_player/MainActivity.kt)、[Gradle](../android/build.gradle.kts) |

上次第三阶段记录为 78 项 Flutter 测试通过，含跨课切换与进度保存。Android 修复后已验证打包，测试版在 Android 13 真机冷启动并进入前台。以上是历史结果，本次交接未重跑测试。模拟播放器无法验证实际听感或设备延迟。

## 任务一　电脑端 Whisper 与手机导入联调

[现有脚本](../tools/whisper_to_srt.py) 使用 faster-whisper，CPU INT8、VAD、逐词时间戳。默认英语和 `large-v3`。之前只用模拟识别结果验证过输出。本机上次检查时 Python 3.13 环境未安装 faster-whisper。

1. 在仓库根目录执行以下命令。复用已有虚拟环境，缺少时再创建。首次加载模型需要联网下载。示例用 `small` 快速验证。**使用空目录中的音频副本，脚本会直接覆盖同名 SRT 和 JSON。**

   ```bash
   python3 -m venv ~/Develope/whisper
   source ~/Develope/whisper/bin/activate
   python -m pip install faster-whisper
   python tools/whisper_to_srt.py "/path/to/Lesson01.mp3" en small
   ```

2. 检查同目录的 `Lesson01.srt` 和 `Lesson01.words.json`。字幕应非空、起止有效、无串句。JSON 顶层为 `words`，每项包含 `word`、`start`、`end`，时间为相对整段音频的秒数。按毫秒取整后仍须满足起点非负、终点大于起点、同数组内不重叠。抽查重复词、缩写、停顿、首尾词、文字与字幕匹配情况。脚本目前不生成 `phrases`，App 可自动分组。详见[格式](shadowing.md#可选时间轴)和 `Cue.parse`。
3. Android [单次导入](../lib/features/files/data/file_import_service.dart)时同时选择三个文件。再用不同课名验证[批量导入](../lib/features/batch/data/batch_import_service.dart)，避免触发全局同名跳过。已导入的课程可从方案页「导入时间轴」补充 JSON。核对真实逐词高亮和意群练习，重启后应可复用。另测缺失和损坏的 JSON，确认仍能用 SRT 练习，损坏时应提示。
4. 补自动化回归。用模拟片段覆盖空识别、零时长、词跨句界、重叠、Unicode 和毫秒取整，并用 App 解析生成结果。若真实识别偏差明显，区分模型识别、脚本裁剪、字幕匹配与播放器延迟，再改对应环节。

## 任务二　真机和数据安全验收

- [ ] 按[跟读验收清单](shadowing.md#验收)测耳机与外放、不同倍速、加练、跳句、来电和锁屏。分别在准备、播放、收尾时退出，确认恢复的句子、遍次和剩余时间正确。
- [ ] 验证拒绝麦克风权限仍能跟读，允许后可录制、重录、合听和导出。离开对比页检查临时录音清理。
- [ ] 两名学生、两份教材交替练习。检查每日任务自动切课、已完成句移出后的续练、复习到期、难句本和各学生记录隔离。只在可丢弃的测试数据上验证删除和备份恢复。
- [ ] 补 Android 11/12 及其他版本的目录授权、取消、清缓存后重启测试。iOS 上次受模拟器目标和开发签名配置阻塞，先复查当前环境，再测构建、本地文件、云盘导入及上述训练流程。
- [ ] **发布或升级数据库前处理数据丢失风险。** [数据库](../lib/core/storage/database.dart) 当前为 v5，`onUpgrade` 会删表重建。先确认支持的旧版本，使用测试库验证迁移后教材、句子 ID、学生进度和关联记录一致。不要在用户设备上试验清库升级。

## 教科书原文与录音对齐方案（仅设计，未实施或实测）

建议首版在电脑端复用 [faster-whisper 脚本](../tools/whisper_to_srt.py)，以教材确定文字和句界，以识别结果提供时间。先支持一课一个 MP3 和同名 UTF-8 TXT，每行一条要练习的原句。页码、角色名、练习说明等未朗读内容在准备 TXT 时剔除。保留原始行号供复核。首版不做 PDF 识别或自动断句。

1. **保留原文，另建匹配文本。** 保存每个词在原句中的字符范围。仅在匹配时统一大小写、引号、标点和空白，对数字和缩写允许多种读法。比如原文 `I’m 12.` 匹配到 `I am twelve`，导出时把前两个识别词的起止合并给 `I’m`，第三个词的时间给 `12`，字幕原样保留。读法有歧义时交给复核。
2. **先定位段落，再逐词对齐。** 将识别词按整课时间排序，用两边都只出现一次且顺序一致的连续词组定位，忽略 Whisper 自带句界。在相邻定位点之间用动态规划按顺序匹配，允许插入、删除、替换及上述词组映射。额外旁白单独标记，避免错配到课文。重复句结合前后文定位，多个位置同样合理时列出候选时间，禁止默认取第一次。
3. **分开判断句界和词级可靠性。** 首尾词可信、句内匹配充分时，以首词开始和末词结束确定句界，少量留白只占用相邻静音。只有全部正文词可按原文顺序定位时才输出该句的词时间。句界可靠但个别词不确定时保留 SRT，整句省略词时间，并注明 [App 可能估算词时长](../lib/features/shadow/groups.dart)。首尾缺词、整句漏读、重复朗读无法定位或句间冲突时暂停正式导出，避免后续句子错位。
4. **人工复核后导出。** 本地复核表列出行号、原句、识别片段、候选起止、未匹配词和原因。用户试听对应区间，可修正边界、选择朗读遍次或确认跳过未朗读行。固定已确认的边界，只重算受影响区间。新目录输出同名 SRT 和可选的 `.words.json`，无可靠词时只输出 SRT。保留已有文件，已导入课程仅在原句和句界一致时补词时间轴。

**后续验收建议。** 准备带人工标注的普通对话、重复跟读、含旁白和漏句的样本。对照原文逐行检查文字与顺序，按毫秒检查时间非负、正时长、不重叠、词在句内。用 [SrtParser](../lib/core/parser/srt_parser.dart)、[Cue.parse](../lib/features/shadow/plan.dart) 和 Groups 检查输出，完整词轴的句子应满足 `estimated == false`。记录首尾误差、错配句数、需复核比例和复核耗时，试听是否截词或串句。若文字匹配正确却频繁出现边界偏移，再评估对局部音频做强制对齐。

## 后续候选项与边界

- **电脑端工具改进，尚未排期。** 教材对齐见上节。批量处理可复用模型，默认保护已有文件，单课失败不影响其他课。智能断句、按学生水平拆长句、输出 `phrases` 和图形界面是后续建议，尚未确定实施。
- **手机端离线 Whisper，暂缓。** 见 [FR-012 设计和验收](offline-whisper.md)。获安排后先测双端离线推理、耗时、内存和发热，再决定引擎与接入方式。已有三文件应直接训练，重新生成不得静默覆盖人工校准或学习记录。自动发音评分不在首版范围。
- **其他历史需求。** [复核记录](issue-review.md)列有系统分享接收、离线文件重新关联、真实词典和后台媒体控制。已有前台耳机控制及[后台服务代码](../lib/features/background/data/background_service.dart)，尚需核验应用接入和锁屏、蓝牙行为。按实际需求另行安排。

## 构建、安装和提交

在仓库根目录执行。本机 Android 环境已安装于 `~/Develope/`，环境脚本仅存在于本机。其他机器使用各自的工具链。缺少 Flutter 依赖时先执行 `flutter pub get`。

```bash
source ~/Develope/srt-android-env.sh
flutter analyze --no-pub
flutter test --no-pub test/shadow
flutter test --no-pub
flutter build apk --release --no-pub
adb devices -l
```

- 原包名为 `com.srtplayer.srt_player`。当前 release 构建使用调试签名，与手机旧版签名不同。**保留旧版，勿卸载或清除数据。** 此次安装的是「逐句复读测试版」`com.srtplayer.srt_player.preview`，两个版本数据独立。
- 现有本地产物在 `build/app/outputs/flutter-apk/` 下，通用包是 `app-release.apk`，测试包是 `SRTPlayer-preview-arm64.apk`。普通构建只更新通用包。测试版由独立副本生成，仓库没有 preview flavor。重建时从最新源码复制，在副本中只改 applicationId、应用名和清单里的完整 Activity 名 `com.srtplayer.srt_player.MainActivity`，保留 namespace，构建时加 `--target-platform android-arm64`。安装前核对设备、包名与签名。
- 继续按问题分次本地提交，不 push。先查 `git status --short`，勿将其他人的改动、音频、模型或签名材料纳入提交。完成一项后在本文更新验证环境、结果和剩余阻塞。
