import Foundation
import Observation
import AVFoundation

enum EngineVerification: Equatable {
    case unconfigured
    case verified
    case failed(String)

    var label: String {
        switch self {
        case .unconfigured: "未配置"
        case .verified: "已验证"
        case .failed(let message): message
        }
    }
}

/// 翻译能力装配：凭证（`settings.sqlite` 的 kv 表）+ Provider + 选定引擎。
@Observable
@MainActor
final class TranslationService {

    private(set) var credentials: [TranslationEngineID: TranslateCredentials] = [:]
    private(set) var verification: [TranslationEngineID: EngineVerification] = [:]

    var activeEngine: TranslationEngineID {
        didSet { engineDidChange?(activeEngine) }
    }

    @ObservationIgnored var engineDidChange: ((TranslationEngineID) -> Void)?

    private let speech = SpeechService()
    private let database: AppDatabase

    init(database: AppDatabase, activeEngine: TranslationEngineID) {
        self.database = database
        self.activeEngine = activeEngine
        for engine in TranslationEngineID.allCases {
            let loaded = Self.load(engine: engine, from: database)
            credentials[engine] = loaded
            verification[engine] = .unconfigured
        }
    }

    var speechService: SpeechService { speech }

    var isConfigured: Bool {
        credentials[activeEngine]?.isConfigured == true
    }

    func credentials(for engine: TranslationEngineID) -> TranslateCredentials {
        credentials[engine] ?? TranslateCredentials()
    }

    func verificationStatus(for engine: TranslationEngineID) -> EngineVerification {
        verification[engine] ?? .unconfigured
    }

    func save(credentials newValue: TranslateCredentials, for engine: TranslationEngineID) {
        credentials[engine] = newValue
        persist(newValue, engine: engine)
        verification[engine] = .unconfigured
    }

    func provider(for engine: TranslationEngineID) -> (any TranslationProvider)? {
        let config = credentials(for: engine)
        guard config.isConfigured else { return nil }
        switch engine {
        case .baidu: return BaiduProvider(credentials: config)
        case .youdao: return YoudaoProvider(credentials: config)
        }
    }

    func translate(_ text: String, from: String = "auto", to: String) async throws -> TranslationResult {
        guard let provider = provider(for: activeEngine) else { throw TranslationError.notConfigured }
        return try await provider.translate(text, from: from, to: to)
    }

    /// 测试连接：用短文本验证凭证。
    func verify(_ engine: TranslationEngineID) async -> EngineVerification {
        let config = credentials(for: engine)
        guard config.isConfigured else {
            verification[engine] = .unconfigured
            return .unconfigured
        }

        let provider: any TranslationProvider = engine == .baidu
            ? BaiduProvider(credentials: config)
            : YoudaoProvider(credentials: config)

        do {
            _ = try await provider.translate("hello", from: "en", to: engine == .baidu ? "zh" : "zh-CHS")
            verification[engine] = .verified
            // 最后验证成功的作为默认引擎
            activeEngine = engine
            return .verified
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "连接失败"
            verification[engine] = .failed(message)
            return .failed(message)
        }
    }

    // MARK: 凭证持久化（settings.sqlite）

    static func credentialsKey(for engine: TranslationEngineID) -> String {
        "translation.credentials.\(engine.rawValue)"
    }

    private static func load(engine: TranslationEngineID, from database: AppDatabase) -> TranslateCredentials {
        guard let data = database.data(forKey: credentialsKey(for: engine)),
              let decoded = try? JSONDecoder().decode(TranslateCredentials.self, from: data) else {
            return TranslateCredentials()
        }
        return decoded
    }

    private func persist(_ credentials: TranslateCredentials, engine: TranslationEngineID) {
        guard credentials.isConfigured else {
            database.removeValue(forKey: Self.credentialsKey(for: engine))
            return
        }
        database.setData(try? JSONEncoder().encode(credentials), forKey: Self.credentialsKey(for: engine))
    }
}

/// TTS：优先 Provider 音频，失败降级系统合成。
@Observable
@MainActor
final class SpeechService {

    private(set) var isSpeaking = false

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var delegateProxy: SpeechDelegateProxy?

    init() {
        let proxy = SpeechDelegateProxy()
        proxy.onFinish = { [weak self] in
            self?.isSpeaking = false
        }
        synthesizer.delegate = proxy
        delegateProxy = proxy
    }

    func speakLocally(_ text: String, language: String) {
        stop()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice(for: language)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        isSpeaking = true
        Log.trace("[tts] \(language) → \(utterance.voice?.language ?? "系统默认") / \(utterance.voice?.name ?? "-")")
        synthesizer.speak(utterance)
    }

    func play(fileURL: URL) {
        stop()
        do {
            let player = try AVAudioPlayer(contentsOf: fileURL)
            player.prepareToPlay()
            player.play()
            self.player = player
            isSpeaking = true
            Task { @MainActor [weak self] in
                let duration = player.duration
                try? await Task.sleep(for: .milliseconds(Int(duration * 1000) + 120))
                if self?.player === player {
                    self?.isSpeaking = false
                    self?.player = nil
                }
            }
        } catch {
            isSpeaking = false
        }
    }

    func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        player?.stop()
        player = nil
        isSpeaking = false
    }

    static func systemLanguageCode(_ code: String) -> String {
        switch code {
        case "zh-CHS", "zh", "zh-Hans": "zh-CN"
        case "zh-CHT", "zh-Hant": "zh-TW"
        case "en": "en-US"
        case "ja": "ja-JP"
        case "ko": "ko-KR"
        case "fr": "fr-FR"
        case "de": "de-DE"
        // Locale 用的是下划线（zh_CN），语音标识用连字符，这里统一一下。
        default: Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
        }
    }

    /// 显式挑一个语音，中文固定「普通话优先」。
    ///
    /// **不能用 `AVSpeechSynthesisVoice(language:)`**。实测（macOS 26, 简体中文系统）：
    /// 这个初始化器对 `zh-CN` / `zh-TW` / `zh-HK` 一律返回 `Sinji / yue-HK` —— 粤语。
    /// 它本质上是"猜一个最接近的"，猜错时不会返回 nil，所以调用方毫无察觉，
    /// 这就是"读中文像粤语"的真正原因（上一版换成候选链也没用，因为三个码都命中同一条语音）。
    ///
    /// 现在改成遍历已安装语音、按 `language` 精确匹配；同一语言里排除 Eloquence 系列
    /// （Eddy / Flo / Grandma 那些玩具音），优先高音质。都找不到就返回 nil，
    /// 由调用方决定要不要说 —— 不再让它悄悄回落到系统默认语音。
    static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        let all = AVSpeechSynthesisVoice.speechVoices()
        for code in candidateCodes(for: language) {
            let matches = all.filter { $0.language.caseInsensitiveCompare(code) == .orderedSame }
            if let best = bestVoice(in: matches) { return best }
        }
        return nil
    }

    private static func candidateCodes(for language: String) -> [String] {
        let lowered = language.lowercased()
        if lowered.hasPrefix("zh") {
            // zh-CN 是普通话（简体）；zh-TW 兜底，zh-HK 是粤语、放最后。
            return ["zh-CN", "zh-TW", "zh-HK"]
        }
        let code = systemLanguageCode(language)
        // 精确码找不到时退到语种前缀（en-GB → en-US 这种情况）。
        let prefix = String(code.split(separator: "-").first ?? "")
        return prefix.isEmpty || prefix == code ? [code] : [code, prefix]
    }

    private static func bestVoice(in voices: [AVSpeechSynthesisVoice]) -> AVSpeechSynthesisVoice? {
        guard !voices.isEmpty else { return nil }
        let real = voices.filter { !$0.identifier.contains(".eloquence.") }
        let pool = real.isEmpty ? voices : real
        return pool.max { score($0) < score($1) }
    }

    private static func score(_ voice: AVSpeechSynthesisVoice) -> Int {
        var value = 0
        switch voice.quality {
        case .premium: value += 30
        case .enhanced: value += 20
        default: value += 10
        }
        // `com.apple.voice.compact.*` 是系统自带的常规音色，比第三方/扩展包更稳。
        if voice.identifier.contains(".voice.compact.") { value += 2 }
        return value
    }
}

private final class SpeechDelegateProxy: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    var onFinish: (@MainActor () -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in onFinish?() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in onFinish?() }
    }
}
