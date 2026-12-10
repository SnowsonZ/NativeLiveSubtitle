import Foundation
import NaturalLanguage
import Speech

enum LanguageScorer {
    private static let enStopwords: Set<String> = [
        "the", "and", "is", "are", "was", "were", "that", "this", "with", "for", "you", "have", "not", "from", "what", "will", "about", "they", "would", "there"
    ]
    private static let deStopwords: Set<String> = [
        "der", "die", "das", "und", "ist", "nicht", "ich", "sie", "ein", "eine", "mit", "auf", "für", "auch", "von", "wir", "aber", "oder", "sind", "werden"
    ]
    private static let itStopwords: Set<String> = [
        "che", "non", "per", "una", "con", "sono", "della", "anche", "come", "questo", "questa", "delle", "degli", "tutto", "molto", "quando", "essere", "hanno", "dalla", "nella"
    ]

    static func weightedConfidence(from attributed: AttributedString) -> Double {
        var weightedSum = 0.0
        var totalWeight = 0.0
        for run in attributed.runs {
            let len = Double(attributed[run.range].characters.count)
            if let conf = run.transcriptionConfidence {
                let w = max(1.0, len)
                weightedSum += conf * w
                totalWeight += w
            }
        }
        guard totalWeight > 0 else { return 0.48 }
        return weightedSum / totalWeight
    }

    static func score(text: String, recentContext: String, confidence: Double, expected: AppLanguage, isFinal: Bool) -> Double {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0.0 }

        let evalText = recentContext.isEmpty ? trimmed : recentContext
        let scalars = trimmed.unicodeScalars

        var hangulCount = 0
        var kanaCount = 0
        var hanCount = 0
        var latinCount = 0
        var germanSpecial = 0
        var italianSpecial = 0
        var letterCount = 0

        for s in scalars {
            let v = s.value
            if (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) || (0x3130...0x318F).contains(v) {
                hangulCount += 1; letterCount += 1
            } else if (0x3040...0x30FF).contains(v) {
                kanaCount += 1; letterCount += 1
            } else if (0x4E00...0x9FFF).contains(v) {
                hanCount += 1; letterCount += 1
            } else if (0x0041...0x007A).contains(v) || (0x00C0...0x024F).contains(v) {
                latinCount += 1; letterCount += 1
                if "äöüßÄÖÜ".unicodeScalars.contains(s) { germanSpecial += 1 }
                if "àèéìòùÀÈÉÌÒÙ".unicodeScalars.contains(s) { italianSpecial += 1 }
            }
        }

        guard letterCount > 0 else { return 0.05 }

        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = AppLanguage.allCases.map { $0.nlLanguage } + [.traditionalChinese]
        recognizer.processString(evalText)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 5)

        var nlProb: Double
        if expected == .zh {
            nlProb = max(hypotheses[.simplifiedChinese] ?? 0, hypotheses[.traditionalChinese] ?? 0)
        } else {
            nlProb = hypotheses[expected.nlLanguage] ?? 0
        }

        let totalL = Double(letterCount)
        let hangulRatio = Double(hangulCount) / totalL
        let kanaRatio = Double(kanaCount) / totalL
        let hanRatio = Double(hanCount) / totalL
        let latinRatio = Double(latinCount) / totalL

        var scriptScore = nlProb
        let lowerWords = trimmed.lowercased().split { !$0.isLetter }.map(String.init)

        switch expected {
        case .ko:
            if hangulRatio >= 0.45 {
                scriptScore = max(nlProb, 0.90)
            } else if hangulCount == 0 {
                scriptScore = 0.05
            } else {
                scriptScore *= 0.4
            }
        case .ja:
            if kanaCount > 0 && hangulCount == 0 {
                scriptScore = max(nlProb, 0.88 + min(0.10, kanaRatio * 0.2))
            } else if hangulCount > 0 || (latinRatio > 0.7 && kanaCount == 0) {
                scriptScore = 0.05
            } else if hanRatio > 0.5 && kanaCount == 0 {
                scriptScore = min(nlProb, 0.55)
            }
        case .zh:
            if hanRatio >= 0.45 && kanaCount == 0 && hangulCount == 0 {
                scriptScore = max(nlProb, 0.88)
            } else if kanaCount > 0 || hangulCount > 0 {
                scriptScore = 0.05
            } else if latinRatio > 0.8 {
                scriptScore = 0.08
            }
        case .en:
            if latinRatio < 0.5 {
                scriptScore = 0.05
            } else {
                let enHits = lowerWords.filter { enStopwords.contains($0) }.count
                let deHits = lowerWords.filter { deStopwords.contains($0) }.count
                let itHits = lowerWords.filter { itStopwords.contains($0) }.count
                if enHits > 0 && enHits >= deHits && enHits >= itHits {
                    scriptScore = max(nlProb, min(0.92, nlProb + 0.15))
                }
                if germanSpecial > 0 || italianSpecial > 0 {
                    scriptScore *= 0.55
                }
            }
        case .de:
            if latinRatio < 0.5 {
                scriptScore = 0.05
            } else {
                let deHits = lowerWords.filter { deStopwords.contains($0) }.count
                if germanSpecial > 0 || deHits > 0 {
                    scriptScore = max(nlProb, min(0.95, nlProb + 0.18))
                }
            }
        case .it:
            if latinRatio < 0.5 {
                scriptScore = 0.05
            } else {
                let itHits = lowerWords.filter { itStopwords.contains($0) }.count
                if italianSpecial > 0 || itHits > 0 {
                    scriptScore = max(nlProb, min(0.95, nlProb + 0.18))
                }
            }
        }

        let lengthFactor: Double = min(1.0, Double(letterCount) / 4.0)
        var repetitionPenalty = 1.0
        if lowerWords.count >= 4 {
            let uniqueRatio = Double(Set(lowerWords).count) / Double(lowerWords.count)
            if uniqueRatio < 0.45 {
                repetitionPenalty = 0.65
            }
        }

        let calibratedConf = confidence < 0.45 ? confidence * 0.65 : confidence
        let raw = (calibratedConf * 0.52 + scriptScore * 0.48) * (0.72 + 0.28 * lengthFactor) * repetitionPenalty
        return min(max(raw + (isFinal ? 0.05 : 0.0), 0.0), 1.0)
    }
}
