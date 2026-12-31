import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        if model.isRecording {
            let alert = NSAlert()
            alert.messageText = "A recording is in progress."
            alert.informativeText = "Stopping saves the audio and makes the transcript before quitting."
            alert.addButton(withTitle: "Stop and Quit")
            alert.addButton(withTitle: "Keep Recording")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
            Task { @MainActor in
                await model.stop()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return model.confirmClose() ? .terminateNow : .terminateCancel
    }
}

@main
struct MeetingTranscriberApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Meeting Transcriber", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 860, minHeight: 560)
                .onAppear { delegate.model = model }
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Recording") { model.selectMeeting(nil) }.keyboardShortcut("n").disabled(model.busy)
                Button("Open…") { model.openTranscript() }.keyboardShortcut("o").disabled(model.busy)
                Button("Import Audio or Video…") { model.importPanel() }.keyboardShortcut("i").disabled(model.busy || !model.modelsReady)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { model.saveMeeting() }.keyboardShortcut("s").disabled(model.selectedMeeting == nil || model.busy)
                Button("Export Transcript…") { model.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(model.selectedMeeting == nil)
                Button("Export Audio…") { model.exportAudio() }.disabled(model.selectedMeeting == nil)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }.keyboardShortcut("z").disabled(model.undoStack.isEmpty || model.busy)
                Button("Redo") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(model.redoStack.isEmpty || model.busy)
            }
            CommandGroup(after: .pasteboard) {
                Button("Copy Whole Transcript") { model.copyTranscript() }.keyboardShortcut("c", modifiers: [.command, .shift]).disabled(model.selectedMeeting == nil)
                Button("Find & Replace…") { model.showFind = true }.keyboardShortcut("f").disabled(model.selectedMeeting == nil || model.busy)
            }
            CommandMenu("Meeting") {
                Button("Play or Pause") { model.playback.toggle() }.keyboardShortcut("p", modifiers: [.command, .option])
                Button("Back 5 Seconds") { model.playback.replayBackFive() }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Button("Previous Line") { model.prevSegment() }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Next Line") { model.nextSegment() }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
                Divider()
                Button("Re-transcribe…") { model.showRetranscribe = true }.disabled(model.selectedMeeting == nil || model.busy)
                Button(model.micEnabled ? "Turn Microphone Off" : "Turn Microphone On") {
                    model.setMicEnabled(!model.micEnabled)
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            }
        }
        MenuBarExtra("Meeting Transcriber", systemImage: model.isRecording ? "record.circle" : "waveform") {
            MenuBarView().environmentObject(model)
        }
        Settings {
            SettingsView().environmentObject(model)
        }
    }
}
