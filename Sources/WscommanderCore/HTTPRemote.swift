import Foundation
import CryptoKit
import Security
import os

/// One immutable client per pane session. Each request owns its delegate and can run
/// concurrently with other transfers without sharing cookies, auth or redirect state.
struct HTTPRemote: Sendable {
    let profile: RemoteConnectionProfile
    let options: RemoteHTTPOptions
    let secret: String
    let settings: RemoteSettings
    let protocolClasses: [AnyClass]?
    static let invalidEndpoint = RemoteFileSystemError.unsupported("HTTPS")
    static let invalidResponse = RemoteFileSystemError.invalidResponse("HTTP/XML")

    init(profile: RemoteConnectionProfile, secret: String, settings: RemoteSettings = .init(),
         protocolClasses: [AnyClass]? = nil) throws {
        try profile.validateHTTPS()
        guard let options = profile.http, !secret.isEmpty else { throw RemoteFileSystemError.authenticationFailed }
        self.profile = profile
        self.options = options
        self.secret = secret
        self.settings = settings
        self.protocolClasses = protocolClasses
    }

    static func validate(_ path: String, allowRoot: Bool = true) throws {
        if path == "/", allowRoot { return }
        guard path.hasPrefix("/"), !path.contains("\\"), !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
              path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && $0 != "." && $0 != ".."
              }) else { throw invalidEndpoint }
    }

    static func encode(_ value: String, path: Bool = false) -> String {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~" + (path ? "/" : ""))
        return value.addingPercentEncoding(withAllowedCharacters: safe)!
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func url(_ path: String, query: [String: String] = [:]) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        let s3 = profile.protocolKind == .s3
        components.host = (s3 && options.virtualHost ? options.bucket + "." : "") + profile.host
        if profile.port != 443 { components.port = Int(profile.port) }
        let bucket = s3 && !options.virtualHost ? "/" + options.bucket : ""
        components.percentEncodedPath = Self.encode(options.root + bucket + path, path: true)
        if !query.isEmpty {
            components.percentEncodedQuery = query.map { Self.encode($0.key) + "=" + Self.encode($0.value) }.sorted().joined(separator: "&")
        }
        guard let url = components.url else { throw Self.invalidEndpoint }
        return url
    }

    func request(_ method: String, _ path: String, query: [String: String] = [:],
                 headers: [String: String] = [:], body: Data? = nil) throws -> URLRequest {
        var request = URLRequest(url: try url(path, query: query))
        request.httpMethod = method
        request.timeoutInterval = ["GET", "HEAD", "PROPFIND"].contains(method) ? settings.readTimeout : settings.writeTimeout
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.httpBody = body
        if profile.protocolKind == .s3 {
            try S3Signature.sign(&request, profile: profile, secret: secret, date: Date())
        } else {
            let auth: String
            switch options.authentication {
            case .basic: auth = "Basic " + Data("\(profile.username):\(secret)".utf8).base64EncodedString()
            case .bearer:
                guard secret.utf8.allSatisfy({ (33...126).contains($0) }) else { throw RemoteFileSystemError.authenticationFailed }
                auth = "Bearer " + secret
            }
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    static func strongTag(_ tag: String) -> String? {
        guard tag.count >= 2, tag.first == "\"", tag.last == "\"",
              !tag.dropFirst().dropLast().contains("\""), tag.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return tag
    }

    struct Reply {
        let response: HTTPURLResponse
        let data: Data
        var etag: String? {
            response.value(forHTTPHeaderField: "ETag").flatMap(HTTPRemote.strongTag)
        }
    }

    @discardableResult
    func send(_ request: URLRequest, path: String, accepted: [Int] = [200, 201, 204],
              replacing: Bool = false, output: FileHandle? = nil, comparison: LocalComparison? = nil,
              progress: (@Sendable (RemoteTransferProgress) -> Void)? = nil) async throws -> Reply {
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        if let protocolClasses { config.protocolClasses = protocolClasses }
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        let delegate = HTTPExchange(path: path, output: output, comparison: comparison, progress: progress, pin: options.certificateSHA256)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        switch request.httpMethod {
        case "GET", "HEAD", "PROPFIND": break
        case "DELETE": try OperationAuthority.current?.requireRemoval()
        default: try OperationAuthority.current?.requireFileChanges()
        }
        if replacing { try OperationAuthority.confirmReplacement(of: path) }
        // A cancellation can precede entry into the continuation. Never cancel
        // a suspended task before its completion callback has somewhere to return.
        let running = OSAllocatedUnfairLock<URLSessionTask?>(initialState: nil)
        let reply = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Reply, Error>) in
                running.withLock { task in
                    guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                    delegate.continuation = continuation
                    task = session.dataTask(with: request)
                    task?.resume()
                }
            }
        } onCancel: { running.withLock { $0?.cancel() } }
        let status = reply.response.statusCode
        if accepted.contains(status) { return reply }
        switch status {
        case 401: throw RemoteFileSystemError.authenticationFailed
        case 403: throw RemoteFileSystemError.permissionDenied(path)
        case 404: throw RemoteFileSystemError.notFound(path)
        case 409, 412: throw RemoteFileSystemError.conflict(path)
        case 405 where request.httpMethod == "MKCOL": throw RemoteFileSystemError.conflict(path)
        default: throw RemoteFileSystemError.invalidResponse("HTTP \(status)")
        }
    }

    /// Scope the approved destination and the initial GET to a single pane transfer.
    /// Both values cross the authority and pane-session wrappers, never a shared client.
    @TaskLocal static var approvedETag: String?
    @TaskLocal static var downloadReceipt: OSAllocatedUnfairLock<String?>?

    func download(_ path: String, to destination: URL, conflict: RemoteConflictPolicy,
                  expectedTag: String? = nil, expectedSize: UInt64? = nil,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        try Self.validate(path, allowRoot: false)
        let existing = try RemoteDownload.existingFile(at: destination)
        if existing != nil {
            if conflict == .skip { return .skipped }
            if conflict == .fail { throw RemoteFileSystemError.conflict(destination.path) }
        }
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".wscommander-download-\(UUID())")
        let fd = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let created = StagedEntry.identity(of: fd)
        StagedEntry.created(created)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            let headers = expectedTag.map { ["If-Match": $0] } ?? [:]
            let reply = try await send(request("GET", path, headers: headers), path: path, accepted: [200], output: handle, progress: progress)
            if let expectedSize, try handle.offset() != expectedSize { throw Self.invalidResponse }
            if let expectedTag, let actual = reply.etag, expectedTag != actual { throw RemoteFileSystemError.conflict(path) }
            Self.downloadReceipt?.withLock { $0 = reply.etag }
            try handle.synchronize()
            try handle.close()
            try Task.checkCancellation()
        } catch {
            try? handle.close()
            throw LocalFileOperations.discarding(staging, created: created, after: error)
        }
        try RemoteDownload.publish(staging, created: created, as: destination, replacing: existing)
        return .completed
    }

    static func source(_ url: URL) throws -> (FileHandle, UInt64) {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try StagedEntry.requireDelivered(fd, at: url.path)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        return (handle, UInt64(info.st_size))
    }
}

/// URLSession serializes callbacks on this exchange's private delegate queue. Stream
/// successful GETs straight into the descriptor owned by the caller. Never surface
/// response bodies, redirect URLs or NSError userInfo (which may contain secrets).
private final class HTTPExchange: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let path: String
    let comparison: LocalComparison?
    let output: FileHandle?
    let progress: (@Sendable (RemoteTransferProgress) -> Void)?
    let pin: String
    var continuation: CheckedContinuation<HTTPRemote.Reply, Error>?
    private var data = Data()
    private var received: UInt64 = 0
    private var failure: Error?

    init(path: String, output: FileHandle?, comparison: LocalComparison?, progress: (@Sendable (RemoteTransferProgress) -> Void)?, pin: String) {
        self.path = path
        self.comparison = comparison
        self.output = output
        self.progress = progress
        self.pin = pin
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, !pin.isEmpty else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard let trust = challenge.protectionSpace.serverTrust, SecTrustEvaluateWithError(trust, nil),
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
              HTTPRemote.hash(SecCertificateCopyData(leaf) as Data) == pin else {
            failure = RemoteFileSystemError.certificateRejected("SHA-256")
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard failure == nil, let response = dataTask.response as? HTTPURLResponse else { return }
        if output != nil || comparison != nil {
            guard response.statusCode == 200 else { return }
            do {
                if let comparison, try !comparison.has(chunk, at: received) { throw RemoteFileSystemError.conflict(path) }
                try output?.write(contentsOf: chunk)
                received += UInt64(chunk.count)
                progress?(.init(path: path, bytesTransferred: received, totalBytes: UInt64(exactly: response.expectedContentLength)))
            } catch { failure = error; dataTask.cancel() }
        } else if data.count + chunk.count <= 16 * 1024 * 1024 {
            data.append(chunk)
        } else {
            failure = HTTPRemote.invalidResponse
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        progress?(.init(path: path, bytesTransferred: UInt64(totalBytesSent), totalBytes: UInt64(exactly: totalBytesExpectedToSend)))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { continuation = nil }
        if let failure { continuation?.resume(throwing: failure); return }
        if let error {
            let code = (error as NSError).code
            if code == NSURLErrorCancelled { continuation?.resume(throwing: CancellationError()) }
            else if (-1206 ... -1200).contains(code) { continuation?.resume(throwing: RemoteFileSystemError.certificateRejected("TLS")) }
            else { continuation?.resume(throwing: RemoteFileSystemError.connectionLost("HTTPS (\(code))")) }
            return
        }
        guard let response = task.response as? HTTPURLResponse else { continuation?.resume(throwing: HTTPRemote.invalidResponse); return }
        // Preserve HTTP error statuses. Only a complete 200 response proves that
        // a staged upload or the source of a move matches the entire local file.
        if (output != nil || comparison != nil), response.statusCode == 200 {
            if let declared = response.value(forHTTPHeaderField: "Content-Length"), UInt64(declared) != received {
                continuation?.resume(throwing: HTTPRemote.invalidResponse)
                return
            }
            if let expected = UInt64(exactly: response.expectedContentLength), expected != received {
                continuation?.resume(throwing: HTTPRemote.invalidResponse)
                return
            }
            if let comparison, comparison.size != received {
                continuation?.resume(throwing: RemoteFileSystemError.conflict(path))
                return
            }
            if received == 0 { progress?(.init(path: path, bytesTransferred: 0, totalBytes: 0)) }
        }
        continuation?.resume(returning: HTTPRemote.Reply(response: response, data: data))
    }
}

protocol HTTPFileSystem: RemoteFileSystem {
    var http: HTTPRemote { get }
    func validateRemoval(_ path: String, etag: String) async throws
    func replacementTag(_ path: String) async throws -> String?
}

extension HTTPFileSystem {
    func download(from path: String, to destination: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        try await http.download(path, to: destination, conflict: conflict, progress: progress)
    }

    func validateRemoval(_ path: String, etag: String) async throws {}

    func disconnect() async {} // The pane registry invalidates the session and drains its calls.

    /// A move can avoid renaming the source aside on HTTP. Read it back, compare
    /// with the delivered file and delete only that exact representation.
    func removeDownloadedFile(_ path: String, matching local: URL, originalTag: String? = nil) async throws {
        try HTTPRemote.validate(path, allowRoot: false)
        let comparison = try LocalComparison(local)
        defer { comparison.close() }
        let headers = originalTag.map { ["If-Match": $0] } ?? [:]
        let reply = try await http.send(http.request("GET", path, headers: headers), path: path, accepted: [200], comparison: comparison)
        if let originalTag, reply.etag != originalTag { throw RemoteFileSystemError.conflict(path) }
        guard let tag = reply.etag else { throw RemoteFileSystemError.unsupported("HTTP ETag") }
        try await validateRemoval(path, etag: tag)
        try await http.send(http.request("DELETE", path, headers: ["If-Match": tag]), path: path)
    }
}
