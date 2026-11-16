import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: RecorderModel

    var body: some View {
        VStack(spacing: 0) {
            recorder
                .padding(24)
            Divider()
            library
        }
        .frame(minWidth: 520, minHeight: 620)
        .confirmationDialog(
            "Delete “\(model.pendingDelete?.name ?? "")”?",
            isPresented: Binding(get: { model.pendingDelete != nil }, set: { if !$0 { model.pendingDelete = nil } })
        ) {
            Button("Move to Trash", role: .destructive) {
                if let recording = model.pendingDelete { model.delete(recording) }
                model.pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { model.pendingDelete = nil }
        } message: {
            Text("The recording moves to the Trash. Empty the Trash to remove it for good.")
        }
    }

    // MARK: Recorder

    private var recorder: some View {
        VStack(spacing: 18) {
            if model.isRecording {
                recordingStatus
            } else {
                setup
            }

            Button(action: model.toggle) {
                HStack(spacing: 8) {
                    Image(systemName: model.isRecording ? "stop.fill" : "record.circle")
                    Text(model.isFinishing ? "Saving as .mp4…" : (model.isRecording ? "Stop recording" : "Start recording"))
                }
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(model.isRecording ? .gray : .red)
            .disabled(model.isBusy)
            .keyboardShortcut("r", modifiers: [.command])

            if let message = model.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }

            Label("You are responsible for telling everyone in the meeting that it is being recorded, "
                  + "and for getting any consent the law or your workplace requires.",
                  systemImage: "person.2.badge.gearshape")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Meeting title (optional)", text: $model.title)
                .textFieldStyle(.roundedBorder)

            Picker("Record", selection: $model.mode) {
                ForEach(RecordingMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            if model.mode == .videoAndAudio {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Filming: \(model.videoSourceText)")
                        Text("For a Slack Huddle, pick the huddle window or the screen it is on.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu("Choose…") {
                        Button("Pick a window or screen…", action: model.chooseVideoSource)
                        Button("Whole main screen", action: model.useWholeScreen)
                    }
                    .fixedSize()
                }
            }

            soundCheck
        }
    }

    /// Lets the user confirm, before recording, that both sound sources are being heard.
    private var soundCheck: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Sound check").font(.subheadline.weight(.semibold))
                Spacer()
                Button(model.isChecking ? "Stop check" : "Check sound", action: model.toggleSoundCheck)
                    .disabled(model.isBusy)
            }
            if model.isChecking {
                meters
            } else {
                Text("Recordings capture your microphone and everything your Mac plays, on speakers or "
                     + "headphones. Press Check sound, then speak and play something to see both meters move.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    private var meters: some View {
        VStack(alignment: .leading, spacing: 10) {
            LevelRow(label: "Your microphone", level: model.micLevel, heard: model.heardMic)
            LevelRow(label: "Your Mac's sound", level: model.systemLevel, heard: model.heardSystem)
            Text("Microphone in use: \(model.microphoneName). To use another, change it in System Settings → Sound → Input.")
                .font(.footnote).foregroundStyle(.secondary)
            if !model.heardSystem {
                Text("“Your Mac's sound” is the other participants. If it stays silent while sound is playing, "
                     + "open System Settings → Privacy & Security → Screen & System Audio Recording and switch on "
                     + "Meeting Recorder under “System Audio Recording Only”.")
                    .font(.footnote).foregroundStyle(.orange)
            }
        }
    }

    private var recordingStatus: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                PulsingDot()
                Text("Recording")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.red)
                Spacer()
                Text(model.elapsedText)
                    .font(.system(.title, design: .monospaced))
            }
            meters
            if model.mode == .videoAndAudio {
                Text("Filming: \(model.videoSourceText)")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.red.opacity(0.5)))
    }

    // MARK: Library

    private var library: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Recordings").font(.headline)
                if let free = model.freeSpace {
                    Text("· \(free) free on this Mac").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open folder", action: Library.openFolder)
                    .buttonStyle(.link)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)

            if model.recordings.isEmpty {
                Text("No recordings yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.recordings) { recording in
                    HStack(spacing: 12) {
                        Image(systemName: recording.hasVideo ? "video.fill" : "waveform")
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(recording.name).lineLimit(1)
                            Text("\(recording.date.formatted(date: .abbreviated, time: .shortened)) · \(recording.sizeText)")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { NSWorkspace.shared.open(recording.url) } label: {
                            Image(systemName: "play.fill")
                        }
                        .help("Play")
                        Button { Library.showInFinder(recording) } label: {
                            Image(systemName: "folder")
                        }
                        .help("Show in Finder")
                        Button { model.pendingDelete = recording } label: {
                            Image(systemName: "trash")
                        }
                        .help("Delete")
                    }
                    .buttonStyle(.borderless)
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
        }
        .frame(maxHeight: .infinity)
    }
}

private struct LevelRow: View {
    let label: String
    let level: Float
    let heard: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(label).frame(width: 130, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(.green)
                        .frame(width: geo.size.width * CGFloat(min(1, sqrt(max(0, level)))))
                        .animation(.linear(duration: 0.2), value: level)
                }
            }
            .frame(height: 6)
            Text(heard ? "Sound detected" : "Silent so far")
                .font(.footnote)
                .foregroundStyle(heard ? Color.secondary : Color.orange)
                .frame(width: 100, alignment: .trailing)
        }
    }
}

private struct PulsingDot: View {
    var body: some View {
        // Driven by the clock rather than stored state, so it needs no extra build tools.
        TimelineView(.animation(minimumInterval: 0.05)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
            Circle().fill(.red).frame(width: 14, height: 14)
                .opacity(0.3 + 0.7 * abs(cos(phase * .pi)))
        }
    }
}
