import AVFoundation
import ScreenCaptureKit
import SwiftUI

enum RecordingMode: String, CaseIterable, Identifiable {
    case audioOnly = "Audio only"
    case videoAndAudio = "Video + audio"
    var id: String { rawValue }
}

@MainActor
final class RecorderModel: NSObject, ObservableObject, SCContentSharingPickerObserver {
    @Published var mode: RecordingMode = .audioOnly
    @Published var title = ""
    @Published var isRecording = false
    /// Listening without recording, so the user can confirm both sound sources work.
    @Published var isChecking = false
    @Published var isBusy = false
    /// After Stop: the recording is being converted to .mp4.
    @Published var isFinishing = false
    @Published var elapsed: TimeInterval = 0
    @Published var systemLevel: Float = 0
    @Published var micLevel: Float = 0
    @Published var heardSystem = false
    @Published var heardMic = false
    @Published var microphoneName = ""
    @Published var videoSourceText = "Whole main screen"
    @Published var errorMessage: String?
    @Published var recordings: [Recording] = []
    @Published var freeSpace: String?
    @Published var pendingDelete: Recording?

    private let engine = CaptureEngine()
    private var videoFilter: SCContentFilter?
    private var startedAt: Date?
    private var timer: Timer?
    private var currentURL: URL?

    override init() {
        super.init()
        if let folder = SelfTest.folder {
            Task {
                await SelfTest.run(folder: folder)
                exit(0)
            }
            return
        }
        refreshLibrary()
        engine.onUnexpectedStop = { [weak self] error in
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                await self.stop()
                self.errorMessage = "Recording stopped because the video capture ended: "
                    + "\(error.localizedDescription) Whatever was captured up to that point has been saved."
            }
        }
    }

    var elapsedText: String {
        let s = Int(elapsed)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }

    func refreshLibrary() {
        recordings = Library.list()
        freeSpace = Library.freeSpaceText()
    }

    // MARK: Choosing what to film

    func chooseVideoSource() {
        let picker = SCContentSharingPicker.shared
        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = [.singleWindow, .singleDisplay]
        picker.defaultConfiguration = config
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    func useWholeScreen() {
        videoFilter = nil
        videoSourceText = "Whole main screen"
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in
            self.videoFilter = filter
            self.videoSourceText = filter.style == .window ? "The window you picked" : "The screen you picked"
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {}

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in
            self.errorMessage = "Could not open the window picker: \(error.localizedDescription)"
        }
    }

    // MARK: Listening

    /// Turns on the microphone and system-audio listeners and the level meters.
    private func beginListening() async -> Bool {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            errorMessage = "Microphone access is turned off. Open System Settings → Privacy & Security → "
                + "Microphone, switch on Meeting Recorder, then try again."
            return false
        }
        do {
            let engine = self.engine
            try await Task.detached { try engine.startAudio() }.value
        } catch {
            errorMessage = "Could not start listening: \(error.localizedDescription)"
            return false
        }
        microphoneName = engine.microphoneName
        if timer == nil {
            heardSystem = false
            heardMic = false
            timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        }
        return true
    }

    private func endListening() {
        timer?.invalidate()
        timer = nil
        engine.stopAudio()
        systemLevel = 0
        micLevel = 0
    }

    func toggleSoundCheck() {
        guard !isBusy, !isRecording else { return }
        if isChecking {
            isChecking = false
            endListening()
            return
        }
        errorMessage = nil
        isBusy = true
        Task {
            isChecking = await beginListening()
            isBusy = false
        }
    }

    // MARK: Start / stop recording

    func toggle() {
        guard !isBusy else { return }
        Task { isRecording ? await stop() : await start() }
    }

    func start() async {
        errorMessage = nil
        isBusy = true
        defer { isBusy = false }

        guard await beginListening() else { return }

        do {
            let video = mode == .videoAndAudio
            let url = try Library.newRecordingURL(title: title)
            try await engine.startRecording(to: url, recordVideo: video, videoFilter: videoFilter)
            currentURL = url
            startedAt = Date()
            elapsed = 0
            isChecking = false
            isRecording = true
        } catch {
            if !isChecking { endListening() }
            let ns = error as NSError
            if ns.domain == SCStreamErrorDomain && ns.code == SCStreamError.userDeclined.rawValue {
                errorMessage = "macOS is not letting Meeting Recorder film the screen. Open System Settings → "
                    + "Privacy & Security → Screen & System Audio Recording. If Meeting Recorder is listed "
                    + "under “Screen & System Audio Recording”, select it and remove it with the minus button; "
                    + "then quit and reopen this app, press Start again and allow the prompt. "
                    + "Audio-only recording does not need this permission."
            } else {
                errorMessage = "Could not start recording: \(error.localizedDescription)"
            }
        }
    }

    func stop() async {
        guard isRecording else { return }
        isBusy = true
        isFinishing = true
        let result = await engine.stopRecording()
        isFinishing = false
        endListening()
        isRecording = false
        isBusy = false
        if let failure = result.error {
            errorMessage = "The recording could not be saved: \(failure.localizedDescription)"
            if let currentURL { try? FileManager.default.removeItem(at: currentURL) }
        } else if let note = result.note {
            errorMessage = note
        } else if !heardSystem {
            errorMessage = "Saved, but no sound from your Mac was detected during this recording, "
                + "so the other participants may be missing from it."
        }
        currentURL = nil
        title = ""
        refreshLibrary()
    }

    private func tick() {
        if isRecording, let startedAt { elapsed = Date().timeIntervalSince(startedAt) }
        let levels = engine.takeLevels()
        systemLevel = levels.system
        micLevel = levels.mic
        if levels.system > 0.003 { heardSystem = true }
        if levels.mic > 0.003 { heardMic = true }
    }

    // MARK: Library actions

    func delete(_ recording: Recording) {
        do {
            try Library.moveToTrash(recording)
        } catch {
            errorMessage = "Could not delete the recording: \(error.localizedDescription)"
        }
        refreshLibrary()
    }
}
