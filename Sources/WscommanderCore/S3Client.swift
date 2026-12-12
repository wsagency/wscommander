import Foundation
import CryptoKit

struct S3Client: HTTPFileSystem {
    let http: HTTPRemote
    private static let partSize = 8 * 1024 * 1024

    func list(path: String) async throws -> [RemoteEntry] {
        try HTTPRemote.validate(path)
        let prefix = path == "/" ? "" : String(path.dropFirst()) + "/"
        var query = ["list-type": "2", "delimiter": "/", "prefix": prefix, "encoding-type": "url"]
        var tokens = Set<String>()
        var names = Set<String>()
        var entries = [RemoteEntry]()
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let seconds = ISO8601DateFormatter()
        while true {
            let response = try await http.send(http.request("GET", "/", query: query), path: path)
            let root = try RemoteXML.parse(response.data, root: "ListBucketResult")
            for item in root.children where item.name == "Contents" || item.name == "CommonPrefixes" {
                let folder = item.name == "CommonPrefixes"
                guard let raw = item[folder ? "Prefix" : "Key"],
                      var key = root["EncodingType"] == "url" ? raw.removingPercentEncoding : raw,
                      key.utf8.starts(with: prefix.utf8) else { throw HTTPRemote.invalidResponse }
                if key.utf8.elementsEqual(prefix.utf8) { continue } // The folder's own marker.
                if folder {
                    guard key.hasSuffix("/") else { throw HTTPRemote.invalidResponse }
                    key.removeLast()
                }
                let name = String(decoding: key.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
                guard !name.contains("/"), names.insert(name).inserted else { throw HTTPRemote.invalidResponse }
                try HTTPRemote.validate("/" + name, allowRoot: false)
                let modified = item["LastModified"].flatMap { precise.date(from: $0) ?? seconds.date(from: $0) }
                entries.append(.init(name: name, isDirectory: folder, isSymlink: false,
                                     size: folder ? nil : item["Size"].flatMap(UInt64.init), modified: modified, permissions: nil))
            }
            guard root["IsTruncated"] == "true" else {
                guard root["IsTruncated"] == "false" else { throw HTTPRemote.invalidResponse }
                return entries
            }
            guard let next = root["NextContinuationToken"], !next.isEmpty, tokens.insert(next).inserted else {
                throw HTTPRemote.invalidResponse
            }
            query["continuation-token"] = next
        }
    }

    func makeDirectory(path: String) async throws {
        try HTTPRemote.validate(path, allowRoot: false)
        try await requireVacant(path)
        try await http.send(http.request("PUT", path + "/", headers: ["If-None-Match": "*"], body: Data()), path: path)
    }

    func delete(path: String, isDirectory: Bool) async throws {
        try HTTPRemote.validate(path, allowRoot: false)
        if isDirectory, try await !list(path: path).isEmpty { throw RemoteFileSystemError.conflict(path) }
        try await http.send(http.request("DELETE", path + (isDirectory ? "/" : "")), path: path)
    }

    private func requireVacant(_ path: String) async throws {
        let parent = (path as NSString).deletingLastPathComponent
        if try await list(path: parent).contains(where: { $0.name == (path as NSString).lastPathComponent }) {
            throw RemoteFileSystemError.conflict(path)
        }
    }

    func upload(from localURL: URL, to path: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        try HTTPRemote.validate(path, allowRoot: false)
        let (file, size) = try HTTPRemote.source(localURL)
        defer { try? file.close() }
        var conditions = ["If-None-Match": "*"]
        do {
            try await requireVacant(path)
        } catch RemoteFileSystemError.conflict {
            if conflict == .skip { return .skipped }
            guard conflict == .replace else { throw RemoteFileSystemError.conflict(path) }
            let existing = try await http.send(http.request("HEAD", path), path: path)
            guard let tag = existing.etag else { throw RemoteFileSystemError.conflict(path) }
            conditions = ["If-Match": tag]
        }
        let replacing = conditions["If-Match"] != nil
        func read(_ count: Int) throws -> Data {
            if count == 0 { return Data() }
            guard let data = try file.read(upToCount: count), data.count == count else { throw POSIXError(.EIO) }
            return data
        }
        do {
            if size <= Self.partSize {
                let data = try read(Int(size))
                // Ask for a persisted whole-object checksum, distinct from the
                // request payload signature. F6 verifies it under the final name.
                conditions["x-amz-checksum-sha256"] = Data(SHA256.hash(data: data)).base64EncodedString()
                let put = try http.request("PUT", path, headers: conditions, body: data)
                try await http.send(put, path: path, replacing: replacing, progress: progress)
            } else {
                try await multipart(path, size: size, conditions: conditions) { query, offset, count in
                    let part = try http.request("PUT", path, query: query, body: read(count))
                    let reply = try await http.send(part, path: path, accepted: [200])
                    guard let tag = reply.etag else { throw HTTPRemote.invalidResponse }
                    progress(.init(path: path, bytesTransferred: offset + UInt64(count), totalBytes: size))
                    return tag
                }
            }
        } catch RemoteFileSystemError.conflict where conflict == .skip { return .skipped }
        progress(.init(path: path, bytesTransferred: size, totalBytes: size))
        return .completed
    }

    /// Copy parts with a source precondition. S3 CopyObject has no portable
    /// no-clobber destination condition, but CompleteMultipartUpload does.
    func rename(from source: String, to destination: String) async throws {
        try HTTPRemote.validate(source, allowRoot: false)
        try HTTPRemote.validate(destination, allowRoot: false)
        try await requireVacant(destination)
        let info = try await http.send(http.request("HEAD", source), path: source)
        guard let tag = info.etag, let size = UInt64(exactly: info.response.expectedContentLength) else {
            throw RemoteFileSystemError.unsupported("S3 ETag")
        }
        let condition = ["If-None-Match": "*"]
        let copiedTag: String?
        if size == 0 {
            let headers = condition.merging(Self.copyMetadata(info.response)) { current, _ in current }
            copiedTag = try await http.send(http.request("PUT", destination, headers: headers, body: Data()), path: destination).etag
        } else {
            copiedTag = try await multipart(destination, size: size, conditions: condition, metadata: info.response) { query, offset, count in
                let headers = ["x-amz-copy-source": HTTPRemote.encode("/" + http.options.bucket + source, path: true),
                               "x-amz-copy-source-if-match": tag,
                               "x-amz-copy-source-range": "bytes=\(offset)-\(offset + UInt64(count) - 1)"]
                let reply = try await http.send(http.request("PUT", destination, query: query, headers: headers), path: destination)
                guard let etag = try RemoteXML.parse(reply.data, root: "CopyPartResult")["ETag"] else {
                    throw HTTPRemote.invalidResponse
                }
                return etag
            }
        }
        let copied = try await http.send(http.request("HEAD", destination), path: destination)
        guard copied.response.expectedContentLength == info.response.expectedContentLength,
              let copiedTag, copied.etag == copiedTag else { throw HTTPRemote.invalidResponse }
        try await http.send(http.request("DELETE", source, headers: ["If-Match": tag]), path: source)
    }

    private static func copyMetadata(_ metadata: HTTPURLResponse?) -> [String: String] {
        var metadataHeaders: [String: String] = [:]
        for (key, value) in metadata?.allHeaderFields ?? [:] {
            guard let name = (key as? String)?.lowercased(), let value = value as? String,
                  name.hasPrefix("x-amz-meta-") || ["content-type", "content-encoding", "content-language",
                    "content-disposition", "cache-control", "expires"].contains(name) else { continue }
            metadataHeaders[name] = value
        }
        return metadataHeaders
    }

    @discardableResult
    private func multipart(_ path: String, size: UInt64, conditions: [String: String], metadata: HTTPURLResponse? = nil,
                           part: ([String: String], UInt64, Int) async throws -> String) async throws -> String {
        guard size <= UInt64(Self.partSize) * 10_000 else { throw RemoteFileSystemError.unsupported("S3 10,000 × 8 MiB") }
        let start = try await http.send(http.request("POST", path, query: ["uploads": ""], headers: Self.copyMetadata(metadata)), path: path)
        guard let id = try RemoteXML.parse(start.data, root: "InitiateMultipartUploadResult")["UploadId"], !id.isEmpty
        else { throw HTTPRemote.invalidResponse }
        let query = ["uploadId": id]
        do {
            var xml = "<CompleteMultipartUpload>"
            var offset: UInt64 = 0
            var number = 1
            while offset < size {
                try Task.checkCancellation()
                let count = min(Int(size - offset), Self.partSize)
                let tag = try await part(["uploadId": id, "partNumber": String(number)], offset, count)
                let escaped = tag.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                xml += "<Part><PartNumber>\(number)</PartNumber><ETag>\(escaped)</ETag></Part>"
                number += 1
                offset += UInt64(count)
            }
            xml += "</CompleteMultipartUpload>"
            var headers = conditions
            headers["Content-Type"] = "application/xml"
            let request = try http.request("POST", path, query: query, headers: headers, body: Data(xml.utf8))
            let reply = try await http.send(request, path: path, accepted: [200], replacing: conditions["If-Match"] != nil)
            // S3 can report a failure inside a 200 response.
            guard let tag = try RemoteXML.parse(reply.data, root: "CompleteMultipartUploadResult")["ETag"],
                  let strong = HTTPRemote.strongTag(tag) else { throw HTTPRemote.invalidResponse }
            return strong
        } catch {
            // Abort only this operation's upload ID, including on cancellation or revocation.
            await Task.detached {
                _ = try? await http.send(http.request("DELETE", path, query: query), path: path)
            }.value
            throw error
        }
    }

    func contentDigest(of path: String) async throws -> RemoteContentDigest? {
        try HTTPRemote.validate(path, allowRoot: false)
        let request = try http.request("HEAD", path, headers: ["x-amz-checksum-mode": "ENABLED"])
        let reply = try await http.send(request, path: path, accepted: [200, 400, 403, 501])
        guard reply.response.statusCode == 200,
              reply.response.value(forHTTPHeaderField: "x-amz-checksum-type") != "COMPOSITE",
              let encoded = reply.response.value(forHTTPHeaderField: "x-amz-checksum-sha256"),
              let digest = Data(base64Encoded: encoded) else { return nil }
        return RemoteContentDigest(algorithm: .sha256, bytes: digest)
    }
}
