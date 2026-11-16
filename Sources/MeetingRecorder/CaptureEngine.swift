import AVFoundation
import ScreenCaptureKit

/// What came out of stopping a recording.
struct SaveResult {
    var url: URL?
    var error: Error?
    /// Something the user should know even though the recording was saved.
    var note: String?
}

/// Listens to, and optionally records, a meeting.
///
/// Three independent sources feed one file:
///  - system audio (the other participants): a Core Audio tap on everything the Mac
///    plays, whichever output device is in use — see `SystemAudioTap`;
///  - the microphone (you): the Mac's default input device;
///  - optionally, video of the window or screen the user picked (ScreenCaptureKit).
///
/// The two audio sources are saved as separate tracks so later steps can tell
/// "me" from "others". Audio can run without recording, for the sound check.
final class CaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let queue = DispatchQueue(label: "meetingrecorder.capture")

    private let tap = SystemAudioTap()
    private var micSession: AVCaptureSession?
    private var audioRunning = false
    private(set) var microphoneName = ""

    private var videoStream: SCStream?
    private var writer: AVAssetWriter?
    private var workingURL: URL?
    private var finalURL: URL?
    private var videoInput: AVAssetWriterInput?
    private var systemInput: AVAssetWriterInput?
    private var micInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var stopping = false

    // Loudest recent sample per source, read by the UI to show that sound is arriving.
    private var systemLevel: Float = 0
    private var micLevel: Float = 0

    /// Called (on the capture queue) if macOS ends the video capture unexpectedly.
    var onUnexpectedStop: ((Error) -> Void)?

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "MeetingRecorder", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // MARK: Listening (sound check and recording both use this)

    /// Starts listening to system audio and the microphone. Safe to call twice.
    func startAudio() throws {
        guard !audioRunning else { return }

        tap.onAudio = { [weak self] buffer, level in
            self?.queue.async {
                guard let self else { return }
                self.systemLevel = max(self.systemLevel, level)
                self.write(buffer, to: self.systemInput)
            }
        }
        try tap.start()

        do {
            guard let device = AVCaptureDevice.default(for: .audio) else {
                throw Self.failure("No microphone was found. Check System Settings → Sound → Input.")
            }
            let session = AVCaptureSession()
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { throw Self.failure("The microphone could not be opened.") }
            session.addInput(input)
            let output = AVCaptureAudioDataOutput()
            // Ask for one consistent format whatever the microphone natively produces.
            output.audioSettings = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            ]
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else { throw Self.failure("The microphone could not be read.") }
            session.addOutput(output)
            session.startRunning()
            micSession = session
            microphoneName = device.localizedName
        } catch {
            tap.stop()
            throw error
        }
        audioRunning = true
    }

    func stopAudio() {
        guard audioRunning else { return }
        tap.stop()
        micSession?.stopRunning()
        micSession = nil
        audioRunning = false
        queue.sync {
            systemLevel = 0
            micLevel = 0
        }
    }

    // MARK: Recording

    /// - Parameter videoFilter: what to film when `recordVideo` is on; `nil` films the main screen.
    func startRecording(to url: URL, recordVideo: Bool, videoFilter: SCContentFilter?) async throws {
        try startAudio()

        // Recording goes to a hidden working file first (two audio tracks, so nothing is lost
        // if the mix fails); `stopRecording` then converts it to the final .mp4 at `url`.
        let workingURL = url.deletingLastPathComponent()
            .appendingPathComponent(".working-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: workingURL, fileType: .mov)
        let systemInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
        ])
        let micInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
        ])
        systemInput.expectsMediaDataInRealTime = true
        micInput.expectsMediaDataInRealTime = true
        writer.add(systemInput)
        writer.add(micInput)

        var videoInput: AVAssetWriterInput?
        var videoStream: SCStream?
        if recordVideo {
            // This call is what needs the Screen & System Audio Recording permission.
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else { throw Self.failure("No display was found to film.") }
            let filter = videoFilter ?? SCContentFilter(display: display, excludingWindows: [])
            let scale = CGFloat(filter.pointPixelScale)
            var width = filter.contentRect.width * scale
            var height = filter.contentRect.height * scale
            if width < 16 || height < 16 { width = CGFloat(display.width); height = CGFloat(display.height) }
            // Cap at 1920 wide to keep files small; sizes must be even numbers.
            let shrink = min(1, 1920 / width)
            let w = max(2, Int(width * shrink) / 2 * 2)
            let h = max(2, Int(height * shrink) / 2 * 2)

            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: w, AVVideoHeightKey: h,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 1_500_000,
                    AVVideoExpectedSourceFrameRateKey: 15,
                    AVVideoMaxKeyFrameIntervalKey: 150,
                ],
            ])
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            videoInput = input

            let config = SCStreamConfiguration()
            config.width = w
            config.height = h
            config.minimumFrameInterval = CMTime(value: 1, timescale: 15)
            config.showsCursor = true
            config.capturesAudio = false
            config.queueDepth = 6
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            videoStream = stream
        }

        guard writer.startWriting() else {
            throw writer.error ?? Self.failure("Could not create the recording file.")
        }

        queue.sync {
            self.writer = writer
            self.workingURL = workingURL
            self.finalURL = url
            self.systemInput = systemInput
            self.micInput = micInput
            self.videoInput = videoInput
            self.videoStream = videoStream
            self.sessionStarted = false
            self.stopping = false
        }

        do {
            try await videoStream?.startCapture()
        } catch {
            _ = await stopRecording()
            try? FileManager.default.removeItem(at: workingURL)
            throw error
        }
    }

    /// Finishes the recording and converts it to the final .mp4 (listening continues until `stopAudio`).
    @discardableResult
    func stopRecording() async -> SaveResult {
        let video: SCStream? = queue.sync {
            stopping = true
            return videoStream
        }
        try? await video?.stopCapture()

        let writer: AVAssetWriter? = queue.sync {
            let w = self.writer
            if let w, w.status == .writing {
                if sessionStarted {
                    systemInput?.markAsFinished()
                    micInput?.markAsFinished()
                    videoInput?.markAsFinished()
                } else {
                    w.cancelWriting() // nothing was ever captured
                }
            }
            self.writer = nil
            self.videoStream = nil
            self.systemInput = nil
            self.micInput = nil
            self.videoInput = nil
            return w
        }
        let (working, final): (URL?, URL?) = queue.sync {
            let pair = (workingURL, finalURL)
            workingURL = nil
            finalURL = nil
            return pair
        }
        guard let writer else { return SaveResult() }
        if writer.status == .writing { await writer.finishWriting() }
        guard writer.status == .completed, let working, let final else {
            return SaveResult(error: writer.error ?? Self.failure("Nothing was captured, so no recording was saved."))
        }

        do {
            try await Mp4Exporter.export(from: working, to: final)
            try? FileManager.default.removeItem(at: working)
            return SaveResult(url: final)
        } catch {
            // Keep the raw recording rather than lose the meeting.
            try? FileManager.default.removeItem(at: final)
            let fallback = final.deletingPathExtension().appendingPathExtension("mov")
            do {
                try FileManager.default.moveItem(at: working, to: fallback)
                return SaveResult(url: fallback, note: "The recording could not be converted to .mp4 "
                    + "(\(error.localizedDescription)), so it was saved as a .mov instead: \(fallback.lastPathComponent).")
            } catch {
                return SaveResult(error: error)
            }
        }
    }

    /// Current loudness (0…1) of the system audio and the microphone; resets after reading.
    func takeLevels() -> (system: Float, mic: Float) {
        queue.sync {
            let levels = (systemLevel, micLevel)
            systemLevel = 0
            micLevel = 0
            return levels
        }
    }

    // MARK: Incoming media (all on `queue`)

    private func write(_ buffer: CMSampleBuffer, to input: AVAssetWriterInput?) {
        guard let writer, writer.status == .writing, !stopping, let input else { return }
        if !sessionStarted {
            writer.startSession(atSourceTime: buffer.presentationTimeStamp)
            sessionStarted = true
        }
        if input.isReadyForMoreMediaData {
            input.append(buffer)
        }
    }

    /// Microphone audio.
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        micLevel = max(micLevel, Self.peak(of: sampleBuffer))
        write(sampleBuffer, to: micInput)
    }

    /// Video frames.
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, Self.isCompleteFrame(sampleBuffer) else { return }
        write(sampleBuffer, to: videoInput)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async {
            guard !self.stopping, self.writer != nil else { return }
            self.onUnexpectedStop?(error)
        }
    }

    // MARK: Helpers

    /// Screen frames arrive even when nothing changed; only "complete" ones carry a picture.
    private static func isCompleteFrame(_ buffer: CMSampleBuffer) -> Bool {
        guard let array = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = array.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    static func peak(of buffer: CMSampleBuffer) -> Float {
        guard let format = buffer.formatDescription?.audioStreamBasicDescription,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32,
              let block = buffer.dataBuffer else { return 0 }
        var length = 0
        var pointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &length,
                                          totalLengthOut: nil, dataPointerOut: &pointer) == noErr,
              let pointer, length >= 4 else { return 0 }
        let count = length / 4
        return pointer.withMemoryRebound(to: Float.self, capacity: count) { samples in
            var peak: Float = 0
            var i = 0
            while i < count {
                peak = max(peak, abs(samples[i]))
                i += 4
            }
            return min(peak, 1)
        }
    }
}
