import AppKit
import AVFoundation
import Foundation

struct Recording: Identifiable, Hashable {
    let url: URL
    let date: Date
    let bytes: Int64
    let hasVideo: Bool

    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

/// Recordings live in the Movies folder so they are easy to find in Finder.
enum Library {
    static var folder: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Meeting Recorder", isDirectory: true)
    }

    static func newRecordingURL(title: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        var clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for bad in ["/", ":", "\\"] { clean = clean.replacingOccurrences(of: bad, with: "-") }
        if clean.isEmpty { clean = "Meeting" }
        return folder.appendingPathComponent("\(stamp.string(from: Date())) \(String(clean.prefix(80)))")
            .appendingPathExtension("mp4")
    }

    static func list() -> [Recording] {
        let keys: [URLResourceKey] = [.creationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return files
            .filter { ["mp4", "mov", "m4a"].contains($0.pathExtension.lowercased()) }
            .map { url in
                let values = try? url.resourceValues(forKeys: Set(keys))
                let hasVideo = !AVURLAsset(url: url).tracks(withMediaType: .video).isEmpty
                return Recording(url: url, date: values?.creationDate ?? .distantPast,
                                 bytes: Int64(values?.fileSize ?? 0), hasVideo: hasVideo)
            }
            .sorted { $0.date > $1.date }
    }

    static func freeSpaceText() -> String? {
        guard let free = try? folder.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage else { return nil }
        return ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
    }

    /// Moves the file to the Trash, so a mistaken delete can be undone from there.
    static func moveToTrash(_ recording: Recording) throws {
        try FileManager.default.trashItem(at: recording.url, resultingItemURL: nil)
    }

    static func showInFinder(_ recording: Recording) {
        NSWorkspace.shared.activateFileViewerSelecting([recording.url])
    }

    static func openFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }
}
