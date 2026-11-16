import AVFoundation
import ScreenCaptureKit

/// A diagnostic that runs when the app is opened with `--selftest <folder>`.
/// It uses the app's real recorder to make a short audio-only recording and a short
/// video recording in that folder, and writes `report.txt` saying what happened,
/// so the saved files themselves can be inspected.
enum SelfTest {
    static var folder: String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--selftest"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func run(folder: String) async {
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var lines = ["macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"]
        let engine = CaptureEngine()

        let micAllowed = await AVCaptureDevice.requestAccess(for: .audio)
        lines.append("microphone permission: \(micAllowed ? "allowed" : "DENIED")")

        for (name, video) in [("audio-only.mp4", false), ("video.mp4", true)] {
            let url = dir.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: url)
            do {
                try await engine.startRecording(to: url, recordVideo: video, videoFilter: nil)
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                let result = await engine.stopRecording()
                if let failure = result.error {
                    lines.append("\(name): FAILED to save: \(failure.localizedDescription)")
                } else {
                    lines.append("\(name): saved as \(result.url?.lastPathComponent ?? "?") "
                        + "(microphone: \(engine.microphoneName))" + (result.note.map { " NOTE: \($0)" } ?? ""))
                }
            } catch {
                let ns = error as NSError
                lines.append("\(name): could not start: \(error.localizedDescription) [\(ns.domain) \(ns.code)]")
            }
        }
        engine.stopAudio()
        try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("report.txt"),
                                                 atomically: true, encoding: .utf8)
    }
}
