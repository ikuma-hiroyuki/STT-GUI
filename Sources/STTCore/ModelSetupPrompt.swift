import Darwin
import Foundation

public struct SystemInfo: Equatable, Sendable {
    public var osVersion: String
    public var chip: String
    public var memoryGB: Int

    public init(osVersion: String, chip: String, memoryGB: Int) {
        self.osVersion = osVersion
        self.chip = chip
        self.memoryGB = memoryGB
    }

    public static func current() -> SystemInfo {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return SystemInfo(
            osVersion: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            chip: String(cString: buffer),
            memoryGB: Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824))
    }
}

/// AIに貼り付けて、音声認識モデルの調査と導入を頼むための指示文
public enum ModelSetupPrompt {
    public static func text(system: SystemInfo) -> String {
        """
        私のMacで、日本語の音声・動画を手元で(外部に送らずに)文字起こしするための音声認識モデルを導入したいです。

        ## このMacの環境
        - macOS \(system.osVersion)
        - CPU: \(system.chip)
        - メモリ: \(system.memoryGB)GB

        ## 依頼1: 実行時点で最適なモデルを調べる
        - まず今日の日付(実行時点)を確認してください。あなたの学習データの知識だけで答えず、Webを検索して最新の情報を調べてください。
        - 条件: 日本語の精度が高いこと、専門用語を含む長い音声(1本数分から1時間程度)を扱えること、このMacのメモリで動くこと、手元だけで動くこと、利用条件(ライセンス)に問題がないこと。
        - 候補を3つまで比べ、最もよいものを1つ選んでください。選んだ理由と出典(URLと日付)を示してください。公開されている評価が日本語のものでない場合は、そう明記してください。

        ## 使うアプリが対応する実行方式(この中から動くものを選ぶ)
        - mlx-audio(Python)で動くモデル。例: Qwen3-ASR のMLX版
        - mlx-whisper(Python)で動くモデル。例: Whisper のMLX版
        - SenseVoice のGGUFモデル(transcribe.cpp で作った実行ファイルを使う)
        - 上記以外は、コマンドで「入力の音声ファイル → 出力のテキストかJSON」を実行できるもの(ユーザー登録のコマンドとして使う)
        - アプリには Apple Speech(macOS内蔵)もあるので、それより明らかによい場合に導入を勧めてください。

        ## 依頼2: 一般的な場所に保存する手順を示す
        - モデルは Hugging Face の標準のキャッシュ `~/.cache/huggingface` に保存してください(アプリが自動で見つけます)。環境変数 HF_HOME を変えている場合は、その内容も確認してください。
        - 必要な Python の環境は、再起動で消える一時フォルダ(/tmp や /private/tmp)を避けて、残る場所に作ってください。
        - 手順は、コマンドを1つずつ、何をするかの説明をつけて示してください。ダウンロードする容量と必要な空き容量も書いてください。
        - 最後に、短い日本語の音声で動作を確かめる方法を示してください。

        ## 進め方
        - インストールやダウンロードを実行する前に、選んだモデル、保存先、容量を示して、私の確認を取ってください。
        - 公式の配布元だけを使ってください。
        """
    }
}
