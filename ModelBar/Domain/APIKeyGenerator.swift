import Foundation
import Security

enum APIKeyGenerator {
    static let prefix = "modelbar_"
    private static let randomByteCount = 32

    /// Generates a URL-safe API key backed by the system CSPRNG.
    static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: randomByteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            // Fall back to a UUID-derived value rather than handing out a predictable key.
            bytes = Array(UUID().uuidString.utf8.prefix(randomByteCount))
        }
        return prefix + base64URLEncode(Data(bytes))
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
