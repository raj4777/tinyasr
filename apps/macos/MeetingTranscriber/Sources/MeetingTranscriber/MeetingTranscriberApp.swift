import SwiftUI

@main
struct MeetingTranscriberApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Meeting Transcriber") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 620)
        }
        MenuBarExtra("Meetings", systemImage: model.isRecording ? "record.circle" : "waveform") {
            MenuBarView()
                .environmentObject(model)
        }
    }
}
