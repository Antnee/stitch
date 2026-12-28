#if DEBUG
import AppKit
import AVFoundation
import StitchCore

/// Drives the real window with synthetic mouse events and prints what happened. Debug builds only:
///   STITCH_UI_CHECK=<folder of demo clips> STITCH_UI_OUT=<folder for screenshots> STITCH_STORE=<scratch folder>
///   STITCH_UI_PART=play, export (with STITCH_EXPORT_TO=<file>), open (no screenshots) or drag. They can run at once.
@MainActor enum DebugDriver {
    static var viewport = CGRect.zero
    static var locate: (DragItem) -> CGRect? = { _ in nil }

    static func runIfRequested(_ model: AppModel) async {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment["STITCH_UI_CHECK"], let output = environment["STITCH_UI_OUT"] else { return }
        NSApp.setActivationPolicy(.regular)
        func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        func order() -> String {
            model.arrangement.groups.map { $0.clips.map { model.clip($0)?.name ?? "?" }.joined(separator: "-") }.joined(separator: " | ")
        }
        func id(_ name: String) -> String { model.clips.values.first { $0.clip.name == name }!.clip.id }
        func snapshot(_ name: String) {
            guard let view = NSApp.windows.first(where: { $0.isVisible })?.contentView?.superview,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return print("no window") }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(output)/\(name).png"))
        }
        func post(_ type: NSEvent.EventType, _ point: CGPoint) {
            guard let window = NSApp.windows.first(where: { $0.isVisible }), let content = window.contentView else { return }
            let location = CGPoint(x: viewport.minX + point.x, y: content.bounds.height - viewport.minY - point.y)
            let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            NSApp.postEvent(event, atStart: false)
        }
        func drag(from a: CGPoint, to b: CGPoint, shot: String? = nil) async {
            post(.leftMouseDown, a)
            for i in 1...12 {
                await pause(0.02)
                post(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * CGFloat(i) / 12, y: a.y + (b.y - a.y) * CGFloat(i) / 12))
            }
            await pause(0.15)
            if let shot { snapshot(shot) }
            post(.leftMouseUp, b)
            await pause(0.5)
        }
        func tile(_ name: String, _ x: CGFloat = 0.5) -> CGPoint {
            let frame = locate(.clip(id(name)))!
            return CGPoint(x: frame.minX + frame.width * x, y: frame.midY)
        }

        NSApp.activate(ignoringOtherApps: true)
        model.player.isMuted = true
        /// Prints names and numbers only, so it is safe to run on private clips.
        func checkOpenOnly() async {
            print("opened        ", order())
            model.previewMode = .sequence
            await pause(1)
            model.play(model.arrangement.sequence[0])
            await pause(3)
            print("playing        rate \(model.player.rate) at \(String(format: "%.1f", model.player.currentTime().seconds)) s of \(String(format: "%.1f", model.player.currentItem?.duration.seconds ?? 0)) s, status \(model.player.currentItem?.status.rawValue ?? -1), error \(model.previewError ?? "none")")
        }

        func checkExport() async {
            model.isExporting = true
            await pause(0.8)
            guard let sheet = NSApp.windows.compactMap(\.attachedSheet).first, let view = sheet.contentView?.superview else { return print("no sheet") }
            func shot(_ name: String) {
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(output)/\(name).png"))
            }
            shot("7-export")
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            NSApp.postEvent(key, atStart: false)
            let path = environment["STITCH_EXPORT_TO"] ?? ""
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: path) { await pause(0.1) }
            await pause(0.5)
            print("exported       \(FileManager.default.fileExists(atPath: path))")
            shot("8-export-done")
        }

        func checkPlayback() async {
            model.playJoin(into: id("01"))
            await pause(1.2)
            let during = model.player.rate
            await pause(3)
            print("join preview   rate \(during) then \(model.player.rate), stopped at \(String(format: "%.2f", model.player.currentTime().seconds)) s")

            model.previewMode = .sequence
            await pause(0.8)
            model.play(model.arrangement.sequence[0])
            var seen: [String] = []
            for _ in 0..<70 {
                await pause(0.1)
                if let name = model.playingClip.flatMap({ model.clip($0)?.name }), seen.last != name { seen.append(name) }
            }
            print("sequence plays", seen.joined(separator: ", "), "item status \(model.player.currentItem?.status.rawValue ?? -1)")
            snapshot("6-sequence")
            model.player.pause()
        }

        model.open([URL(fileURLWithPath: folder)])
        for _ in 0..<200 where !model.isReady { await pause(0.05) }
        await pause(0.8)
        defer { fflush(stdout); NSApp.terminate(nil) }
        if environment["STITCH_UI_PART"] == "play" { return await checkPlayback() }
        if environment["STITCH_UI_PART"] == "export" { return await checkExport() }
        if environment["STITCH_UI_PART"] == "open" { return await checkOpenOnly() }
        if let window = NSApp.windows.first(where: { $0.isVisible }) {
            window.makeKeyAndOrderFront(nil)
            await pause(0.3)
            print("active \(NSApp.isActive) key \(window.isKeyWindow) viewport \(viewport) content \(window.contentView!.frame) window \(window.frame)")
        }
        print("opened        ", order())
        snapshot("1-opened")

        await drag(from: tile("07"), to: tile("11", 0.8), shot: "2-dragging-clip")
        print("07 after 11   ", order())
        snapshot("3-dropped")
        model.undo()
        await pause(0.5)
        print("undo          ", order())

        let groupA = model.arrangement.groupContaining(id("07"))!
        let cardA = locate(.group(groupA.id))!
        await drag(from: tile("02"), to: CGPoint(x: cardA.maxX + 13, y: cardA.midY), shot: "4-dragging-out")
        print("02 pulled out ", order())

        let groupB = model.arrangement.groupContaining(id("09"))!
        let cardB = locate(.group(groupB.id))!, first = locate(.group(model.arrangement.groups[0].id))!
        await drag(from: CGPoint(x: cardB.minX + 40, y: cardB.minY + 17), to: CGPoint(x: first.minX + 4, y: first.midY), shot: "5-dragging-group")
        print("group 09 first", order())

        post(.leftMouseDown, tile("01")); post(.leftMouseUp, tile("01"))
        await pause(0.4)
        print("click selects ", model.clip(model.selectedClip ?? "")?.name ?? "none")
    }
}
#endif
