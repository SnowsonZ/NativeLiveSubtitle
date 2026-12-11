import AppKit
import Foundation
import NaturalLanguage
import SwiftUI

// MARK: - Supported Languages (中 / 英 / 韩 / 日 / 德 / 意)

enum AppLanguage: String, CaseIterable, Identifiable, Hashable {
    case zh = "zh-CN"
    case en = "en-US"
    case ko = "ko-KR"
    case ja = "ja-JP"
    case de = "de-DE"
    case it = "it-IT"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zh: return "中文 (简体)"
        case .en: return "English (英语)"
        case .ko: return "한국어 (韩语)"
        case .ja: return "日本語 (日语)"
        case .de: return "Deutsch (德语)"
        case .it: return "Italiano (意大利语)"
        }
    }

    var shortName: String {
        switch self {
        case .zh: return "中"
        case .en: return "英"
        case .ko: return "韩"
        case .ja: return "日"
        case .de: return "德"
        case .it: return "意"
        }
    }

    var flagEmoji: String {
        switch self {
        case .zh: return "🇨🇳"
        case .en: return "🇺🇸"
        case .ko: return "🇰🇷"
        case .ja: return "🇯🇵"
        case .de: return "🇩🇪"
        case .it: return "🇮🇹"
        }
    }

    var englishPromptName: String {
        switch self {
        case .zh: return "Simplified Chinese"
        case .en: return "English"
        case .ko: return "Korean"
        case .ja: return "Japanese"
        case .de: return "German"
        case .it: return "Italian"
        }
    }

    var chinesePromptName: String {
        switch self {
        case .zh: return "中文"
        case .en: return "英语"
        case .ko: return "韩语"
        case .ja: return "日语"
        case .de: return "德语"
        case .it: return "意大利语"
        }
    }

    var speechLocale: Locale { Locale(identifier: rawValue) }

    var translationLanguage: Locale.Language {
        switch self {
        case .zh: return Locale.Language(identifier: "zh-Hans")
        case .en: return Locale.Language(identifier: "en")
        case .ko: return Locale.Language(identifier: "ko")
        case .ja: return Locale.Language(identifier: "ja")
        case .de: return Locale.Language(identifier: "de")
        case .it: return Locale.Language(identifier: "it")
        }
    }

    var nlLanguage: NLLanguage {
        switch self {
        case .zh: return .simplifiedChinese
        case .en: return .english
        case .ko: return .korean
        case .ja: return .japanese
        case .de: return .german
        case .it: return .italian
        }
    }
}

enum SourceLanguageMode: Hashable, Identifiable {
    case auto
    case fixed(AppLanguage)

    var id: String {
        switch self {
        case .auto: return "auto"
        case .fixed(let lang): return lang.rawValue
        }
    }

    var displayName: String {
        switch self {
        case .auto: return "自动识别"
        case .fixed(let lang): return lang.displayName
        }
    }

    var compactIcon: String {
        switch self {
        case .auto: return "🌐"
        case .fixed(let lang): return lang.flagEmoji
        }
    }

    static var allChoices: [SourceLanguageMode] {
        [.auto] + AppLanguage.allCases.map { .fixed($0) }
    }
}

enum SubtitleDisplayMode: String, CaseIterable, Identifiable {
    case translated = "译文"
    case bilingual = "双语"
    case sourceOnly = "原文"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .translated: return "character.bubble"
        case .bilingual: return "text.bubble"
        case .sourceOnly: return "quote.bubble"
        }
    }

    func next() -> SubtitleDisplayMode {
        switch self {
        case .translated: return .bilingual
        case .bilingual: return .sourceOnly
        case .sourceOnly: return .translated
        }
    }
}

enum AudioSourceMode: String, CaseIterable, Identifiable {
    case systemAudio = "系统声音"
    case specificApp = "指定应用"
    case microphone = "麦克风"
    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .systemAudio: return "speaker.wave.2"
        case .specificApp: return "app.dashed"
        case .microphone: return "mic"
        }
    }
}

enum ASREngineMode: String, CaseIterable, Identifiable {
    case qwen3Metal = "Qwen3-ASR 0.6B (极速低占 · Metal)"
    case qwen3CPU = "Qwen3-ASR 0.6B (零 GPU · CPU/AMX)"
    case appleNative = "Apple 原生引擎 (ANE)"
    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .qwen3Metal: return "Qwen3 · 极速"
        case .qwen3CPU: return "Qwen3 · 0% GPU"
        case .appleNative: return "Apple ANE"
        }
    }

    var hardwareBadge: String {
        switch self {
        case .qwen3Metal: return "VAD 门控 Metal"
        case .qwen3CPU: return "0% GPU · CPU/AMX"
        case .appleNative: return "0% GPU · ANE"
        }
    }

    var detailDescription: String {
        switch self {
        case .qwen3Metal:
            return "推荐：CPU Silero VAD 拦截静音（静音 0% GPU），有声时 Metal 极速推理（~25–35ms），兼顾超低延迟与长句断句质量"
        case .qwen3CPU:
            return "与 Metal 相同精度权重，纯 Apple Silicon CPU/AMX 推理、全程 0% GPU，适合游戏或视频渲染时使用"
        case .appleNative:
            return "系统内置 SpeechAnalyzer，主要运行在神经网络引擎 (ANE)，低功耗离线识别"
        }
    }
}

enum TranslationEngineMode: String, CaseIterable, Identifiable {
    case appleOffline = "Apple 系统离线翻译"
    case openAICompatible = "LLM 精译 (本地 / 云端 API)"
    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .appleOffline: return "Apple 离线"
        case .openAICompatible: return "LLM 精译"
        }
    }

    var detailDescription: String {
        switch self {
        case .appleOffline:
            return "约 15–40 ms 极速响应，0% GPU、纯离线，但口语俚语与上下文连贯度一般"
        case .openAICompatible:
            return "接入本地模型 (llama-server / Ollama / MLX) 或云端极速模型，支持上下文语境与自然口语字幕风格"
        }
    }
}

enum LLMProviderPreset: String, CaseIterable, Identifiable {
    case llamaServerLocal = "本地 llama-server (HY-MT1.5)"
    case ollamaLocal = "本地 Ollama (Qwen3 1.7B)"
    case mlxLocal = "本地 MLX-LM (TranslateGemma)"
    case customCloud = "自定义云端 OpenAI 兼容接口"

    var id: String { rawValue }

    var hostAndPath: String {
        switch self {
        case .llamaServerLocal: return "localhost:8080/v1"
        case .ollamaLocal: return "localhost:11434/v1"
        case .mlxLocal: return "localhost:8080/v1"
        case .customCloud: return ""
        }
    }

    var defaultModel: String {
        switch self {
        case .llamaServerLocal: return "HY-MT1.5-1.8B"
        case .ollamaLocal: return "qwen3:1.7b"
        case .mlxLocal: return "translategemma-4b-it"
        case .customCloud: return "gemini-2.5-flash-lite"
        }
    }
}

extension AppLanguage {
    static func fromDetectedCode(_ raw: String) -> AppLanguage? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.isEmpty { return nil }
        if s.hasPrefix("zh") || s.contains("chinese") || s.contains("mandarin") || s.contains("cantonese") { return .zh }
        if s.hasPrefix("en") || s.contains("english") { return .en }
        if s.hasPrefix("ko") || s.contains("korean") { return .ko }
        if s.hasPrefix("ja") || s.contains("japanese") { return .ja }
        if s.hasPrefix("de") || s.contains("german") { return .de }
        if s.hasPrefix("it") || s.contains("italian") { return .it }
        return nil
    }
}

struct CapturableApp: Identifiable, Hashable {
    let bundleID: String
    let name: String
    let pid: pid_t
    var id: String { "\(bundleID)#\(pid)" }
}

enum SubtitleFontFamily: String, CaseIterable, Identifiable {
    case system = "系统默认 (SF Pro)"
    case pingFang = "苹方 (PingFang SC)"
    case rounded = "圆体 (SF Rounded)"
    case songti = "宋体 (Songti SC)"
    case serif = "衬线体 (New York)"
    case mono = "等宽 (Menlo)"

    var id: String { rawValue }

    func makeFont(size: CGFloat, weight: Font.Weight) -> Font {
        switch self {
        case .system:
            return .system(size: size, weight: weight, design: .default)
        case .pingFang:
            let name = (weight == .semibold || weight == .bold || weight == .medium) ? "PingFangSC-Medium" : "PingFangSC-Regular"
            return .custom(name, size: size)
        case .songti:
            let name = (weight == .semibold || weight == .bold) ? "STSongti-SC-Bold" : "STSongti-SC-Regular"
            return .custom(name, size: size)
        case .rounded:
            return .system(size: size, weight: weight, design: .rounded)
        case .serif:
            return .system(size: size, weight: weight, design: .serif)
        case .mono:
            return .system(size: size, weight: weight, design: .monospaced)
        }
    }

    func makeNSFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        switch self {
        case .system:
            return base
        case .pingFang:
            let name = (weight == .semibold || weight == .bold || weight == .medium) ? "PingFangSC-Medium" : "PingFangSC-Regular"
            return NSFont(name: name, size: size) ?? base
        case .songti:
            let name = (weight == .semibold || weight == .bold) ? "STSongti-SC-Bold" : "STSongti-SC-Regular"
            return NSFont(name: name, size: size) ?? base
        case .rounded:
            if let desc = base.fontDescriptor.withDesign(.rounded), let f = NSFont(descriptor: desc, size: size) { return f }
            return base
        case .serif:
            if let desc = base.fontDescriptor.withDesign(.serif), let f = NSFont(descriptor: desc, size: size) { return f }
            return base
        case .mono:
            if let desc = base.fontDescriptor.withDesign(.monospaced), let f = NSFont(descriptor: desc, size: size) { return f }
            return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        }
    }
}

enum DockPosition: String, CaseIterable, Identifiable {
    case bottom = "底部"
    case aboveBuiltInSub = "原字幕上方"
    case top = "顶部"

    var id: String { rawValue }

    func next() -> DockPosition {
        switch self {
        case .bottom: return .aboveBuiltInSub
        case .aboveBuiltInSub: return .top
        case .top: return .bottom
        }
    }
}

enum ScenePreset: String, CaseIterable, Identifiable {
    case cinema = "观影沉浸"
    case learning = "外语学习"
    case meeting = "跨国会议"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .cinema: return "film"
        case .learning: return "book.closed"
        case .meeting: return "person.2"
        }
    }

    var subtitle: String {
        switch self {
        case .cinema: return "纯译文 · SF Pro 16pt · 24% 贴字底衬 · 默认穿透"
        case .learning: return "双语对照 · 慢速淡出 · 随时按 ⌘ 复制"
        case .meeting: return "双语高对比 · 永不淡出 · 适合单应用音频"
        }
    }
}
