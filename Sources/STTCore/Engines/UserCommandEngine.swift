import Foundation

/// コマンドの雛形を引数に分ける。シェルは使わない
public enum CommandTemplate {
    public static func arguments(_ template: String, values: [String: String]) throws -> [String] {
        guard template.contains("{input}") else { throw ASRError.failed("コマンドに {input} がありません") }
        var words: [String] = []
        var word = ""
        var started = false
        var quote: Character?
        for character in template {
            if let open = quote {
                if character == open { quote = nil } else { word.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                started = true
            } else if character.isWhitespace {
                if started { words.append(word) }
                word = ""
                started = false
            } else {
                word.append(character)
                started = true
            }
        }
        guard quote == nil else { throw ASRError.failed("コマンドの引用符が閉じていません") }
        if started { words.append(word) }
        // 分割した後で置き換えるので、空白を含むパスも1つの引数になる
        return words.map { word in
            values.reduce(word) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
        }
    }
}

public struct UserCommandEngine: ASREngine {
    private let command: UserCommand
    private let locator: ToolLocator
    private let runner: CommandRunning

    public init(command: UserCommand, locator: ToolLocator, runner: CommandRunning) {
        self.command = command
        self.locator = locator
        self.runner = runner
    }

    public var id: String { "user:\(command.name)" }
    public var displayName: String { command.name }
    public func models() -> [String] { [command.model] }

    private func executable(_ first: String) -> URL? {
        if first.hasPrefix("/") || first.hasPrefix("~") {
            let path = (first as NSString).expandingTildeInPath
            return FileManager.default.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        return locator.executable(first)
    }

    public func status(model: String) async -> EngineStatus {
        do {
            let words = try CommandTemplate.arguments(command.template, values: [:])
            guard let first = words.first, executable(first) != nil else {
                return .missing("実行ファイルが見つかりません")
            }
            return .ready
        } catch {
            return .missing(error.localizedDescription)
        }
    }

    public func transcribe(audio: URL, model: String, workDirectory: URL, timeout: TimeInterval,
                           log: @escaping @Sendable (String) -> Void) async throws -> Transcript {
        let text = workDirectory.appendingPathComponent("result.txt")
        let json = workDirectory.appendingPathComponent("result.json")
        var words = try CommandTemplate.arguments(command.template, values: [
            "input": audio.path, "output_txt": text.path, "output_json": json.path,
        ])
        guard !words.isEmpty, let program = executable(words.removeFirst()) else {
            throw ASRError.notReady("実行ファイルが見つかりません")
        }
        let spec = CommandSpec(executable: program, arguments: words, currentDirectory: workDirectory, timeout: timeout)
        _ = try await execute(spec, runner: runner, log: log)
        if let data = try? Data(contentsOf: json) { return try MLXOutput.parse(data) }
        let content = (try? String(contentsOf: text, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !content.isEmpty else { throw ASRError.emptyResult }
        return Transcript(text: content, segments: [Segment(text: content)])
    }
}
