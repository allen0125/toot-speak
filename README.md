# Toot Speak

[![Toot Speak 演示视频](https://img.youtube.com/vi/3_p1-zkQYRc/maxresdefault.jpg)](https://www.youtube.com/watch?v=3_p1-zkQYRc)

*▲ 点击封面观看完整演示视频*

一款用自己的英语听力材料做「精听精学」的 iOS 应用。导入音频（可带 LRC / 文本字幕），在手机上按五个阶段把一篇材料练透：盲听 → 听写 → 精析 → 背诵 → 转述。

An iOS app for deep English listening practice on material you bring yourself: import audio (with or without a transcript), let the phone re-time every sentence on device, have your own AI provider write study notes, and work through a five-stage loop — blind listening, dictation, close reading, recitation and retelling.

应用不内置任何课程内容。你导入的音频和文本需要你有权使用。

## 界面预览

<p>
  <a href="docs/screenshots/iphone-immersion.webp"><img src="docs/screenshots/iphone-immersion.webp" width="31%" alt="iPhone 盲听界面，收起字幕，带着引导问题听完整段英语"></a>
  <a href="docs/screenshots/iphone-dictation.webp"><img src="docs/screenshots/iphone-dictation.webp" width="31%" alt="iPhone 逐句听写界面，循环播放当前句并核对输入的英文"></a>
  <a href="docs/screenshots/iphone-analysis.webp"><img src="docs/screenshots/iphone-analysis.webp" width="31%" alt="iPhone 词句精析界面，显示第一句英文的翻译、结构和朗读提示"></a>
</p>

<details>
<summary>查看 iPad 的词句精析画面</summary>
<p><a href="docs/screenshots/ipad-analysis.webp"><img src="docs/screenshots/ipad-analysis.webp" width="600" alt="iPad 词句精析界面同时展示五句课文和六个核心词搭"></a></p>
</details>

## 试一堂示例课

在 iPhone 或 iPad 上跟随《A Rainy Morning》听一个雨天等车的小故事。课程包约 600 KiB，包含 19 秒英文朗读、五句带时间轴的字幕、中文精析和六个词搭。[下载原创示例课](https://raw.githubusercontent.com/allen0125/toot-speak/main/examples/TootSpeak-Sample.tootpack)

1. 安装 Toot Speak 后，将上面的课程包存到「文件」。
2. 打开「精修」，点右上角的加号，再点「导入课程包（.tootpack）」，选中刚下载的文件。
3. 在「街角英语」中打开 *A Rainy Morning*。先不看字幕，听听两个人为什么错过了车。切到「逐句听写」，输入第一句，点「核对批改」，再到「词句精析」对照原文。示例课已附带笔记，五个阶段都可以直接体验。

[示例课与音频来源](examples/README.md)

## 功能

- **五阶学习**
  1. 盲听：隐藏字幕完整听，带着引导问题抓主线，自评理解程度。
  2. 听写：单句播放 / 循环 / 连播，逐词比对，标出漏听的弱读与连读。
  3. 精析：逐句译文、句子结构、用法要点、英式朗读提示和核心词搭；轻触单词离线查词（音标、释义、词形），可加入生词本。
  4. 背诵：四档遮罩提词，按原速节拍推进，本地录音与原音对比。
  5. 转述：按复述线索用自己的话复述，检测是否照抄原句。
- **导入**：选一个文件夹，其中每个装有音频的文件夹成为一个合集（例如「第二册」「第三册」）；音频与同名或同编号的 LRC / TXT 自动配对，也支持 `mp3/` + `lrc/` 分开存放、一课一个文件夹等常见目录结构。课名和合集名导入前可改。
- **本机对齐**：用系统离线语音识别逐句重新校准时间轴，修正 LRC 的时间偏差；没有字幕的音频会自动生成文本。音频不会离开设备。
- **AI 解析（自带服务）**：Claude、OpenAI、Gemini、Grok、DeepSeek、Kimi、GLM / Z.ai、通义千问、豆包 / BytePlus、OpenRouter、硅基流动、Ollama / LM Studio，或任何 OpenAI / Anthropic 兼容的自定义地址；有中国大陆与海外两套平台的服务商可切换区域。只发送课文文本，API Key 存在系统钥匙串。
- **课程包（`.tootpack`）**：把一个合集连同时间轴、精析笔记和音频导出成一个文件，用隔空投送或「文件」分享，在另一台设备上直接导入。
- **学习记录**：每日专注时长、连续天数、16 周热力图和生词本。
- **中英文界面**：界面语言跟随系统，简体中文系统显示中文，其他语言显示英文。
- **iCloud 同步**：课程库（含音频与解析笔记）、学习进度、每日记录、生词本和外观设置通过你的 iCloud 私有数据库在 iPhone 和 iPad 之间同步；多台设备的学习时长会合并统计。可在设置中关闭。
- **iCloud 链接分享**：长按合集选择「通过 iCloud 链接分享」，把链接发给别人；对方点开链接就能在 Toot Speak 里导入这个合集，不用经过第三方网盘；在微信等 App 里点开没反应时，也可以在「导入课程」里粘贴链接导入。课程留在你的 iCloud 中，对方需要登录 iCloud，导入后会自动退出分享（CloudKit 每个分享同时最多约 100 人）。也可以随时重置链接或停止分享。

## 构建

需要 Xcode 26（iOS 26 SDK）和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```bash
brew install xcodegen
xcodegen generate
open TootSpeak.xcodeproj
```

模拟器可以直接运行。要装到真机，把 `Config/Local.xcconfig.example` 复制为 `Config/Local.xcconfig`（已被 git 忽略），填入你的 Team ID，必要时换一个自己的 Bundle ID。

iCloud 同步默认不编进构建：未签名的构建（CI 产出的 IPA、侧载、模拟器）没有 iCloud 权限，App 会隐藏这项设置。要启用，需要付费开发者账号：在 App ID 上开启 iCloud（CloudKit）和 Push Notifications，然后在 `Local.xcconfig` 中加入 `TOOTSPEAK_ICLOUD = YES`（容器默认为 `iCloud.<Bundle ID>`，可用 `TOOTSPEAK_CLOUD_CONTAINER` 改）。上架前要在 CloudKit Console 把开发环境的 schema 部署到生产环境。

注意：iOS 模拟器里没有语音识别模型，导入时会保留 LRC 原有时间；对齐需要在真机上运行。

## 课程包格式

`.tootpack` 是一个未压缩的 tar（ustar）归档：

```
manifest.json                   {"format": "tootspeak-coursepack", "version": 1, "collection": {...}, "lessons": [...]}
lessons/<lessonID>/lesson.json  一课的全部数据（与应用内存储的 Lesson 结构相同）
lessons/<lessonID>/audio.<ext>  音频
```

导入时保留课程 ID：再次导入同一个课程包会就地更新这些课，学习进度不丢。实现见 `TootSpeak/Services/Import/CoursePack.swift`。

## 目录

```
TootSpeak/
  Models/            课程、句子、笔记、学习进度等数据结构
  Services/          课程库、音频引擎、学习记录
  Services/Import/   文件夹扫描与配对、字幕解析、本机对齐、课程包
  Services/AI/       服务商配置、HTTP 客户端、解析提示词
  Services/Sync/     iCloud 同步（CKSyncEngine）
  Views/             首页、导入、AI 设置、五阶工作台
scripts/             离线词典与应用图标的生成脚本
Config/              构建配置（签名放在本地的 Local.xcconfig）
```

## 许可

本项目以 [MIT 许可证](LICENSE) 发布，允许商业使用、修改和再分发，只需保留版权与许可声明。

离线词典 `TootSpeak/Resources/Lexicon/lexicon.json` 由 [ECDICT](https://github.com/skywind3000/ECDICT) 生成，ECDICT 同样采用 MIT 许可证，原始声明见 [`scripts/licenses/ECDICT-LICENSE.txt`](scripts/licenses/ECDICT-LICENSE.txt)（词典文件内也附带了该声明）。
