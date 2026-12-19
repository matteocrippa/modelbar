import Foundation

enum TokenRateParser {
    /// Extracts a generation tokens-per-second rate from a server log line.
    /// Prompt-processing rates are ignored because they do not reflect
    /// generation speed.
    static func parse(line: String) -> Double? {
        let ratePattern = /(?i)(\d+(?:\.\d+)?)\s*(?:tokens?-per-sec|tokens?\s*(?:\/|per)\s*(?:sec(?:ond)?s?|s\b)|tok\/s|t\/s)/
        let lower = line.lowercased()
        let mentionsPrompt = lower.contains("prompt")
            || lower.contains("prefill")
            || lower.range(of: #"\bpp\d"#, options: .regularExpression) != nil
        let mentionsGeneration = lower.contains("generation")
            || lower.contains("decode")
            || lower.range(of: #"\btg\d"#, options: .regularExpression) != nil
        guard !(mentionsPrompt && !mentionsGeneration) else { return nil }
        guard let match = line.matches(of: ratePattern).last else { return nil }
        return Double(match.output.1)
    }
}
