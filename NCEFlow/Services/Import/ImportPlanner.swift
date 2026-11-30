import Foundation

/// A user-picked audio file and (optionally) its LRC / text transcript.
struct ImportItem: Identifiable, Hashable, Sendable {
    let id = UUID()
    var audioURL: URL
    var transcriptURL: URL?
    var title: String
    /// The picked folder whose security scope grants access to these files (folder imports only)
    var scopeURL: URL?
}

/// Turns picked files or folders into import groups (one per book / folder), pairs every audio
/// file with its transcript and derives tidy lesson titles from file names.
enum ImportPlanner {
    struct Group: Identifiable, Sendable {
        let id = UUID()
        /// Suggested collection name: the folder the lessons came from
        var name: String
        var items: [ImportItem]
        var orphanTranscripts: [String]
    }

    static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "wav", "aac", "aif", "aiff", "caf", "flac", "mp4"]
    static let transcriptExtensions: Set<String> = ["lrc", "txt"]

    /// Folder names that only separate media types inside one book ("NCE2/mp3" + "NCE2/lrc"):
    /// their files belong to the parent folder's group.
    static let containerFolderNames: Set<String> = [
        "mp3", "mp3s", "audio", "audios", "sound", "sounds", "tracks", "音频", "录音", "听力",
        "lrc", "lrcs", "字幕", "歌词", "text", "texts", "txt", "transcript", "transcripts",
        "subtitle", "subtitles", "文本", "课文", "原文",
    ]

    /// File names that say nothing about the lesson ("Unit 1/audio.mp3")
    static let genericFileNames: Set<String> = ["audio", "sound", "track", "recording", "listening", "mp3", "录音", "音频", "听力", "课文"]

    static func isAudio(_ url: URL) -> Bool { audioExtensions.contains(url.pathExtension.lowercased()) }
    static func isTranscript(_ url: URL) -> Bool { transcriptExtensions.contains(url.pathExtension.lowercased()) }

    // MARK: - Entry points

    /// Every folder below `root` that holds audio becomes a group named after that folder.
    nonisolated static func scan(folder root: URL) -> [Group] {
        let access = root.startAccessingSecurityScopedResource()
        defer { if access { root.stopAccessingSecurityScopedResource() } }

        var byFolder: [String: (dir: URL, audios: [URL], texts: [URL])] = [:]
        for file in listFiles(under: root) where isAudio(file) || isTranscript(file) {
            let dir = groupDirectory(for: file, root: root)
            var entry = byFolder[dir.path] ?? (dir, [], [])
            if isAudio(file) { entry.audios.append(file) } else { entry.texts.append(file) }
            byFolder[dir.path] = entry
        }

        // Pair inside each folder first: folder-per-lesson layouts reuse names like "audio.mp3"
        var buckets: [String: (dir: URL, pairs: [Pair], orphans: [URL])] = [:]
        let rootPath = root.standardizedFileURL.path
        for entry in byFolder.values {
            var (pairs, orphans) = pair(audios: entry.audios, transcripts: entry.texts)
            var dir = entry.dir
            if pairs.count == 1, entry.dir.standardizedFileURL.path != rootPath {
                // A folder per lesson belongs to the book above it, and usually carries the lesson title
                let folderName = entry.dir.lastPathComponent
                let fileTitle = cleanTitle(pairs[0].name)
                if isMeaningful(cleanTitle(folderName)) || !isMeaningful(fileTitle) || genericFileNames.contains(fileTitle.lowercased()) {
                    pairs[0].name = folderName
                }
                dir = entry.dir.deletingLastPathComponent()
            }
            var bucket = buckets[dir.standardizedFileURL.path] ?? (dir, [], [])
            bucket.pairs += pairs
            bucket.orphans += orphans
            buckets[dir.standardizedFileURL.path] = bucket
        }
        return buckets.values
            .filter { !$0.pairs.isEmpty }
            .sorted { naturalKey(relativePath($0.dir, root)).localizedStandardCompare(naturalKey(relativePath($1.dir, root))) == .orderedAscending }
            .map { bucket in
                let pairs = bucket.pairs.sorted { naturalKey($0.name).localizedStandardCompare(naturalKey($1.name)) == .orderedAscending }
                return makeGroup(name: groupName(bucket.dir, root: root), pairs: pairs, orphans: bucket.orphans, scope: root)
            }
    }

    /// Files picked one by one: a single group named after their folder.
    nonisolated static func plan(files: [URL]) -> Group {
        let audios = files.filter(isAudio)
        let texts = files.filter(isTranscript)
        let parent = (audios.first ?? files.first)?.deletingLastPathComponent()
        var name = parent?.lastPathComponent ?? ""
        if let parent, containerFolderNames.contains(name.lowercased()) {
            name = parent.deletingLastPathComponent().lastPathComponent
        }
        let (pairs, orphans) = pair(audios: audios, transcripts: texts)
        return makeGroup(name: name, pairs: pairs, orphans: orphans, scope: nil)
    }

    // MARK: - Grouping

    private static func makeGroup(name: String, pairs: [Pair], orphans: [URL], scope: URL?) -> Group {
        let titlesFromTranscripts: [String?] = pairs.map { pair in
            guard let t = pair.transcript else { return nil }
            return transcriptTitle(t, scope: scope)
        }
        let titles = lessonTitles(for: pairs.map(\.name), transcriptTitles: titlesFromTranscripts)
        let items = zip(pairs, titles).map { pair, title in
            ImportItem(audioURL: pair.audio, transcriptURL: pair.transcript, title: title, scopeURL: scope)
        }
        return Group(name: name, items: items, orphanTranscripts: orphans.map(\.lastPathComponent).sorted())
    }

    private static func listFiles(under root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                              options: [.skipsPackageDescendants]) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name == "__MACOSX" { enumerator.skipDescendants(); continue }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if name.hasPrefix(".") { enumerator.skipDescendants() }
                continue
            }
            if name.hasPrefix(".") {
                // iCloud placeholder of a file that is not downloaded yet: ".01.mp3.icloud"
                if name.hasSuffix(".icloud"), name.count > 8 {
                    files.append(url.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst().dropLast(7))))
                }
                continue // AppleDouble "._x.mp3", .DS_Store …
            }
            files.append(url)
        }
        return files
    }

    private static func groupDirectory(for file: URL, root: URL) -> URL {
        let parent = file.deletingLastPathComponent()
        if parent.standardizedFileURL.path != root.standardizedFileURL.path,
           containerFolderNames.contains(parent.lastPathComponent.lowercased()) {
            return parent.deletingLastPathComponent()
        }
        return parent
    }

    private static func groupName(_ dir: URL, root: URL) -> String {
        let name = dir.lastPathComponent
        if containerFolderNames.contains(name.lowercased()) {
            return dir.deletingLastPathComponent().lastPathComponent
        }
        return name
    }

    private static func relativePath(_ dir: URL, _ root: URL) -> String {
        let d = dir.standardizedFileURL.path, r = root.standardizedFileURL.path
        return d.hasPrefix(r) ? String(d.dropFirst(r.count)) : d
    }

    /// "第三册" must sort after "第二册": read Chinese numerals as digits for ordering.
    static func naturalKey(_ s: String) -> String {
        let digits: [Character: Character] = ["一": "1", "二": "2", "三": "3", "四": "4", "五": "5", "六": "6", "七": "7", "八": "8", "九": "9"]
        return String(s.map { digits[$0] ?? $0 })
    }

    static func naturalLess(_ a: URL, _ b: URL) -> Bool {
        naturalKey(a.lastPathComponent).localizedStandardCompare(naturalKey(b.lastPathComponent)) == .orderedAscending
    }

    // MARK: - Pairing

    struct Pair: Hashable, Sendable {
        var audio: URL
        var transcript: URL?
        /// What the title is derived from: the audio's file name, or its lesson folder's name
        var name: String
    }

    /// Pairs audio with transcripts: same name, then same name ignoring punctuation and case,
    /// then the lesson number ("NCE2-01.mp3" ↔ "01.lrc"); a single audio picked with a single transcript always pairs.
    static func pair(audios: [URL], transcripts: [URL]) -> (pairs: [Pair], orphans: [URL]) {
        let sortedAudios = audios.sorted(by: naturalLess)
        var matched: [URL: URL] = [:]
        var remaining = transcripts

        for key in [{ (u: URL) in stem(u).lowercased() }, { (u: URL) in looseStem(u) }] {
            var byKey: [String: [URL]] = [:]
            for t in remaining { byKey[key(t), default: []].append(t) }
            for audio in sortedAudios where matched[audio] == nil {
                guard let candidates = byKey[key(audio)], let t = candidates.first(where: { remaining.contains($0) }) else { continue }
                // Prefer .lrc over .txt when both exist
                let best = candidates.first(where: { remaining.contains($0) && $0.pathExtension.lowercased() == "lrc" }) ?? t
                matched[audio] = best
                remaining.removeAll { $0 == best }
            }
        }

        let unmatchedAudios = sortedAudios.filter { matched[$0] == nil }
        if !unmatchedAudios.isEmpty, !remaining.isEmpty {
            let audioNumbers = distinguishingNumbers(unmatchedAudios)
            let textNumbers = distinguishingNumbers(remaining)
            let textByNumber = Dictionary(textNumbers.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            for audio in unmatchedAudios {
                guard let n = audioNumbers[audio], let t = textByNumber[n], remaining.contains(t) else { continue }
                matched[audio] = t
                remaining.removeAll { $0 == t }
            }
        }

        // Exactly one audio and one transcript picked: they belong together whatever their names
        if audios.count == 1, transcripts.count == 1, matched.isEmpty {
            matched[audios[0]] = remaining.removeFirst()
        }
        return (sortedAudios.map { Pair(audio: $0, transcript: matched[$0], name: stem($0)) }, remaining)
    }

    static func stem(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }

    /// Letters and digits only, lower-cased: "01 - A Private Conversation" == "01_a_private_conversation"
    static func looseStem(_ url: URL) -> String {
        String(stem(url).lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    static func numbers(in s: String) -> [Int] {
        s.matches(of: #/\d+/#).compactMap { Int($0.output) }
    }

    /// The first number position whose value differs for every numbered file ("NCE2-07" -> 7, not 2).
    static func distinguishingNumbers(_ urls: [URL]) -> [URL: Int] {
        let lists = urls.map { numbers(in: stem($0)) }
        let longest = lists.map(\.count).max() ?? 0
        for i in 0..<longest {
            let keyed = zip(urls, lists).compactMap { url, nums in nums.count > i ? (url, nums[i]) : nil }
            if Set(keyed.map(\.1)).count == keyed.count {
                return Dictionary(uniqueKeysWithValues: keyed)
            }
        }
        return [:]
    }

    // MARK: - Titles

    /// Titles from file names: drop a label shared by the whole folder ("Lesson 01 …", "NCE2-01 …")
    /// and the numbering; fall back to the transcript's [ti:] title, then the bare file name.
    static func lessonTitles(for stems: [String], transcriptTitles: [String?]) -> [String] {
        var prefix = stems.count > 1 ? commonPrefix(stems) : ""
        while let last = prefix.last, last.isNumber { prefix.removeLast() }
        // Only a label in front of the lesson number counts ("Lesson 0|1", never "A P|rivate")
        let labelPrefix = !prefix.isEmpty && stems.allSatisfy { $0.dropFirst(prefix.count).first?.isNumber == true }
        return stems.enumerated().map { i, stem in
            let rest = labelPrefix ? String(stem.dropFirst(prefix.count)) : stem
            let fromName = cleanTitle(rest)
            if isMeaningful(fromName) { return fromName }
            if let t = transcriptTitles[i].map(cleanTitle), isMeaningful(t) { return t }
            return stem
        }
    }

    /// "001&002－Excuse me" -> "Excuse me"; "Lesson 3 Please send me a card" -> "Please send me a card"
    static func cleanTitle(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: #"^(?i:lesson|lessons|unit|track|chapter|part|episode|ep|text|第)\s*\d+\s*(?:课|章|节|集|单元|课时)?"#,
                                   with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^[\d\s._\-－—–&＆~～,，、:：()（）\[\]]+"#, with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A title needs at least one letter: "01", "—" or "" are not titles.
    static func isMeaningful(_ s: String) -> Bool {
        s.contains { $0.isLetter }
    }

    private static func commonPrefix(_ strings: [String]) -> String {
        guard var prefix = strings.first else { return "" }
        for s in strings.dropFirst() {
            while !s.hasPrefix(prefix) { prefix.removeLast() }
            if prefix.isEmpty { break }
        }
        return prefix
    }

    /// The [ti:] tag of an LRC file, if it has one.
    private static func transcriptTitle(_ url: URL, scope: URL?) -> String? {
        guard url.pathExtension.lowercased() == "lrc" else { return nil }
        let access = scope == nil && url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return LessonTextParser.parseLRC(LessonTextParser.decode(data)).title
    }
}
