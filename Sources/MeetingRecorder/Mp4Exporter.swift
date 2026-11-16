import AVFoundation

/// Turns the recorder's working file into the final .mp4.
///
/// The working file keeps the microphone and the Mac's sound on two separate audio
/// tracks. Many programs, transcription services included, read only the first
/// audio track of a file, so the .mp4 carries a single track with both mixed in.
/// Video, if any, is copied across untouched (no quality loss, quick).
enum Mp4Exporter {
    struct ExportError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func export(from source: URL, to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else { throw ExportError(message: "The recording contains no audio.") }

        try? FileManager.default.removeItem(at: destination)
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)

        // Audio: every audio track mixed into one stereo AAC track.
        let mixOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        let mix = AVMutableAudioMix()
        mix.inputParameters = audioTracks.map { track in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.setVolume(0.8, at: .zero) // headroom so two loud sources don't clip when added
            return parameters
        }
        mixOutput.audioMix = mix
        guard reader.canAdd(mixOutput) else { throw ExportError(message: "The audio could not be read for mixing.") }
        reader.add(mixOutput)
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
        ])
        guard writer.canAdd(audioInput) else { throw ExportError(message: "The audio could not be written.") }
        writer.add(audioInput)

        // Video: copied as is.
        var videoPair: (AVAssetReaderTrackOutput, AVAssetWriterInput)?
        if let video = videoTracks.first {
            let output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
            let hints = try await video.load(.formatDescriptions)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: hints.first)
            guard reader.canAdd(output), writer.canAdd(input) else {
                throw ExportError(message: "The video could not be copied into an .mp4.")
            }
            reader.add(output)
            writer.add(input)
            videoPair = (output, input)
        }

        guard reader.startReading() else {
            throw reader.error ?? ExportError(message: "The recording could not be read.")
        }
        guard writer.startWriting() else {
            throw writer.error ?? ExportError(message: "The .mp4 file could not be created.")
        }
        writer.startSession(atSourceTime: .zero)

        let group = DispatchGroup()
        func pump(_ output: AVAssetReaderOutput, into input: AVAssetWriterInput, label: String) {
            group.enter()
            let queue = DispatchQueue(label: "meetingrecorder.export." + label)
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData {
                    guard let sample = output.copyNextSampleBuffer(), input.append(sample) else {
                        input.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }
        }
        pump(mixOutput, into: audioInput, label: "audio")
        if let (output, input) = videoPair { pump(output, into: input, label: "video") }

        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            group.notify(queue: .global()) { done.resume() }
        }

        if reader.status == .failed {
            writer.cancelWriting()
            throw reader.error ?? ExportError(message: "Reading the recording failed part-way.")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? ExportError(message: "The .mp4 file could not be finished.")
        }
    }
}
