import SwiftUI

@main
struct StitchApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Stitch", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 620)
                #if DEBUG
                .task { await DebugDriver.runIfRequested(model) }
                #endif
        }
        .defaultSize(width: 1280, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Videos…") { model.chooseFiles() }.keyboardShortcut("o")
            }
            CommandGroup(after: .newItem) {
                Button("Export…") { model.isExporting = true }.keyboardShortcut("e").disabled(!model.isReady)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }.keyboardShortcut("z").disabled(!model.canUndo)
                Button("Redo") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
            }
            CommandMenu("Playback") {
                Button("Play or Pause") { model.togglePlay() }.keyboardShortcut(.space, modifiers: [])
                Button("Next Clip") { model.step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                Button("Previous Clip") { model.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                Divider()
                Button("Preview Clip") { model.previewMode = .clip }.keyboardShortcut("1")
                Button("Preview Group") { model.previewMode = .group }.keyboardShortcut("2")
                Button("Preview Full Sequence") { model.previewMode = .sequence }.keyboardShortcut("3")
            }
        }
    }
}
