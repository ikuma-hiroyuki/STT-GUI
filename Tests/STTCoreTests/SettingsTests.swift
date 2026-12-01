import Foundation
import Testing
@testable import STTCore

private let defaultQwen = ModelRef(engine: "qwen", model: "mlx-community/Qwen3-ASR-1.7B-8bit")

private struct StubEngine: ASREngine {
    let id: String
    let displayName = "stub"
    let result: EngineStatus
    func models() -> [String] { ["m"] }
    func status(model: String) async -> EngineStatus { result }
    func transcribe(audio: URL, model: String, workDirectory: URL, timeout: TimeInterval,
                    log: @escaping @Sendable (String) -> Void) async throws -> Transcript { throw ASRError.emptyResult }
}

@Suite struct SettingsTests {
    private func store() throws -> SettingsStore {
        SettingsStore(url: try makeTempDir().appendingPathComponent("sub/settings.json"))
    }

    @Test func 初回の既定はQwen() throws {
        let s = try store().load()
        #expect(s.asr == defaultQwen)
        #expect(s.proofreader == nil)
        #expect(s.proofreadInitialized == false)
    }

    @Test func 保存して読み戻せる() throws {
        let store = try store()
        var s = AppSettings()
        s.inputFolder = "/in"
        s.proofreader = ModelRef(engine: "codex", model: "g")
        s.overrides.values["python"] = "/p"
        s.userCommands = [UserCommand(name: "n", model: "m", template: "t {input}")]
        s.proofreadInitialized = true
        try store.save(s)
        #expect(store.load() == s)
    }

    private func load(_ json: String) throws -> AppSettings {
        SettingsStore(url: try touch(try makeTempDir(), "settings.json", json)).load()
    }

    @Test func 新しい項目がない古い設定は校正と構成が同じかで決める() throws {
        let same = try load(#"{"proofreader":{"engine":"codex","model":"g"},"structurer":{"engine":"codex","model":"g"}}"#)
        #expect(same.proofreader?.model == "g")
        #expect(same.proofreaderEffort == nil && same.structurerEffort == nil)
        #expect(same.usesSameStructure)
        let different = try load(#"{"proofreader":{"engine":"codex","model":"g"},"structurer":{"engine":"claude","model":"s"}}"#)
        #expect(!different.usesSameStructure)
    }

    @Test func 同じ設定なら構成は校正に追従する() throws {
        var s = try load(#"{"proofreader":{"engine":"codex","model":"g"},"structurer":{"engine":"codex","model":"g"}}"#)
        // 校正を別のAIに変えても、追従し続ける
        s.proofreader = ModelRef(engine: "claude", model: "sonnet")
        s.proofreaderEffort = "high"
        s.syncStructure()
        #expect(s.structurer == s.proofreader)
        #expect(s.structurerEffort == "high")
    }

    @Test func 校正がない間の構成の設定は後から校正を選んでも置き換えない() {
        var s = AppSettings()
        s.proofreader = ModelRef(engine: "codex", model: "g")
        s.syncStructure()
        // 校正を「なし」にして、構成を別の AI にする
        s.proofreader = nil
        s.syncStructure()
        s.structurer = ModelRef(engine: "claude", model: "sonnet")
        s.structurerEffort = "high"
        s.syncStructure()
        s.proofreader = ModelRef(engine: "codex", model: "g")
        s.proofreaderEffort = "low"
        s.syncStructure()
        #expect(!s.usesSameStructure)
        #expect(s.structurer == ModelRef(engine: "claude", model: "sonnet"))
        #expect(s.structurerEffort == "high")
    }

    @Test func どちらも未設定なら同じ設定のまま() {
        var s = AppSettings()
        s.syncStructure()
        s.proofreader = ModelRef(engine: "codex", model: "g")
        s.syncStructure()
        #expect(s.usesSameStructure)
        #expect(s.structurer == s.proofreader)
    }

    @Test func 校正がなしなら構成を消さない() {
        var s = AppSettings()
        s.structurer = ModelRef(engine: "codex", model: "g")
        s.structurerEffort = "low"
        #expect(!s.usesSameStructure)
        s.syncStructure()
        #expect(s.structurer?.model == "g")
        #expect(s.structurerEffort == "low")
    }

    @Test func 別の設定にした状態は保存して読み戻せる() throws {
        let store = try store()
        var s = AppSettings()
        s.structureSameAsProofread = false
        s.proofreaderEffort = "low"
        s.structurerEffort = "high"
        try store.save(s)
        #expect(store.load() == s)
    }

    @Test func 壊れた設定は既定になる() throws {
        let url = try touch(try makeTempDir(), "settings.json", "{")
        #expect(SettingsStore(url: url).load() == AppSettings())
    }

    @Test func 知らないキーや欠けたキーがあっても読める() throws {
        let url = try touch(try makeTempDir(), "settings.json", #"{"inputFolder":"/in","future":1}"#)
        let s = SettingsStore(url: url).load()
        #expect(s.inputFolder == "/in")
        #expect(s.asr == defaultQwen)
    }

    @Test func 使えないエンジンはQwenに戻り使えるものは残る() async {
        let registry = EngineRegistry(engines: [
            StubEngine(id: "qwen", result: .ready), StubEngine(id: "ok", result: .ready),
            StubEngine(id: "ng", result: .missing("x")),
        ])
        #expect(await registry.resolve(ModelRef(engine: "ok", model: "m")) == ModelRef(engine: "ok", model: "m"))
        #expect(await registry.resolve(ModelRef(engine: "ng", model: "m")) == defaultQwen)
        #expect(await registry.resolve(ModelRef(engine: "gone", model: "m")) == defaultQwen)
    }

    @Test func 保存した既定のモデルは未選択にする() throws {
        let s = try load(#"{"proofreader":{"engine":"claude","model":"default"},"structurer":{"engine":"agy","model":"default"},"asr":{"engine":"qwen","model":"m"}}"#)
        #expect(s.proofreader == ModelRef(engine: "claude", model: ""))
        #expect(s.structurer == ModelRef(engine: "agy", model: ""))
        #expect(!s.usesSameStructure)
    }
}
