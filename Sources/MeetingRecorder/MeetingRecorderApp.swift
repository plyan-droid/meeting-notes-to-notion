import SwiftUI

@main
struct MeetingRecorderApp: App {
    @StateObject private var model = RecorderModel()

    var body: some Scene {
        Window("Meeting Recorder", id: "main") {
            ContentView()
                .environmentObject(model)
        }
        .windowResizability(.contentMinSize)

        // A red dot and timer in the menu bar for as long as a recording is running.
        MenuBarExtra(isInserted: .constant(model.isRecording)) {
            Text("Recording · \(model.elapsedText)")
            Button("Stop recording", action: model.toggle)
        } label: {
            Label(model.elapsedText, systemImage: "record.circle.fill")
                .labelStyle(.titleAndIcon)
        }
    }
}
