import AudioToolbox
import AVFoundation
import CoreAudio

/// Captures everything the Mac is playing, on whatever output device each app uses
/// (speakers, headphones, a monitor), using a Core Audio "process tap".
///
/// This is the same mechanism macOS lists under
/// System Settings → Privacy & Security → Screen & System Audio Recording → "System Audio Recording Only".
final class SystemAudioTap {
    struct TapError: LocalizedError {
        let step: String
        let code: OSStatus
        var errorDescription: String? { "System audio capture failed while \(step) (code \(code))." }
    }

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var formatDescription: CMAudioFormatDescription?
    private var format = AudioStreamBasicDescription()
    private let queue = DispatchQueue(label: "meetingrecorder.systemaudio")

    /// Called on a background queue with each chunk of sound and its loudest sample (0…1).
    var onAudio: ((CMSampleBuffer, Float) -> Void)?

    var isRunning: Bool { procID != nil }

    func start() throws {
        guard !isRunning else { return }

        // A stereo mix of every app's sound. Nothing is muted for the listener.
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.muteBehavior = .unmuted
        description.isPrivate = true
        description.name = "Meeting Recorder"

        var tap = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr else { throw TapError(step: "creating the audio tap", code: status) }
        tapID = tap

        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        status = AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format)
        guard status == noErr else { stop(); throw TapError(step: "reading the audio format", code: status) }
        status = CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &format, layoutSize: 0,
                                                layout: nil, magicCookieSize: 0, magicCookie: nil,
                                                extensions: nil, formatDescriptionOut: &formatDescription)
        guard status == noErr else { stop(); throw TapError(step: "describing the audio format", code: status) }

        // The tap is read through a private, invisible "aggregate device" that uses the
        // current output device as its clock.
        var aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Meeting Recorder Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        if let outputUID = Self.defaultOutputDeviceUID() {
            aggregate[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
            aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputUID]]
        }
        var device = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device)
        guard status == noErr else { stop(); throw TapError(step: "setting up the capture device", code: status) }
        deviceID = device

        var proc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { [weak self] _, input, inputTime, _, _ in
            self?.handle(input, time: inputTime)
        }
        guard status == noErr, let proc else { stop(); throw TapError(step: "connecting to the capture device", code: status) }
        procID = proc

        status = AudioDeviceStart(device, proc)
        guard status == noErr else { stop(); throw TapError(step: "starting system audio capture", code: status) }
    }

    func stop() {
        if deviceID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(deviceID, procID)
                AudioDeviceDestroyIOProcID(deviceID, procID)
            }
            AudioHardwareDestroyAggregateDevice(deviceID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        deviceID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }

    private func handle(_ input: UnsafePointer<AudioBufferList>, time: UnsafePointer<AudioTimeStamp>) {
        guard let formatDescription, format.mBytesPerFrame > 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = buffers.first, let data = first.mData, first.mDataByteSize > 0 else { return }
        let frames = Int(first.mDataByteSize) / Int(format.mBytesPerFrame)
        guard frames > 0 else { return }

        var peak: Float = 0
        if format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 {
            let count = Int(first.mDataByteSize) / 4
            let samples = data.assumingMemoryBound(to: Float.self)
            var i = 0
            while i < count { peak = max(peak, abs(samples[i])); i += 4 }
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(format.mSampleRate)),
            presentationTimeStamp: CMClockMakeHostTimeFromSystemUnits(time.pointee.mHostTime),
            decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
                                   makeDataReadyCallback: nil, refcon: nil, formatDescription: formatDescription,
                                   sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                   sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample) == noErr,
              let sample,
              CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: kCFAllocatorDefault,
                                                             blockBufferMemoryAllocator: kCFAllocatorDefault,
                                                             flags: 0, bufferList: input) == noErr
        else { return }
        onAudio?(sample, min(peak, 1))
    }

    private static func defaultOutputDeviceUID() -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        address.mSelector = kAudioDevicePropertyDeviceUID
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }
}
