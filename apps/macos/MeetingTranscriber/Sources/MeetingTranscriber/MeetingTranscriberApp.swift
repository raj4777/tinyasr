import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.windows.forEach { $0.delegate = self }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model?.confirmClose() ?? true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        (model?.confirmClose() ?? true) ? .terminateNow : .terminateCancel
    }
}

@main
struct MeetingTranscriberApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Meeting Transcriber") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1100, minHeight: 720)
                .onAppear { delegate.model = model }
        }
        .commands {
            CommandGroup(replacing: .saveItem) {
                Button("Save") { model.saveMeeting() }.keyboardShortcut("s")
                Button("Save As…") { model.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
            }
            CommandGroup(after: .saveItem) {
                Button("Export Transcript…") { model.exportTranscript() }
                Button("Export Audio…") { model.exportAudio() }
            }
            CommandGroup(replacing: .newItem) {
                Button("Open…") { model.openTranscript() }.keyboardShortcut("o")
                Button("Import Audio or Video…") { model.importPanel() }.keyboardShortcut("i")
            }
            CommandGroup(after: .undoRedo) {
                Button("Find & Replace…") { model.showFind = true }.keyboardShortcut("f")
            }
            CommandMenu("Meeting") {
                Button("Re-transcribe…") { model.showRetranscribe = true }
                Button("Settings…") { model.showSettings = true }.keyboardShortcut(",")
                Button(model.micEnabled ? "Turn Microphone Off" : "Turn Microphone On") {
                    model.setMicEnabled(!model.micEnabled)
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            }
        }
        MenuBarExtra("Meetings", systemImage: model.isRecording ? "record.circle" : "waveform") {
            MenuBarView()
                .environmentObject(model)
        }
        Settings {
            SettingsSheet().environmentObject(model)
        }
    }
}
