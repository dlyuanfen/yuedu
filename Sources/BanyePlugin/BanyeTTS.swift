import Foundation
import AVFoundation

/// 听书源：链接模板型。模板占位符：
/// - `{{speakText}}` 正文（自动 URL 编码）
/// - `{{speakSpeed}}` 语速数值（百度 spd 档位 3~9，由倍速映射）
/// - `{{per}}` 百度发音人编号
struct TTSSource: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var template: String
    var builtin: Bool = false

    /// 预置百度听书源（用户提供的 tts.baidu.com 接口）
    static let baidu = TTSSource(
        id: "builtin.baidu",
        name: "百度听书",
        template: "https://tts.baidu.com/text2audio?per={{per}}&cuid=baidu_speech_demo&idx=1&cod=2&lan=zh&ctp=1&vol=9&aue=6&pdt=505&spd={{speakSpeed}}&_res_tag_=audio&tex={{speakText}}",
        builtin: true
    )
    /// 百度官方接口（用户自备 API Key + Secret Key，Key 只存本机 Keychain）
    static let baiduCustom = TTSSource(
        id: "builtin.baiduCustom",
        name: "百度听书（自定义Key）",
        template: "",
        builtin: true
    )
    /// Edge 在线语音（微软神经网络语音，免费，无需 Key）
    static let edge = TTSSource(id: "builtin.edge", name: "Edge 在线语音", template: "", builtin: true)
    /// 系统语音（无链接模板，走 AVSpeechSynthesizer）
    static let system = TTSSource(id: "builtin.system", name: "系统语音", template: "", builtin: true)
}

struct TTSVoice: Identifiable, Hashable {
    let name: String
    let per: Int
    var id: Int { per }
    static let baiduVoices: [TTSVoice] = [
        .init(name: "度小美", per: 0),
        .init(name: "度小宇", per: 1),
        .init(name: "度逍遥", per: 3),
        .init(name: "度丫丫", per: 4),
        .init(name: "度小雯", per: 100),
        .init(name: "度博文", per: 106)
    ]
}

struct EdgeVoice: Identifiable, Hashable {
    let name: String
    let voice: String
    var id: String { voice }
    static let all: [EdgeVoice] = [
        .init(name: "晓晓（女）", voice: "zh-CN-XiaoxiaoNeural"),
        .init(name: "云希（男）", voice: "zh-CN-YunxiNeural"),
        .init(name: "晓伊（女）", voice: "zh-CN-XiaoyiNeural"),
        .init(name: "云健（男）", voice: "zh-CN-YunjianNeural"),
        .init(name: "云扬（男）", voice: "zh-CN-YunyangNeural"),
        .init(name: "晓北（东北）", voice: "zh-CN-liaoning-XiaobeiNeural")
    ]
}

/// 听书引擎：百度/自定义链接模板（AVPlayer 分段流式播放）+ 系统 TTS。
/// 可选发音人（百度 per）与倍速；退出阅读由 ReaderView 调 stop()。
@MainActor
final class BanyeTTS: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    static let shared = BanyeTTS()

    @Published var isSpeaking = false
    /// 听书失败提示（不静默），ReaderView 监听后 toast
    @Published var errorMessage: String?
    @Published var isPaused = false
    /// 听书高亮跟随（1.6.15）：当前句在整章正文中的 UTF-16 范围 + 章节序号
    @Published private(set) var highlightRange: NSRange?
    @Published private(set) var highlightChapter: Int = -1
    private var highlightBaseOffset = 0
    private var highlightTimer: Task<Void, Never>?
    @Published private(set) var customSources: [TTSSource] = []
    /// 是否已保存百度自定义 Key（Key 本身只存 Keychain，不进备份）
    @Published private(set) var hasBaiduKey = false
    /// 自定义 Key 测试结果提示
    @Published var baiduKeyStatus: String?
    @Published private(set) var isTestingBaiduKey = false
    @Published var selectedSourceId: String {
        didSet { UserDefaults.standard.set(selectedSourceId, forKey: "tts.sourceId") }
    }
    @Published var voicePer: Int {
        didSet { UserDefaults.standard.set(voicePer, forKey: "tts.voicePer") }
    }
    /// 倍速：0.5~2.5 滑杆连续调节（1.6.15）
    @Published var speed: Double {
        didSet {
            UserDefaults.standard.set(speed, forKey: "tts.speed")
            applySpeedImmediately()
        }
    }
    static let speedRange: ClosedRange<Double> = 0.5...2.5
    @Published var edgeVoice: String {
        didSet { UserDefaults.standard.set(edgeVoice, forKey: "tts.edgeVoice") }
    }
    /// 定时关闭：剩余分钟（0=未开启），到点自动停止听书
    @Published private(set) var sleepRemainingMinutes: Int = 0
    static let sleepOptions: [Int] = [0, 15, 30, 45, 60, 90]
    private var sleepTask: Task<Void, Never>?
    private var sleepDeadline: Date?

    private let synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var downloadTask: Task<Void, Never>?
    private var chunks: [(text: String, range: NSRange)] = []
    private var chunkIndex = 0
    private var generation = 0
    /// 全部听完回调（ReaderView 用来续下一章）
    var onFinished: (() -> Void)?
    private var systemChunks: [(text: String, range: NSRange)] = []
    private var systemIndex = 0
    private var systemTitle = ""
    private var restartingSystem = false

    var allSources: [TTSSource] { [TTSSource.edge, TTSSource.baidu, TTSSource.baiduCustom, TTSSource.system] + customSources }
    var selectedSource: TTSSource {
        allSources.first { $0.id == selectedSourceId } ?? TTSSource.baidu
    }
    var selectedVoice: TTSVoice {
        TTSVoice.baiduVoices.first { $0.per == voicePer } ?? TTSVoice.baiduVoices[0]
    }

    override init() {
        let defaults = UserDefaults.standard
        selectedSourceId = defaults.string(forKey: "tts.sourceId") ?? TTSSource.baidu.id
        voicePer = defaults.object(forKey: "tts.voicePer") as? Int ?? 0
        let savedSpeed = defaults.object(forKey: "tts.speed") as? Double ?? 1.0
        speed = min(Self.speedRange.upperBound, max(Self.speedRange.lowerBound, savedSpeed))
        edgeVoice = defaults.string(forKey: "tts.edgeVoice") ?? EdgeVoice.all[0].voice
        super.init()
        synth.delegate = self
        hasBaiduKey = Self.loadBaiduKey() != nil
        if let data = defaults.data(forKey: "tts.customSources"),
           let decoded = try? JSONDecoder().decode([TTSSource].self, from: data) {
            customSources = decoded
        }
    }

    /// 备份导入后从 UserDefaults 重新载入听书设置
    func reloadFromDefaults() {
        let defaults = UserDefaults.standard
        selectedSourceId = defaults.string(forKey: "tts.sourceId") ?? TTSSource.baidu.id
        voicePer = defaults.object(forKey: "tts.voicePer") as? Int ?? 0
        let savedSpeed = defaults.object(forKey: "tts.speed") as? Double ?? 1.0
        speed = min(Self.speedRange.upperBound, max(Self.speedRange.lowerBound, savedSpeed))
        if let data = defaults.data(forKey: "tts.customSources"),
           let decoded = try? JSONDecoder().decode([TTSSource].self, from: data) {
            customSources = decoded
        }
    }

    // MARK: - 自定义听书源管理

    func addCustomSource(name: String, template: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTemplate = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTemplate.isEmpty else { return }
        let source = TTSSource(id: "custom.\(UUID().uuidString)",
                               name: trimmedName.isEmpty ? "自定义听书源" : trimmedName,
                               template: trimmedTemplate)
        customSources.append(source)
        persistCustomSources()
        selectedSourceId = source.id
    }

    func deleteCustomSource(_ source: TTSSource) {
        customSources.removeAll { $0.id == source.id }
        persistCustomSources()
        if selectedSourceId == source.id { selectedSourceId = TTSSource.baidu.id }
    }

    private func persistCustomSources() {
        if let data = try? JSONEncoder().encode(customSources) {
            UserDefaults.standard.set(data, forKey: "tts.customSources")
        }
    }

    // MARK: - 播放

    func speak(title: String, text: String, baseOffset: Int = 0, chapterIndex: Int = -1) {
        stop()
        let body = text
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        highlightBaseOffset = baseOffset
        highlightChapter = chapterIndex
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        generation += 1
        if selectedSource.id == TTSSource.baiduCustom.id, Self.loadBaiduKey() == nil {
            errorMessage = "请先在听书里填写百度 API Key 和 Secret Key"
            return
        }
        if selectedSource.id == TTSSource.system.id {
            speakWithSystem(title: title, body: body)
        } else {
            // 链接型按句分段（约 180 字一段），逐段请求播放，避免超长 URL
            chunks = Self.splitChunkRanges(body, limit: selectedSource.id == TTSSource.edge.id ? 350 : 100)
            if !title.isEmpty, !chunks.isEmpty { chunks[0].text = "\(title)。\(chunks[0].text)" }
            chunkIndex = 0
            isSpeaking = true
            isPaused = false
            playNextChunk(generation: generation)
        }
    }

    private func speakWithSystem(title: String, body: String) {
        systemChunks = Self.splitChunkRanges(body, limit: 800)
        systemIndex = 0
        systemTitle = title
        enqueueSystem(from: 0, includeTitle: true)
        isSpeaking = true
        isPaused = false
    }

    private func enqueueSystem(from index: Int, includeTitle: Bool) {
        for i in index..<systemChunks.count {
            let text = (includeTitle && i == index && !systemTitle.isEmpty)
                ? "\(systemTitle)。\(systemChunks[i].text)" : systemChunks[i].text
            let u = AVSpeechUtterance(string: text)
            u.voice = AVSpeechSynthesisVoice(language: "zh-CN")
            u.rate = min(AVSpeechUtteranceMaximumSpeechRate,
                         max(AVSpeechUtteranceMinimumSpeechRate,
                             AVSpeechUtteranceDefaultSpeechRate * Float(speed)))
            synth.speak(u)
        }
    }

    /// 倍速立即生效：链接型直接改播放 rate（百度请求 spd 固定档位，
    /// 不再靠下一段请求才变速）；系统语音重排当前段起的队列。
    private func applySpeedImmediately() {
        if let player, isSpeaking {
            player.rate = Float(speed)
        } else if synth.isSpeaking || synth.isPaused {
            restartingSystem = true
            synth.stopSpeaking(at: .immediate)
            enqueueSystem(from: systemIndex, includeTitle: false)
            if isPaused { synth.pauseSpeaking(at: .immediate) }
            restartingSystem = false
        }
    }

    /// 百度请求固定 spd=5，倍速统一由播放 rate 实现，切换立即生效。
    private var baiduSpd: Int { 5 }

    private func chunkURL(_ chunk: String) -> URL? {
        let encoded = chunk.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? chunk
        let urlString = selectedSource.template
            .replacingOccurrences(of: "{{speakText}}", with: encoded)
            .replacingOccurrences(of: "{{speakSpeed}}", with: "\(baiduSpd)")
            .replacingOccurrences(of: "{{per}}", with: "\(voicePer)")
        return URL(string: urlString)
    }

    private func playNextChunk(generation gen: Int) {
        guard gen == generation else { return }
        guard chunkIndex < chunks.count else {
            isSpeaking = false
            isPaused = false
            onFinished?()
            return
        }
        let chunk = chunks[chunkIndex].text
        updateHighlight(forChunk: chunkIndex, progress: 0)
        startHighlightTimer(chunkIndex: chunkIndex, generation: gen)
        let isCustom = selectedSource.id == TTSSource.baiduCustom.id
        let isEdge = selectedSource.id == TTSSource.edge.id
        let url = (isCustom || isEdge) ? nil : chunkURL(chunk)
        guard isCustom || isEdge || url != nil else {
            fail("听书链接无效，请检查听书源模板")
            return
        }
        // 百度返回音频数据，AVPlayer 流式播放常无声；先整段下载再用 AVAudioPlayer 播
        downloadTask?.cancel()
        downloadTask = Task { [weak self] in
            do {
                let data: Data
                if isEdge {
                    data = try await Self.edgeSynthesize(text: chunk, voice: self?.edgeVoice ?? EdgeVoice.all[0].voice)
                } else if isCustom {
                    data = try await Self.baiduSynthesize(text: chunk, per: self?.voicePer ?? 0)
                } else {
                    var request = URLRequest(url: url!)
                    request.timeoutInterval = 20
                    request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                                     forHTTPHeaderField: "User-Agent")
                    request.setValue("https://tts.baidu.com/", forHTTPHeaderField: "Referer")
                    let (body, response) = try await URLSession.shared.data(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200, body.count > 1000 else {
                        self?.fail("听书源返回异常（\(status)），请换发音人或稍后再试")
                        return
                    }
                    data = body
                }
                guard let self, gen == self.generation else { return }
                let audio = try AVAudioPlayer(data: data)
                audio.delegate = self
                audio.enableRate = true
                audio.rate = Float(self.speed)
                self.player = audio
                audio.prepareToPlay()
                if !audio.play() { self.fail("听书播放失败，请重试") }
            } catch {
                guard let self, gen == self.generation, !Task.isCancelled else { return }
                self.fail("听书请求失败：\(error.localizedDescription)")
            }
        }
    }

    private func fail(_ message: String) {
        errorMessage = message
        isSpeaking = false
        isPaused = false
        player = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard flag else { fail("听书播放中断"); return }
            chunkIndex += 1
            playNextChunk(generation: generation)
        }
    }

    func togglePause() {
        if let player {
            if isPaused {
                player.rate = Float(speed)
                player.play()
                isPaused = false
            } else {
                player.pause()
                isPaused = true
            }
        } else if synth.isPaused {
            synth.continueSpeaking(); isPaused = false
        } else if synth.isSpeaking {
            synth.pauseSpeaking(at: .word); isPaused = true
        }
    }

    func stop() {
        generation += 1
        synth.stopSpeaking(at: .immediate)
        downloadTask?.cancel()
        downloadTask = nil
        player?.stop()
        player = nil
        chunks = []
        chunkIndex = 0
        highlightTimer?.cancel(); highlightTimer = nil
        highlightRange = nil
        highlightChapter = -1
        systemChunks = []
        systemIndex = 0
        isSpeaking = false
        isPaused = false
    }

    // MARK: - 定时关闭

    func setSleepTimer(minutes: Int) {
        sleepTask?.cancel()
        sleepTask = nil
        sleepDeadline = nil
        sleepRemainingMinutes = 0
        guard minutes > 0 else { return }
        let deadline = Date().addingTimeInterval(Double(minutes) * 60)
        sleepDeadline = deadline
        sleepRemainingMinutes = minutes
        sleepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self, let deadline = self.sleepDeadline else { return }
                let remain = deadline.timeIntervalSinceNow
                if remain <= 0 {
                    self.sleepRemainingMinutes = 0
                    self.sleepDeadline = nil
                    self.onFinished = nil
                    self.stop()
                    return
                }
                self.sleepRemainingMinutes = max(1, Int(ceil(remain / 60)))
            }
        }
    }

    // MARK: - Edge 在线语音

    /// 微软 Edge 神经网络语音合成（WebSocket，返回 MP3 数据）
    private static func edgeSynthesize(text: String, voice: String) async throws -> Data {
        let token = "6A5AA1D4EAFF4E9FB37E23D68491D6F4"
        let gec = EdgeGEC.token(trustedToken: token)
        let connectionId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var components = URLComponents(string: "wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1")!
        components.queryItems = [
            URLQueryItem(name: "TrustedClientToken", value: token),
            URLQueryItem(name: "Sec-MS-GEC", value: gec),
            URLQueryItem(name: "Sec-MS-GEC-Version", value: "2-143.0.3650.75"),
            URLQueryItem(name: "ConnectionId", value: connectionId)
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold", forHTTPHeaderField: "Origin")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let muid = (0..<16).map { _ in String(format: "%02X", UInt8.random(in: 0...255)) }.joined()
        request.setValue("muid=\(muid);", forHTTPHeaderField: "Cookie")
        let task = URLSession.shared.webSocketTask(with: request)
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }
        let timestamp = edgeTimestamp()
        let config = "X-Timestamp:\(timestamp)\r\nContent-Type:application/json; charset=utf-8\r\nPath:speech.config\r\n\r\n{\"context\":{\"synthesis\":{\"audio\":{\"metadataoptions\":{\"sentenceBoundaryEnabled\":\"false\",\"wordBoundaryEnabled\":\"false\"},\"outputFormat\":\"audio-24khz-48kbitrate-mono-mp3\"}}}}"
        try await task.send(.string(config))
        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let ssml = "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='zh-CN'><voice name='\(voice)'><prosody pitch='+0Hz' rate='+0%' volume='+0%'>\(escaped)</prosody></voice></speak>"
        let requestId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let ssmlMessage = "X-RequestId:\(requestId)\r\nContent-Type:application/ssml+xml\r\nX-Timestamp:\(timestamp)Z\r\nPath:ssml\r\n\r\n\(ssml)"
        try await task.send(.string(ssmlMessage))
        var audio = Data()
        while true {
            let message = try await task.receive()
            switch message {
            case .data(let data):
                guard data.count > 2 else { continue }
                let headerLength = Int(data[0]) << 8 | Int(data[1])
                if data.count > 2 + headerLength {
                    audio.append(data.subdata(in: (2 + headerLength)..<data.count))
                }
            case .string(let string):
                if string.contains("Path:turn.end") {
                    guard audio.count > 1000 else {
                        throw BaiduTTSError(message: "Edge 语音返回异常，请稍后再试")
                    }
                    return audio
                }
            @unknown default:
                continue
            }
        }
    }

    private static func edgeTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE MMM dd yyyy HH:mm:ss 'GMT+0000 (Coordinated Universal Time)'"
        return formatter.string(from: Date())
    }

    // MARK: - 百度自定义 Key（官方接口）

    private static let baiduKeychainService = "com.dlyuanfen.yuedu.baidu-tts"
    private static var cachedToken: (value: String, expires: Date, apiKey: String)?

    /// 保存 API Key + Secret Key 到 Keychain（不进任何备份），并选中自定义源
    func saveBaiduKey(apiKey: String, secretKey: String) {
        let api = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = secretKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !api.isEmpty, !secret.isEmpty else {
            baiduKeyStatus = "请填写完整的 API Key 和 Secret Key"
            return
        }
        Self.storeBaiduKey(apiKey: api, secretKey: secret)
        Self.cachedToken = nil
        hasBaiduKey = true
        selectedSourceId = TTSSource.baiduCustom.id
        baiduKeyStatus = "已保存，点「测试发音」试听"
    }

    func clearBaiduKey() {
        Self.deleteBaiduKey()
        Self.cachedToken = nil
        hasBaiduKey = false
        baiduKeyStatus = "已清除保存的 Key"
        if selectedSourceId == TTSSource.baiduCustom.id {
            selectedSourceId = TTSSource.baidu.id
        }
    }

    /// 测试发音：用当前输入（留空则用已保存的）换 token 并合成一句试听
    func testBaiduVoice(apiKey: String, secretKey: String) {
        let api = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = secretKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !api.isEmpty || !secret.isEmpty {
            guard !api.isEmpty, !secret.isEmpty else {
                baiduKeyStatus = "API Key 和 Secret Key 要一起填写"
                return
            }
            saveBaiduKey(apiKey: api, secretKey: secret)
        }
        guard Self.loadBaiduKey() != nil else {
            baiduKeyStatus = "请先填写 API Key 和 Secret Key"
            return
        }
        stop()
        onFinished = nil
        isTestingBaiduKey = true
        baiduKeyStatus = "正在测试…"
        let per = voicePer
        let voiceName = selectedVoice.name
        downloadTask = Task { [weak self] in
            do {
                let data = try await Self.baiduSynthesize(
                    text: "你好，这是百度听书发音测试，当前发音人\(voiceName)。", per: per)
                guard let self, !Task.isCancelled else { return }
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
                try? AVAudioSession.sharedInstance().setActive(true)
                let audio = try AVAudioPlayer(data: data)
                audio.enableRate = true
                audio.rate = Float(self.speed)
                self.player = audio
                audio.prepareToPlay()
                if audio.play() {
                    self.baiduKeyStatus = "测试成功，正在播放（\(voiceName)）"
                } else {
                    self.baiduKeyStatus = "合成成功但播放失败，请重试"
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.baiduKeyStatus = "测试失败：\(error.localizedDescription)"
            }
            self?.isTestingBaiduKey = false
        }
    }

    struct BaiduTTSError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// 官方接口合成：先用 Key 换 access_token（缓存到过期前），再 POST 合成
    private static func baiduSynthesize(text: String, per: Int) async throws -> Data {
        guard let key = loadBaiduKey() else {
            throw BaiduTTSError(message: "未填写百度 API Key 和 Secret Key")
        }
        let token = try await baiduToken(apiKey: key.api, secretKey: key.secret)
        var request = URLRequest(url: URL(string: "https://tsn.baidu.com/text2audio")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let fields: [(String, String)] = [
            ("tex", text), ("tok", token), ("cuid", "yuedu-ios"), ("ctp", "1"),
            ("lan", "zh"), ("spd", "5"), ("pit", "5"), ("vol", "9"),
            ("per", "\(per)"), ("aue", "3")
        ]
        request.httpBody = fields.map { "\($0.0)=\(formEncode($0.1))" }
            .joined(separator: "&").data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // 失败时百度返回 JSON 错误（err_no/err_msg），成功返回音频
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let msg = (json["err_msg"] as? String) ?? (json["error_msg"] as? String) {
            let code = (json["err_no"] as? NSNumber)?.intValue ?? status
            if code == 502 || code == 503 { cachedToken = nil }
            throw BaiduTTSError(message: "百度合成失败（\(code)）：\(msg)")
        }
        guard status == 200, data.count > 1000 else {
            throw BaiduTTSError(message: "百度合成返回异常（\(status)），请换发音人或稍后再试")
        }
        return data
    }

    private static func baiduToken(apiKey: String, secretKey: String) async throws -> String {
        if let cached = cachedToken, cached.apiKey == apiKey, cached.expires > Date() {
            return cached.value
        }
        var components = URLComponents(string: "https://aip.baidubce.com/oauth/2.0/token")!
        components.queryItems = [
            URLQueryItem(name: "grant_type", value: "client_credentials"),
            URLQueryItem(name: "client_id", value: apiKey),
            URLQueryItem(name: "client_secret", value: secretKey)
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BaiduTTSError(message: "获取百度 token 失败，请检查网络")
        }
        if let token = json["access_token"] as? String, !token.isEmpty {
            let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? 2592000
            cachedToken = (token, Date().addingTimeInterval(max(60, expiresIn - 3600)), apiKey)
            return token
        }
        let desc = (json["error_description"] as? String) ?? (json["error"] as? String) ?? "未知错误"
        throw BaiduTTSError(message: "Key 验证失败：\(desc)，请检查 API Key 和 Secret Key")
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func storeBaiduKey(apiKey: String, secretKey: String) {
        deleteBaiduKey()
        let payload = "\(apiKey)\n\(secretKey)"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: baiduKeychainService,
            kSecAttrAccount as String: "baidu-tts-key",
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: Data(payload.utf8)
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private static func loadBaiduKey() -> (api: String, secret: String)? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: baiduKeychainService,
            kSecAttrAccount as String: "baidu-tts-key",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let payload = String(data: data, encoding: .utf8) else { return nil }
        let parts = payload.split(separator: "\n", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (parts[0], parts[1])
    }

    private static func deleteBaiduKey() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: baiduKeychainService,
            kSecAttrAccount as String: "baidu-tts-key"
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// 高亮：按播放进度在当前段内定位到句
    private func updateHighlight(forChunk index: Int, progress: Double) {
        guard chunks.indices.contains(index) else { return }
        let range = chunks[index].range
        let ns = chunks[index].text as NSString
        let pos = min(max(0, Int(progress * Double(ns.length))), max(0, ns.length - 1))
        let sentence = Self.sentenceRange(in: ns, at: pos)
        highlightRange = NSRange(location: highlightBaseOffset + range.location + sentence.location,
                                 length: sentence.length)
    }

    private func startHighlightTimer(chunkIndex index: Int, generation gen: Int) {
        highlightTimer?.cancel()
        highlightTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, gen == self.generation, self.isSpeaking else { return }
                if let player = self.player, player.duration > 0 {
                    self.updateHighlight(forChunk: index, progress: player.currentTime / player.duration)
                }
            }
        }
    }

    static func sentenceRange(in ns: NSString, at pos: Int) -> NSRange {
        let stops = CharacterSet(charactersIn: "。！？；…\n")
        var start = pos
        while start > 0 {
            let ch = ns.substring(with: NSRange(location: start - 1, length: 1))
            if ch.unicodeScalars.allSatisfy({ stops.contains($0) }) { break }
            start -= 1
        }
        var end = pos
        while end < ns.length {
            let ch = ns.substring(with: NSRange(location: end, length: 1))
            end += 1
            if ch.unicodeScalars.allSatisfy({ stops.contains($0) }) { break }
        }
        return NSRange(location: start, length: max(1, end - start))
    }

    /// 带原文范围的分段（高亮跟随用），切分规则同 splitChunks
    static func splitChunkRanges(_ text: String, limit: Int) -> [(text: String, range: NSRange)] {
        let ns = text as NSString
        var result: [(text: String, range: NSRange)] = []
        var start = 0
        var i = 0
        while i < ns.length {
            i += 1
            let len = i - start
            let ch = ns.substring(with: NSRange(location: i - 1, length: 1))
            if (len >= limit && "。！？；…\n".contains(ch)) || len >= limit * 2 {
                result.append((ns.substring(with: NSRange(location: start, length: len)),
                               NSRange(location: start, length: len)))
                start = i
            }
        }
        if start < ns.length {
            let tail = ns.substring(from: start)
            if !tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append((tail, NSRange(location: start, length: ns.length - start)))
            }
        }
        return result
    }

    /// 按标点优先切分，避免把句子拦腰截断
    static func splitChunks(_ text: String, limit: Int) -> [String] {
        var result: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if current.count >= limit, "。！？；…\n".contains(ch) {
                result.append(current)
                current = ""
            } else if current.count >= limit * 2 {
                result.append(current)
                current = ""
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.append(current)
        }
        return result
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       willSpeakRangeOfSpeechString characterRange: NSRange,
                                       utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard systemChunks.indices.contains(systemIndex) else { return }
            let chunk = systemChunks[systemIndex]
            // 首段含章节名前缀，范围需扣掉前缀长度
            let prefix = (systemIndex == 0 && !systemTitle.isEmpty) ? (systemTitle as NSString).length + 1 : 0
            let local = max(0, characterRange.location - prefix)
            let ns = chunk.text as NSString
            guard ns.length > 0 else { return }
            let sentence = Self.sentenceRange(in: ns, at: min(local, ns.length - 1))
            highlightRange = NSRange(location: highlightBaseOffset + chunk.range.location + sentence.location,
                                     length: sentence.length)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard !restartingSystem else { return }
            systemIndex += 1
            if !synthesizer.isSpeaking {
                isSpeaking = false; isPaused = false
                onFinished?()
            }
        }
    }
}
