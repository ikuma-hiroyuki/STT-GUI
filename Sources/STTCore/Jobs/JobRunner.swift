import Foundation

public enum ItemPhase: Equatable, Sendable {
    case pending
    case running(String)
    case done
    case doneWithoutOCR
    case failed(String)
}

public enum StepOutcome: Equatable, Sendable { case skipped, done, doneWithoutOCR }

public struct JobProgress: Equatable, Sendable {
    public var total = 0
    public var done = 0
    public var failed = 0
    public var current: String?
    public var currentStartedAt: Date?
    public var estimatedRemaining: TimeInterval?

    public init(total: Int = 0) {
        self.total = total
    }
}

public enum JobEvent: Sendable {
    case item(String, Stage, ItemPhase)
    case progress(JobProgress)
    case log(String)
}

/// 残りの項目を続けても同じ理由で失敗するエラー
public protocol HaltingError: Error {
    var haltsBatch: Bool { get }
}

/// 項目を1件ずつ実行する。停止は呼び出し元の Task をキャンセルする
public actor JobRunner {
    public init() {}

    /// 成功した項目(飛ばした項目を含む)のタイトルを返す
    @discardableResult
    public func run(items: [MediaItem], stage: Stage, emit: @escaping @Sendable (JobEvent) -> Void,
                    step: @escaping @Sendable (MediaItem) async throws -> StepOutcome) async -> [String] {
        // 実行中だけアイドルスリープを抑える(画面のスリープは抑えない)
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "文字起こしと後処理を実行中")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        var progress = JobProgress(total: items.count)
        var spent: TimeInterval = 0
        var processed = 0
        var succeeded: [String] = []
        emit(.progress(progress))

        for item in items {
            if Task.isCancelled { break }
            let started = Date()
            progress.current = item.title
            progress.currentStartedAt = started
            emit(.item(item.title, stage, .running("処理中")))
            emit(.progress(progress))

            var halt = false
            do {
                let outcome = try await step(item)
                progress.done += 1
                succeeded.append(item.title)
                if outcome != .skipped {
                    processed += 1
                    spent += Date().timeIntervalSince(started)
                }
                emit(.item(item.title, stage, outcome == .doneWithoutOCR ? .doneWithoutOCR : .done))
            } catch {
                if error is CancellationError || Task.isCancelled {
                    emit(.item(item.title, stage, .pending))
                    break
                }
                progress.failed += 1
                emit(.item(item.title, stage, .failed(error.localizedDescription)))
                emit(.log("失敗: \(item.title): \(error.localizedDescription)"))
                if (error as? HaltingError)?.haltsBatch == true {
                    emit(.log("残りの項目は実行せずに停止します。原因を解消してから、もう一度開始してください。"))
                    halt = true
                }
            }
            let remaining = progress.total - progress.done - progress.failed
            progress.estimatedRemaining = processed > 0 ? spent / Double(processed) * Double(remaining) : nil
            emit(.progress(progress))
            if halt { break }
        }

        progress.current = nil
        progress.currentStartedAt = nil
        emit(.progress(progress))
        return succeeded
    }
}
