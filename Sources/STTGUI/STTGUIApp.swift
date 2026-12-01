import AppKit
import STTCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        // 窓を閉じた後の保存が続いていなければ、すぐに尋ねる
        var confirmed = false
        if !model.editing.isEmpty && ResultSaves.isEmpty {
            guard Self.confirmQuit(model.editing.count) else { return .terminateCancel }
            confirmed = true
        }
        Task { @MainActor in
            await ResultSaves.waitAll()
            if !confirmed && !model.editing.isEmpty && !Self.confirmQuit(model.editing.count) {
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            await model.stopAndWait()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// 保存していない完成品の直しを捨てて終了するか
    @MainActor
    private static func confirmQuit(_ count: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = "保存していない完成品の直しがあります(\(count)件)"
        alert.informativeText = "終了すると、直した内容は失われます。保存するには、キャンセルして結果の窓で「保存」を押してください。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "キャンセル")
        alert.addButton(withTitle: "保存せずに終了")
        return alert.runModal() == .alertSecondButtonReturn
    }
}

@main
struct STTGUIApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("STT-GUI", id: "main") {
            ContentView(model: model)
                .onAppear { delegate.model = model }
        }
        WindowGroup("結果", id: "result", for: ResultRef.self) { $ref in
            if let ref {
                ResultWindow(model: model, ref: ref)
            } else {
                Text("開く項目が分かりません").padding()
            }
        }
        Window("学習材料", id: "learning") {
            LearningWindow(model: model)
        }
        .defaultSize(width: 940, height: 560)
    }
}
