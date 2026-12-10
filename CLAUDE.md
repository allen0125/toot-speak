# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) and AI coding agents when working with code in this repository.

## Project Overview

**Toot Speak (`com.allen0125.nceflow`)** is a native SwiftUI iOS application (targeting iOS 26.0+, Swift 6) for deep English acquisition on **material the learner imports**: an audio file plus an optional LRC / plain-text transcript. Nothing course-specific is bundled: learners import their own material, or `.tootpack` course packs.

- **Alignment is on device**: `AudioAligner` re-times every line against the audio with Apple's speech recognition (SpeechTranscriber, falling back to the system dictation model), so wrong LRC timestamps are fixed and audio-only imports get a transcript. Audio never leaves the device.
- **Study notes come from the learner's own AI provider** (Claude, OpenAI, Gemini, Grok, DeepSeek, Kimi, GLM, Qwen, Doubao, OpenRouter, SiliconFlow, Ollama/LM Studio, or any custom OpenAI- / Anthropic-compatible base URL). Only lesson text is sent.
- **Or from an on-device model** (the default for new installs): Qwen3.5 4B (MLX 4-bit, devices with 8 GB of memory) runs in the app with `mlx-swift-lm`. The learner downloads the weights from Hugging Face or ModelScope; they are never bundled.

Pedagogically, the app implements the **Shang Wenjie 5-Stage Mastery Loop (尚雯婕五阶精修法)**:
1. **Immersion (`盲听`)**: Subtitle-veiled full-track listening guided by the opening question (from the material or written by the AI).
2. **Dictation (`听写`)**: Single-sentence A–B looping with configurable typing pause and word-level connected-speech diffing (`DictationDiffEngine`).
3. **Analysis (`精析`)**: Apple Music Live-Lyrics style flowing literary passage with tap-to-inspect lexical lookup (`UIReferenceLibraryViewController`, `Translation` framework, British RP `AVSpeechSynthesizer`) and liaison/elision cues.
4. **Recitation (`背诵`)**: 4-mode cloze teleprompter with native-WPM karaoke pace sweep and local `AVAudioRecorder` voice comparison.
5. **Retelling (`转述`)**: Active paraphrasing against semantic anchors with verbatim-copy detection.

## Common Commands

### 1. Generate Xcode Project
`TootSpeak.xcodeproj` is generated from `project.yml` via **XcodeGen**. Run this whenever adding/moving files or changing Info.plist/build settings (bundle ID and signing team come from `Config/Shared.xcconfig` + your git-ignored `Config/Local.xcconfig`; simulator builds need no team):
```bash
xcodegen generate
```

### 2. Build & Run on Simulator
Note: If `xcode-select` points to CommandLineTools, invoke `xcodebuild` and `simctl` from `/Applications/Xcode.app/Contents/Developer/usr/bin/` directly:
```bash
# Build for iPhone 17 Pro Simulator (arm64)
/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild \
  -project TootSpeak.xcodeproj \
  -scheme TootSpeak \
  -destination "platform=iOS Simulator,name=iPhone 17 Pro" \
  -configuration Debug \
  -derivedDataPath /tmp/nce-derived-data \
  CODE_SIGNING_ALLOWED=NO build

# Install & launch
/Applications/Xcode.app/Contents/Developer/usr/bin/simctl install booted /tmp/nce-derived-data/Build/Products/Debug-iphonesimulator/TootSpeak.app
/Applications/Xcode.app/Contents/Developer/usr/bin/simctl launch booted com.allen0125.nceflow
```

### 3. Launch Arguments for UI Verification
- `--tab <studio|activity|vault|aesthetics>` — Opens a specific tab or sheet on launch; add `--open-ai-settings` to push the AI settings page.
- `--demo-heatmap` — Enables non-destructive 16-week sample activity data on the Activity heatmap.
- `--open-lesson <lessonID|first>` — Opens `LessonStudioView` directly; `--stage <immersion|dictation|analysis|recitation|retelling>` picks the stage.
- `--show-import` — Opens the import sheet.
- Debug builds only (`DebugLaunchArguments` in `TootSpeakApp.swift`): `--reset-library`; `--ai-provider <id> --ai-base-url <url> --ai-model <m> [--ai-key <k>] [--ai-protocol openai|anthropic]`; `--import <audio path> [<transcript path>]`; `--import-folder <path>` (one collection per book folder); `--show-import --scan-folder <path>` preloads the import sheet; `--import-pack <file>`; `--export-packs <dir>` writes every collection as a `.tootpack` (the simulator can read and write host paths); `--download-model qwen3.5-4b-4bit` selects an on-device model and downloads it.

### 4. Testing alignment and AI without a device or API key
- **Speech recognition does not run in the iOS Simulator** ("Model not available"), so imports there keep LRC timings with `alignment.note` explaining why. Exercise `AudioAligner` on macOS instead by compiling `Services/Import/{AudioAligner,LessonTextParser,LessonHeuristics}.swift` + `Models/LessonModels.swift` with a small `@main` harness (`xcrun --sdk macosx swiftc -parse-as-library -D DEBUG …`); set `TOOTSPEAK_FORCE_DICTATION=1` to force the dictation-model path.
- **AI pipeline**: point the custom provider at a local mock (OpenAI `/v1/chat/completions` + `/v1/models`, Anthropic `/v1/messages`) via the debug `--ai-*` arguments. Keys go to the Keychain, which an unsigned simulator build cannot write: build with `CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=` when a provider needs a key.
- **On-device models**: MLX needs Xcode's Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`). The Simulator can download models (background sessions fail for unsigned builds there, so the store falls back to a foreground session) but cannot run them: `LocalLLMEngine` refuses on the Simulator. Exercise inference on macOS with a SwiftPM harness that depends on `mlx-swift-lm` (MLXLLM, MLXLMCommon, MLXGuidedGeneration) and `swift-transformers` (Tokenizers), and compiles `Services/AI/{AIClient,AIProvider,AnalysisPrompts,LessonAnalyzer}.swift`, `Services/AI/OnDevice/*.swift`, `Models/LessonModels.swift` and `Services/Import/{LessonTextParser,LessonHeuristics}.swift`; build it with `xcodebuild` (SwiftPM alone cannot compile Metal shaders) and run it with `CFFIXED_USER_HOME=<dir>` so models land in `<dir>/Library/Application Support/Models`.

### 5. Rebuild Lexicon or App Icon
```bash
# Offline English-Chinese dictionary for tap-to-lookup (ECDICT, MIT): ~48k common headwords + inflection map, ~4.8 MB
curl -L -o /tmp/ecdict.csv https://raw.githubusercontent.com/skywind3000/ECDICT/master/ecdict.csv
python3 -I scripts/build_lexicon.py --ecdict /tmp/ecdict.csv   # -> TootSpeak/Resources/Lexicon/lexicon.json

# Regenerate 1024x1024 layered frosted glass AppIcon
/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift \
  scripts/generate_icon.swift TootSpeak/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
```

## Architecture & Module Map

State management uses Swift Observation (`@Observable`, `@MainActor`) injected at the root in `TootSpeak/TootSpeakApp.swift`:

- **`TootSpeak/Models/LessonModels.swift`**: `LessonCollection`, `Lesson` (sentences with embedded AI `SentenceNotes`, `collocations`, `AlignmentInfo`, `AnalysisInfo`), `Lexicon`/`WordLookup`, `LearningStage`, `LessonProgress`, `VocabularyItem`, `DailyActivityLog`, and `DictationDiffEngine`.
- **`TootSpeak/Services/LibraryStore.swift`**: The learner's library under Application Support/Library (`collections.json`, `Lessons/<id>/lesson.json` + audio). CRUD for collections/lessons, search, disk usage, and the offline lexicon (decoded in the background; `lookup(_:)` resolves inflections via the `forms` map).
- **`TootSpeak/Services/Import/`**:
  - `LessonTextParser` — LRC (multi-tag lines, GB18030/UTF-16, `[ti:]`, bilingual lines, adverts) and plain text; `clean(_:)` fixes the text glitches met in real LRC files.
  - `AudioAligner` — `SpeechWordTranscriber` (SpeechTranscriber → DictationTranscriber; converts to the model's PCM format and streams buffers when needed), `SilenceDetector` (Accelerate RMS over 10 ms, −35 dBFS), `TextAligner` (LCS between transcript tokens and recognised words, onset/offset refinement), `TranscriptSegmenter` (audio-only imports). Falls back to LRC timings or evenly spread lines and records why in `AlignmentInfo.note`. Same algorithm and results as the Python realigner that fixed the original NCE LRC drift.
  - `LessonHeuristics` — offline fallbacks (liaison hints, grammar notes, preamble lines, retelling anchors, key words, WPM).
  - `ImportPlanner` — turns a picked folder (recursive) or files into groups, one per book folder (`mp3/` + `lrc/` subfolders and folder-per-lesson layouts fold into their book); pairs audio with transcripts by name, loose name, then lesson number; derives titles (drops shared "Lesson 01"/"NCE2-" labels and numbering, falls back to LRC `[ti:]`). Pure logic: test it on macOS with a small harness.
  - `CoursePack` — the `.tootpack` course pack: an uncompressed ustar archive with `manifest.json` (format `tootspeak-coursepack`, version, collection, lesson order) and `lessons/<id>/lesson.json` + `audio.<ext>`, where `lesson.json` is the library's `Lesson` JSON. Streaming `TarWriter` / `TarReader` (ustar + pax paths; only allowed paths are extracted). Lesson IDs are kept, so re-importing updates lessons in place and progress carries over. Packs made outside the app must follow `Lesson`'s JSON shape; bump `CoursePack.currentVersion` for incompatible format changes. The app declares the `com.allen0125.tootspeak.coursepack` type, so packs open from Files / AirDrop (`onOpenURL`).
  - `ImportCoordinator` — copies picked files in off the main thread through `NSFileCoordinator` (iCloud files download first), then queues alignment and AI analysis one job at a time; the queue is saved to `pending-jobs.json` and resumed on launch. Publishes per-lesson `Phase` for the UI (`realign(_:)`, `analyze(_:)`).
- **`TootSpeak/Services/AI/`**:
  - `AIProvider` — provider presets (base URL, or regional `AIEndpoint`s for vendors with separate mainland-China and international platforms — Kimi, GLM, Qwen, Doubao/BytePlus, SiliconFlow — defaulting by device region; default model; wire protocol). Keep URLs as each vendor documents them (DeepSeek has a single host), `AISettingsStore` (per-provider config in UserDefaults, keys in the Keychain), `KeychainStore`.
  - `AIClient` — raw HTTP for OpenAI-compatible Chat Completions (`response_format: json_object`, auto-retried without it if rejected) and Anthropic Messages (`anthropic-version: 2026-10-21`, structured outputs via `output_config.format`, server-side refusal fallbacks on api.anthropic.com for supported models; never send `temperature`). `listModels()`, `ping()`, 429/5xx retry.
  - `OnDevice/` — `LocalModelCatalog` (models pinned by file size + SHA-256 and a Hugging Face commit; ModelScope serves the same files; `minimumMemoryGB` per model, judged by `ProcessInfo.physicalMemory`), `LocalModelStore` (background `URLSession` downloads into Application Support/Models, excluded from backup, resumable, each file hashed before the `.installed` marker is written), `LocalLLMEngine` (actor: one model loaded, unloaded after 90 s idle or on memory warning; JSON is grammar-constrained with `MLXGuidedGeneration`, properties in the schema's `required` order via `SchemaText`; Qwen3.5 thinking is turned off with `enable_thinking: false`), `AppForegroundGate` (iOS forbids GPU work in the background: generation stops when the app resigns active and the request restarts when it returns). The provider is `AIProviderPreset.onDevice` (id `local`, wire `.onDevice`); it needs no consent prompt because nothing leaves the device. To change models, update the catalog with the new files' sizes and hashes.
  - Live progress: `AIClient.onStream` reports each request (the on-device engine streams its tokens; cloud requests only report that they started), `LessonAnalyzer` tags the events by step (`LiveEvent`), `ImportCoordinator.live` keeps a `LiveAnalysis` per running lesson (reply parsed as it streams by `JSONFieldStream`, time-left estimate) and `AnalysisLiveView` shows it at the top of the Analysis stage. The screen stays on during on-device analysis.
  - `AnalysisPrompts` + `LessonAnalyzer` — pass 1 overview (Chinese title, level, preamble ids, guiding question, conservative text fixes ≥ 85 % similar, collocations, retelling anchors), pass 2 per-line notes in chunks of 10 in parallel (split on truncation, one retry for skipped lines, one JSON repair attempt). Output is sanitised (speech-cue labels, collocation categories/ids, counts). On-device runs use tighter schemas (`overviewSchema(lineIDs:)`, `notesSchema(targetIDs:)`: real line ids, category enum, capped lists), one request at a time and the model's smaller `notesChunkSize`.
- **`TootSpeak/Services/AudioEngine.swift`**:
  - Plays the lesson's file from the library (`prepareLesson(_:audioURL:subtitle:autoPlay:)`); `refresh(_:)` picks up re-aligned timings while a lesson is open.
  - `20Hz` periodic time observer driving sentence synchronization.
  - Sentence-scoped playback for Dictation / Analysis / Recitation: a shared `focusedSentenceID` ("current sentence", carried across stages) plus `SentencePlayMode` — `.single` (stop at sentence end), `.loop` (repeat after `loopPauseSeconds`; `deferLoopReplay()` holds the repeat while the learner types), `.continuous` (keep playing, focus follows narration). `LessonStudioView.go(to:)` calls `configure(sentenceScoped:mode:)` on every stage switch so nothing leaks between stages; the floating capsule becomes ⏮ sentence / ▶︎ / ⏭ sentence + mode toggle in those stages. Views highlight `focusedSentenceID`, not playback time.
  - `VoiceShadowRecorder`: `AVAudioRecorder` + live metering for Stage 4 recitation self-check.
- **`TootSpeak/Services/StudyActivityStore.swift`**: `UserDefaults` JSON persistence for per-lesson progress, `yyyy-MM-dd` daily study logs (powering streaks & the 16-week heatmap), saved vocabulary vault, and glass appearance settings. Its keys keep the legacy `nceflow.` prefix (as does the default bundle ID `com.allen0125.nceflow`) from before the project was renamed to TootSpeak: renaming them would drop learners' saved progress. Daily logs are per device (`ownDailyLogs` + other devices' logs from iCloud); `dailyLogs` is their sum.
- **`TootSpeak/Services/Sync/`**: iCloud sync over the private CloudKit database with `CKSyncEngine`.
  - `SyncRecords` — `SyncItem` (record types and names in zone `Library`: Collection, Lesson + its JSON asset, LessonAudio, Progress, Vocabulary, per-device DayLog, Settings; unusual IDs are hashed into the name, so records also carry the real IDs) and `SyncMetadata` (engine state + last known system fields under Application Support/Sync).
  - `CloudSyncEngine` — `LibraryStore` and `StudyActivityStore` report local edits through `onLocalChange`; their `applyRemote…` methods apply fetched records without reporting back. Progress, vocabulary and day logs merge (`LessonProgress.merged`, `VocabularyItem.merged`, `DailyActivityLog.union`); for collections, lessons, audio and settings a pending local change wins. Lessons that arrive before their audio are listed as downloading (`LibraryStore.lessonsAwaitingAudio`); lessons whose collection has not arrived sit in a local placeholder collection (`isPlaceholder`, never uploaded).
  - Gated at build time: `TOOTSPEAK_ICLOUD = YES` in `Config/Local.xcconfig` adds `Config/TootSpeak-iCloud.entitlements` and fills `TootSpeakCloudContainer` in Info.plist, which stays empty when `CODE_SIGNING_ALLOWED=NO`, because CloudKit raises an exception without the entitlement. With no container the app hides the setting and never touches CloudKit. Exercise the path in the simulator with `TOOTSPEAK_ICLOUD=YES CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= CODE_SIGN_IDENTITY=-` (it reaches the account check; real syncing needs a signed build with the container provisioned).
- **`TootSpeak/DesignSystem/LiquidGlassTheme.swift`**: Zen iOS 27 Frosted Liquid Glass modifiers (`.ios27FrostedGlass`), `AmbientGlassBackground`, `FrostedGlassCard`, `GlassActionButton`, and `SpecularRingGauge`.
- **`TootSpeak/Views/`**:
  - `HomeLibraryView.swift` — Hero card, collection tabs, lesson list with live import/alignment/analysis status and context actions (AI analyse, re-align, rename, move, delete); empty state guides the first import.
  - `ImportLessonsView.swift` — Folder or file picker; one card per group with an editable collection name (or an existing collection), editable lesson titles, import progress, "analyse after import".
  - `AISettingsView.swift` — Provider list, key / base URL / model (with live model list), wire protocol for custom, JSON mode, explanation depth, concurrency, connection test.
  - `Studio/LessonStudioView.swift` & `Studio/Stages/*.swift` — Full-screen (`fullScreenCover`) distraction-free 5-stage workspace with a slim 62pt floating audio capsule. It reads the library's live copy of the lesson, so notes appear as soon as analysis finishes; Analysis shows an "AI 解析本课" prompt for lessons without notes.
  - `ActivityDashboardView.swift` & `VocabularyVaultView.swift` — Typographic habit metrics, 16-week heatmap, and dictionary-style vocabulary review.

## Localization

The UI follows the system language: Simplified Chinese on a Chinese system, English everywhere else (`en` is the development region and the fallback; `CFBundleLocalizations` lists both).

- Code keeps the Chinese UI text as the localization key. `TootSpeak/Resources/Localizable.xcstrings` has `sourceLanguage: en` and gives every key an English value plus a zh-Hans value that repeats the key: without that zh-Hans table, a Chinese system would fall back to English. `InfoPlist.xcstrings` does the same for the permission prompts and the course pack type name.
- SwiftUI literals (`Text("…")`, `Button("…")`, `.navigationTitle("…")`) are localized automatically. View helpers that show a caller's text take `LocalizedStringKey` (e.g. `GlassActionButton.title`), and strings built outside views (model titles, errors, status labels) use `String(localized: "…")`. A plain `String` variable passed to `Text` is shown verbatim, which is right for lesson content and wrong for UI copy.
- After adding UI text, build with `SWIFT_EMIT_LOC_STRINGS=YES`; the `.stringsdata` files under the build's `Objects-normal` folder list every extracted key with its source location, so a Chinese literal that has no entry there is not localized. Add its English (British spelling) and zh-Hans values to the catalog.
- Lesson content stays as written: AI notes, the AI prompts (which ask for Chinese notes), heuristic hints stored in lessons, and the offline English–Chinese dictionary. `PRIVACY.en.md` is the English privacy policy shown in English; keep it in step with `PRIVACY.md`.
- Check both languages in the simulator with `-AppleLanguages "(en-GB)"` and `-AppleLanguages "(zh-Hans)"`; English text is longer, so prefer `.lineLimit(1).fixedSize()` or `ViewThatFits` over fixed widths.

## UI/UX Design Guardrails (Critical)

Maintain **Zen, focus-first editorial restraint** across all UI changes:
1. **No Card-in-Card Clutter**: Never nest multiple bordered boxes, badges, or verbose instructional banners inside parent cards. Dedicate >70% of `LessonStudioView` viewport to the active sentence or flowing passage.
2. **Monochromatic Calm + Single Focal Accent**: Keep glass surfaces neutral (`Color.white` wash at 3%–9% opacity with `0.75pt` hairline specular stroke). Reserve `GlassPalette.celadon` for active progress/heatmap states and `GlassPalette.roseQuartz` strictly for missed phonetic weak-forms. Primary CTAs use high-contrast solid Pearl/Ink capsules (`GlassActionButton(prominent: true)`), never neon gradients.
3. **Editorial Typography**: Use `.serif` (`New York`) for English lesson titles, literary passages, and dictation inputs, paired with clean system sans-serif for Chinese UI chrome and `.monospaced` for timestamps, WPM, and counters.
4. **Compact Floating Chrome**: Keep floating navigation and audio bars compact, hug-content capsules rather than full-width heavy toolbars. Present `LessonStudioView` via `.fullScreenCover` so root tab chrome never overlaps studio audio controls.

## Git Workflow

Public repository: `https://github.com/allen0125/toot-speak` (MIT). Commit logically scoped changes using Conventional Commits (`feat:`, `fix:`, `refactor:`, `docs:`) and push the branch you are on to `origin`.

**Nothing personal goes into the repository**: no Apple Team ID, signing identities, API keys, personal paths or bundled course material. Signing lives in `Config/Local.xcconfig` (git-ignored; template `Config/Local.xcconfig.example`), included by `Config/Shared.xcconfig`, which also sets the bundle ID.

**Commit messages must be in English**, subject and body alike. Do not write Chinese in them, even for in-app terms or UI strings: translate them (e.g. `精析笔记` → "analysis notes", `AI 解析本课` → "Analyse this lesson with AI"). Code, UI copy and lesson content may still be Chinese.
