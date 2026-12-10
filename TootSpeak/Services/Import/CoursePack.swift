import Foundation

/// Toot Speak course pack (`.tootpack`): one collection with its lessons, notes and audio in a
/// plain ustar archive, so it can be AirDropped or saved to Files and opened on another device.
///
///     manifest.json                    format, version, collection, lesson order
///     lessons/<lessonID>/lesson.json   a `Lesson` exactly as the library stores it
///     lessons/<lessonID>/audio.<ext>   its audio
///
/// Lesson IDs are kept on import, so re-importing a pack updates those lessons in place and the
/// learner's progress (keyed by lesson ID) carries over. Audio does not compress, so the archive
/// is uncompressed and read / written as a stream.
enum CoursePack {
    static let fileExtension = "tootpack"
    static let typeIdentifier = "com.allen0125.tootspeak.coursepack"
    static let formatName = "tootspeak-coursepack"
    static let currentVersion = 1

    struct Manifest: Codable, Sendable {
        struct CollectionInfo: Codable, Sendable {
            var id: String
            var name: String
        }
        var format: String
        var version: Int
        var generator: String?
        var createdAt: String?
        var collection: CollectionInfo
        /// Lesson IDs in study order
        var lessons: [String]
    }

    /// A lesson read from a pack, with its audio extracted to a temporary file.
    struct Entry: Sendable {
        var lesson: Lesson
        var audioURL: URL
    }

    struct Contents: Sendable {
        var manifest: Manifest
        var entries: [Entry]
    }

    /// What goes into a pack for one lesson.
    struct Source: Sendable {
        var lessonID: String
        var json: Data
        var audioURL: URL
        var audioFilename: String
    }

    enum PackError: LocalizedError {
        case notAPack
        case newerVersion(Int)
        case damaged(String)

        var errorDescription: String? {
            switch self {
            case .notAPack: return String(localized: "这不是 Toot Speak 课程包")
            case .newerVersion(let v): return String(localized: "课程包版本 \(v) 比当前 App 新，请先更新 App")
            case .damaged(let why): return String(localized: "课程包已损坏：\(why)")
            }
        }
    }

    // MARK: - Writing

    nonisolated static func write(_ manifest: Manifest, lessons: [Source], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var writer = try TarWriter(url: url)
        do {
            try writer.add(path: "manifest.json", data: try encoder.encode(manifest))
            for source in lessons {
                guard isSafeComponent(source.lessonID), isAudioName(source.audioFilename) else {
                    throw PackError.damaged(String(localized: "课程 \(source.lessonID) 的文件名不合规"))
                }
                try writer.add(path: "lessons/\(source.lessonID)/lesson.json", data: source.json)
                try writer.add(path: "lessons/\(source.lessonID)/\(source.audioFilename)", file: source.audioURL)
            }
            try writer.finish()
        } catch {
            writer.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    // MARK: - Reading

    /// Extracts the pack into `directory` (only the paths the format allows) and decodes its lessons.
    nonisolated static func read(_ url: URL, into directory: URL) throws -> Contents {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try TarReader.extract(url, into: directory, accept: isAllowedPath)

        let manifestURL = directory.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.format == formatName else { throw PackError.notAPack }
        guard manifest.version <= currentVersion else { throw PackError.newerVersion(manifest.version) }

        var entries: [Entry] = []
        var seen = Set<String>()
        for id in manifest.lessons where isSafeComponent(id) && seen.insert(id).inserted {
            let folder = directory.appendingPathComponent("lessons/\(id)", isDirectory: true)
            guard let json = try? Data(contentsOf: folder.appendingPathComponent("lesson.json")) else {
                throw PackError.damaged(String(localized: "缺少课程 \(id)"))
            }
            let lesson: Lesson
            do {
                lesson = try JSONDecoder().decode(Lesson.self, from: json)
            } catch {
                throw PackError.damaged(String(localized: "课程 \(id) 无法读取（\(error.localizedDescription)）"))
            }
            let audio = folder.appendingPathComponent(lesson.audioFilename)
            guard lesson.id == id, isAudioName(lesson.audioFilename), FileManager.default.fileExists(atPath: audio.path) else {
                throw PackError.damaged(String(localized: "课程 \(id) 缺少音频"))
            }
            entries.append(Entry(lesson: lesson, audioURL: audio))
        }
        guard !entries.isEmpty else { throw PackError.damaged(String(localized: "没有课程")) }
        return Contents(manifest: manifest, entries: entries)
    }

    // MARK: - Path rules

    /// Lesson IDs become folder names: letters, digits, "-", "_" and "." only, never "." or "..".
    static func isSafeComponent(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 128, s != ".", s != ".." else { return false }
        return s.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || "-_.".unicodeScalars.contains($0) }
    }

    static func isAudioName(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0] == "audio" && ImportPlanner.audioExtensions.contains(parts[1].lowercased())
    }

    static func isAllowedPath(_ path: String) -> Bool {
        if path == "manifest.json" { return true }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == "lessons", isSafeComponent(parts[1]) else { return false }
        return parts[2] == "lesson.json" || isAudioName(parts[2])
    }
}

// MARK: - Minimal streaming ustar archive

/// Writes ustar archives one file at a time, streaming file contents.
struct TarWriter {
    private let handle: FileHandle

    init(url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
    }

    mutating func add(path: String, data: Data) throws {
        try handle.write(contentsOf: try Self.header(path: path, size: data.count))
        try handle.write(contentsOf: data)
        try pad(data.count)
    }

    mutating func add(path: String, file: URL) throws {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
        try handle.write(contentsOf: try Self.header(path: path, size: size))
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var written = 0
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            try handle.write(contentsOf: chunk)
            written += chunk.count
        }
        guard written == size else { throw CoursePack.PackError.damaged(String(localized: "\(file.lastPathComponent) 在打包时发生了变化")) }
        try pad(size)
    }

    func finish() throws {
        try handle.write(contentsOf: Data(count: 1024))
        try handle.close()
    }

    func close() {
        try? handle.close()
    }

    private func pad(_ size: Int) throws {
        let remainder = size % 512
        if remainder != 0 { try handle.write(contentsOf: Data(count: 512 - remainder)) }
    }

    static func header(path: String, size: Int) throws -> Data {
        var h = [UInt8](repeating: 0, count: 512)
        let bytes = Array(path.utf8)
        var name = bytes, prefix: [UInt8] = []
        if bytes.count > 100 {
            // ustar splits long paths at a "/" into prefix (155) + name (100)
            guard let cut = bytes.indices.reversed().first(where: { bytes[$0] == UInt8(ascii: "/") && $0 <= 155 && bytes.count - $0 - 1 <= 100 }) else {
                throw CoursePack.PackError.damaged(String(localized: "路径过长：\(path)"))
            }
            prefix = Array(bytes[..<cut])
            name = Array(bytes[(cut + 1)...])
        }
        func put(_ value: [UInt8], at offset: Int) { for (i, b) in value.enumerated() { h[offset + i] = b } }
        func digits(_ value: Int, _ count: Int) -> String {
            let d = String(value, radix: 8)
            return String(repeating: "0", count: max(0, count - d.count)) + d
        }
        func octal(_ value: Int, width: Int) -> [UInt8] { Array(digits(value, width - 1).utf8) + [0] }
        put(name, at: 0)
        put(octal(0o644, width: 8), at: 100)
        put(octal(0, width: 8), at: 108)
        put(octal(0, width: 8), at: 116)
        put(octal(size, width: 12), at: 124)
        put(octal(Int(Date().timeIntervalSince1970), width: 12), at: 136)
        put(Array(repeating: UInt8(ascii: " "), count: 8), at: 148)
        h[156] = UInt8(ascii: "0")
        put(Array("ustar".utf8) + [0], at: 257)
        put(Array("00".utf8), at: 263)
        put(prefix, at: 345)
        let checksum = h.reduce(0) { $0 + Int($1) }
        put(Array(digits(checksum, 6).utf8) + [0, UInt8(ascii: " ")], at: 148)
        return Data(h)
    }
}

/// Reads ustar / pax archives (as written by TarWriter or Python's tarfile), extracting only accepted paths.
enum TarReader {
    static func extract(_ url: URL, into directory: URL, accept: (String) -> Bool) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var paxPath: String?
        while true {
            guard let block = try handle.read(upToCount: 512), block.count == 512 else {
                throw CoursePack.PackError.damaged(String(localized: "文件不完整"))
            }
            let h = [UInt8](block)
            if h.allSatisfy({ $0 == 0 }) { break }
            guard checksumMatches(h) else { throw CoursePack.PackError.notAPack }
            guard let size = octal(h[124..<136]) else { throw CoursePack.PackError.damaged(String(localized: "条目大小无效")) }
            let type = h[156]
            let name = cString(h[0..<100])
            let prefix = cString(h[345..<500])
            let path = paxPath ?? (prefix.isEmpty ? name : "\(prefix)/\(name)")
            paxPath = nil

            switch type {
            case UInt8(ascii: "x"):
                let data = try handle.read(upToCount: size) ?? Data()
                paxPath = paxRecords(data)["path"]
                try skip(handle, padding(size))
            case UInt8(ascii: "0"), 0:
                if accept(path) {
                    let dest = directory.appendingPathComponent(path)
                    try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    FileManager.default.createFile(atPath: dest.path, contents: nil)
                    let out = try FileHandle(forWritingTo: dest)
                    var remaining = size
                    while remaining > 0 {
                        guard let chunk = try handle.read(upToCount: min(remaining, 1 << 20)), !chunk.isEmpty else {
                            try? out.close()
                            throw CoursePack.PackError.damaged(String(localized: "文件不完整"))
                        }
                        try out.write(contentsOf: chunk)
                        remaining -= chunk.count
                    }
                    try out.close()
                    try skip(handle, padding(size))
                } else {
                    try skip(handle, size + padding(size))
                }
            default:
                try skip(handle, size + padding(size)) // directories, links, global pax headers …
            }
        }
    }

    private static func padding(_ size: Int) -> Int { (512 - size % 512) % 512 }

    private static func skip(_ handle: FileHandle, _ count: Int) throws {
        guard count > 0 else { return }
        try handle.seek(toOffset: try handle.offset() + UInt64(count))
    }

    private static func cString(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func octal(_ bytes: ArraySlice<UInt8>) -> Int? {
        let s = cString(bytes).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? 0 : Int(s, radix: 8)
    }

    private static func checksumMatches(_ h: [UInt8]) -> Bool {
        guard let stored = octal(h[148..<156]) else { return false }
        var sum = 0
        for (i, b) in h.enumerated() { sum += (148..<156).contains(i) ? 32 : Int(b) }
        return sum == stored
    }

    /// "27 path=lessons/x/lesson.json\n" records
    private static func paxRecords(_ data: Data) -> [String: String] {
        var result: [String: String] = [:]
        var rest = Substring(String(decoding: data, as: UTF8.self))
        while let space = rest.firstIndex(of: " "), let length = Int(rest[..<space]), length > 0,
              let end = rest.utf8.index(rest.startIndex, offsetBy: length, limitedBy: rest.endIndex) {
            let record = rest[rest.index(after: space)..<end].dropLast() // drop "\n"
            if let eq = record.firstIndex(of: "=") {
                result[String(record[..<eq])] = String(record[record.index(after: eq)...])
            }
            rest = rest[end...]
        }
        return result
    }
}
