// Claude (Haiku 5.5) as the reply writer: Messages API over HTTPS with server-sent events.
// Only the text of the conversation leaves the device; recognition and voice stay local.
import Foundation
import Security

/// Which model writes the replies.
enum ReplyBrain: String, CaseIterable, Identifiable {
    case qwen, claude
    var id: String { rawValue }
    var label: String { self == .qwen ? "Qwen4（オフライン）" : "Claude Haiku 5.5" }
}

/// One turn of the conversation history, kept by the app for both brains.
struct ChatTurn {
    enum Role: String { case user, assistant }
    let role: Role
    let text: String
}

/// Stores the Anthropic API key in the iOS keychain (this device only, after first unlock).
enum ClaudeKeychain {
    private static let service = "org.example.irodori.qwentalk.anthropic"
    private static let account = "api-key"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func load() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete() { SecItemDelete(query as CFDictionary) }
}

struct ClaudeReply {
    let text: String
    let firstTextSeconds: Double?
    let totalSeconds: Double
    let outputTokens: Int
    /// Output tokens per second after the first text arrived.
    var tokensPerSecond: Double {
        guard let first = firstTextSeconds, totalSeconds > first, outputTokens > 0 else { return 0 }
        return Double(outputTokens) / (totalSeconds - first)
    }
}

struct ClaudeError: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

/// Streams one reply from the Messages API. No SDK exists for Swift, so this speaks raw HTTP.
struct ClaudeChat {
    static let model = "claude-haiku-5-5"
    private static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    let apiKey: String

    /// Sends the conversation and calls `onText` with each text fragment as it arrives.
    func reply(system: String, turns: [ChatTurn], maxTokens: Int,
               onText: @escaping (String) -> Void) async throws -> ClaudeReply {
        let body: [String: Any] = [
            "model": Self.model,
            "max_tokens": maxTokens,
            "stream": true,
            // Short spoken replies: no thinking, so the first words come right away.
            "thinking": ["type": "disabled"],
            "system": system,
            "messages": turns.map { ["role": $0.role.rawValue, "content": $0.text] },
        ]
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let started = Date()
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClaudeError(text: "Claude から返事が届きませんでした。") }
        if http.statusCode != 200 {
            var raw = ""
            for try await line in bytes.lines { raw += line; if raw.count > 2000 { break } }
            throw ClaudeError(text: Self.describe(status: http.statusCode, body: raw))
        }

        var text = ""
        var firstText: Double?
        var outputTokens = 0
        var stopReason: String?
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let data = payload.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = event["type"] as? String else { continue }
            switch type {
            case "content_block_delta":
                if let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                   let fragment = delta["text"] as? String, !fragment.isEmpty {
                    if firstText == nil { firstText = Date().timeIntervalSince(started) }
                    text += fragment
                    onText(fragment)
                }
            case "message_delta":
                if let delta = event["delta"] as? [String: Any] { stopReason = delta["stop_reason"] as? String ?? stopReason }
                if let usage = event["usage"] as? [String: Any], let count = usage["output_tokens"] as? Int { outputTokens = count }
            case "error":
                let message = (event["error"] as? [String: Any])?["message"] as? String ?? "不明なエラー"
                throw ClaudeError(text: "Claude の返事が途中で止まりました：\(message)")
            default:
                break
            }
        }
        if stopReason == "refusal" && text.isEmpty {
            throw ClaudeError(text: "Claude がこの話題には答えられないと判断しました。言い方を変えてみてね。")
        }
        return ClaudeReply(text: text, firstTextSeconds: firstText,
                           totalSeconds: Date().timeIntervalSince(started), outputTokens: outputTokens)
    }

    /// Checks the key with a one-word request and returns how long it took.
    func test() async throws -> Double {
        let reply = try await reply(system: "一言で答える。", turns: [ChatTurn(role: .user, text: "テスト")],
                                    maxTokens: 16) { _ in }
        return reply.totalSeconds
    }

    private static func describe(status: Int, body: String) -> String {
        let message = ((try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any])
            .flatMap { ($0["error"] as? [String: Any])?["message"] as? String } ?? ""
        switch status {
        case 401: return "API キーが正しくないようです。設定で確かめてください。"
        case 402, 403: return "API を使えません（\(status)）。Console のクレジット残高や権限を確かめてください。\(message)"
        case 429: return "Claude が混み合っているか、使える量の上限です。少し待ってから話しかけてね。"
        case 529: return "Claude が混み合っています。少し待ってから話しかけてね。"
        default: return "Claude でエラーが起きました（\(status)）。\(message)"
        }
    }
}
