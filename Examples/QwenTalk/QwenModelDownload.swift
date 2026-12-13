// Downloads the pinned Qwen4 35B-A3B JA-NoZhLeak GGUF shards with resume and SHA-256 checks.
// File names, sizes, hashes and revisions are the ones Pocket Qwen4 (lib/data/model_store.dart) pins.
import CryptoKit
import Foundation

struct QwenShard: Sendable {
    let name: String
    let bytes: Int64
    let sha256: String
    let url: URL
}

enum QwenModelSpec {
    static let shards: [QwenShard] = [
        QwenShard(name: "Qwen4-35B-A3B-UD-IQ4_XS-JA-NoZhLeak-00001-of-00002.gguf",
                  bytes: 20_516_282_464,
                  sha256: "45c906a9cf4460ad7e18db14165616d8206aff24f8e4ff852496fb061c608d4c",
                  url: URL(string: "https://huggingface.co/mattyatea/Qwen4-35B-A3B-UD-IQ4_XS-JA-NoZhLeak-GGUF/resolve/41c8c627a8215dc82600103de4f18da85cce194e/Qwen4-35B-A3B-UD-IQ4_XS-JA-NoZhLeak-00001-of-00002.gguf")!),
        // All pinned distributions share this second shard.
        QwenShard(name: "Qwen4-35B-A3B-UD-IQ3_S-00002-of-00002.gguf",
                  bytes: 11_520_258_240,
                  sha256: "419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4",
                  url: URL(string: "https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/93903a4ac761af2b3f55e5f42e42a5264031f542/UD-IQ3_S/Qwen4-35B-A3B-UD-IQ3_S-00002-of-00002.gguf")!),
    ]
    static var totalBytes: Int64 { shards.reduce(0) { $0 + $1.bytes } }
}

struct QwenDownloadError: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

final class QwenModelStore: @unchecked Sendable {
    let directory: URL

    init(support: URL) {
        directory = support.appendingPathComponent("QwenTalk/Qwen", isDirectory: true)
    }

    func file(_ shard: QwenShard) -> URL { directory.appendingPathComponent(shard.name) }
    private func partial(_ shard: QwenShard) -> URL { directory.appendingPathComponent(shard.name + ".part") }
    private func receipt(_ shard: QwenShard) -> URL { directory.appendingPathComponent(shard.name + ".verified") }

    private func size(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    var installed: Bool {
        QwenModelSpec.shards.allSatisfy { shard in
            size(file(shard)) == shard.bytes &&
            (try? String(contentsOf: receipt(shard), encoding: .utf8)) == shard.sha256
        }
    }

    var shardURLs: [URL] { QwenModelSpec.shards.map(file) }

    /// Bytes already on disk (finished files and partial downloads).
    var storedBytes: Int64 {
        QwenModelSpec.shards.reduce(0) { total, shard in
            total + max(size(file(shard)), size(partial(shard)))
        }
    }

    func remove() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    /// Downloads every shard. `progress` receives (done bytes, total bytes, verifying).
    func download(progress: @escaping @Sendable (Int64, Int64, Bool) -> Void) async throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var root = directory
        try? root.setResourceValues(values)

        let remaining = QwenModelSpec.totalBytes - storedBytes
        if remaining > 0, let free = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < remaining + 1_000_000_000 {
            throw QwenDownloadError(text: String(format: "空き容量が足りません。あと %.1f GB 必要です（空き %.1f GB）。",
                                                 Double(remaining) / 1e9, Double(free) / 1e9))
        }

        var done: Int64 = 0
        for shard in QwenModelSpec.shards {
            let target = file(shard)
            if size(target) != shard.bytes {
                try await fetch(shard, base: done, progress: progress)
            }
            if (try? String(contentsOf: receipt(shard), encoding: .utf8)) != shard.sha256 {
                progress(done, QwenModelSpec.totalBytes, true)
                let digest = try await Task.detached { try Self.sha256(of: target) }.value
                guard digest == shard.sha256 else {
                    try? manager.removeItem(at: target)
                    throw QwenDownloadError(text: "\(shard.name) のハッシュが一致しません。もう一度ダウンロードしてください。")
                }
                try shard.sha256.write(to: receipt(shard), atomically: true, encoding: .utf8)
            }
            done += shard.bytes
            progress(done, QwenModelSpec.totalBytes, false)
        }
    }

    private func fetch(_ shard: QwenShard, base: Int64,
                       progress: @escaping @Sendable (Int64, Int64, Bool) -> Void) async throws {
        let part = partial(shard)
        let manager = FileManager.default
        if !manager.fileExists(atPath: part.path) { manager.createFile(atPath: part.path, contents: nil) }
        var offset = size(part)
        if offset > shard.bytes { try manager.removeItem(at: part); manager.createFile(atPath: part.path, contents: nil); offset = 0 }
        if offset < shard.bytes {
            let handle = try FileHandle(forWritingTo: part)
            defer { try? handle.close() }
            try handle.seekToEnd()
            var request = URLRequest(url: shard.url)
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
            let receiver = RangeReceiver(handle: handle, offset: offset) { written in
                progress(base + written, QwenModelSpec.totalBytes, false)
            }
            try await receiver.run(request)
        }
        guard size(part) == shard.bytes else {
            throw QwenDownloadError(text: "\(shard.name) のダウンロードが途中で終わりました。もう一度押すと続きから再開します。")
        }
        if manager.fileExists(atPath: file(shard).path) { try manager.removeItem(at: file(shard)) }
        try manager.moveItem(at: part, to: file(shard))
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try autoreleasepool { try handle.read(upToCount: 8 << 20) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Streams one HTTP response body to an open file, resuming at `offset`.
private final class RangeReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let handle: FileHandle
    private let offset: Int64
    private let onWrite: (Int64) -> Void
    private var written: Int64
    private var failure: Error?
    private var continuation: CheckedContinuation<Void, Error>?
    private var lastReport = Date.distantPast

    init(handle: FileHandle, offset: Int64, onWrite: @escaping (Int64) -> Void) {
        self.handle = handle
        self.offset = offset
        self.onWrite = onWrite
        self.written = offset
    }

    func run(_ request: URLRequest) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.continuation = continuation
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (offset > 0 && status != 206) || (offset == 0 && status != 200) {
            failure = QwenDownloadError(text: "ダウンロード先が想定外の応答を返しました（HTTP \(status)）。")
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle.write(contentsOf: data)
            written += Int64(data.count)
            let now = Date()
            if now.timeIntervalSince(lastReport) > 0.25 { lastReport = now; onWrite(written) }
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        onWrite(written)
        if let failure { continuation?.resume(throwing: failure) }
        else if let error { continuation?.resume(throwing: error) }
        else { continuation?.resume() }
        continuation = nil
    }
}
