import Foundation

struct WebDAVClient: HTTPFileSystem {
    let http: HTTPRemote

    func list(path: String) async throws -> [RemoteEntry] {
        let resources = try await properties(path, children: true)
        guard resources.first?.isDirectory == true else { throw RemoteFileSystemError.notFound(path) }
        return Array(resources.dropFirst())
    }

    private func properties(_ path: String, children: Bool) async throws -> [RemoteEntry] {
        try HTTPRemote.validate(path)
        let target = children && path != "/" ? path + "/" : path
        let body = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/>
        <d:getlastmodified/><d:getetag/></d:prop></d:propfind>
        """
        let request = try http.request("PROPFIND", target, headers: [
            "Depth": children ? "1" : "0", "Content-Type": "application/xml; charset=utf-8"
        ], body: Data(body.utf8))
        let reply = try await http.send(request, path: path, accepted: [207])
        let root = try RemoteXML.parse(reply.data, root: "multistatus")
        guard root.namespace == "DAV:", let url = request.url else { throw HTTPRemote.invalidResponse }
        let base = http.options.root + (path == "/" ? "" : path)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        var current: RemoteEntry?
        var names = Set<Data>()
        var items = [RemoteEntry]()
        for response in root.all("response") {
            guard let href = response["href"], let components = URLComponents(string: href),
                  components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
                  components.host == nil && components.scheme == nil ||
                    (components.scheme == "https" && components.host?.lowercased() == url.host?.lowercased() &&
                     (components.port ?? 443) == (url.port ?? 443)),
                  !components.percentEncodedPath.lowercased().contains("%2f"),
                  var full = components.percentEncodedPath.removingPercentEncoding else { throw HTTPRemote.invalidResponse }
            if !full.hasPrefix("/") { full = base + "/" + full }
            if full.hasSuffix("/") { full.removeLast() }
            let isSelf = full.utf8.elementsEqual(base.utf8)
            if !isSelf {
                guard children, full.utf8.starts(with: (base + "/").utf8) else { throw HTTPRemote.invalidResponse }
            }
            let name = isSelf ? "" : String(decoding: full.utf8.dropFirst(base.utf8.count + 1), as: UTF8.self)
            if !isSelf {
                guard !name.contains("/"), names.insert(Data(name.utf8)).inserted else { throw HTTPRemote.invalidResponse }
                try HTTPRemote.validate("/" + name, allowRoot: false)
            }
            let props = response.all("propstat").filter {
                $0["status"]?.split(separator: " ").dropFirst().first == "200"
            }.flatMap { $0.all("prop") }
            guard let type = props.compactMap({ $0.all("resourcetype").first }).first else { throw HTTPRemote.invalidResponse }
            let directory = !type.all("collection").isEmpty
            let size = props.compactMap { $0["getcontentlength"].flatMap(UInt64.init) }.first
            let modified = props.compactMap { $0["getlastmodified"].flatMap(formatter.date(from:)) }.first
            let tag = props.compactMap { $0["getetag"] }.first.flatMap(HTTPRemote.strongTag)
            let entry = RemoteEntry(httpName: name, isDirectory: directory, size: size, modified: modified, etag: tag)
            if isSelf {
                guard current == nil else { throw HTTPRemote.invalidResponse }
                current = entry
            } else { items.append(entry) }
        }
        guard let current else { throw HTTPRemote.invalidResponse }
        return [current] + items
    }

    func makeDirectory(path: String) async throws {
        try HTTPRemote.validate(path, allowRoot: false)
        try await http.send(http.request("MKCOL", path + "/", headers: ["If-None-Match": "*"]), path: path)
    }

    func download(from path: String, to destination: URL, conflict: RemoteConflictPolicy,
                  progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        let entry = try await properties(path, children: false)[0]
        guard !entry.isDirectory else { throw RemoteFileSystemError.unsupported("WebDAV collection GET") }
        return try await http.download(path, to: destination, conflict: conflict,
                                       expectedTag: entry.etag, expectedSize: entry.size, progress: progress)
    }

    func replacementTag(_ path: String) async throws -> String? {
        let entry = try await properties(path, children: false)[0]
        return entry.isDirectory ? nil : entry.etag
    }

    func validateRemoval(_ path: String, etag: String) async throws {
        let item = try await properties(path, children: false)[0]
        guard !item.isDirectory, item.etag == etag else { throw RemoteFileSystemError.conflict(path) }
    }

    func delete(path: String, isDirectory: Bool) async throws {
        try HTTPRemote.validate(path, allowRoot: false)
        // WebDAV DELETE on a collection is recursive. Verify the kind and
        // emptiness first, and bind the request to that representation.
        let resources = try await properties(path, children: isDirectory)
        guard resources.count == 1, resources[0].isDirectory == isDirectory,
              let tag = resources[0].etag else { throw RemoteFileSystemError.conflict(path) }
        let request = try http.request("DELETE", isDirectory ? path + "/" : path, headers: ["If-Match": tag])
        try await http.send(request, path: path)
    }

    func rename(from source: String, to destination: String) async throws {
        try await transfer("MOVE", source, destination)
    }

    func copy(from source: String, to destination: String) async throws {
        try await transfer("COPY", source, destination)
    }

    private func transfer(_ method: String, _ source: String, _ destination: String,
                          sourceTag: String? = nil, replacing tag: String? = nil) async throws {
        try HTTPRemote.validate(source, allowRoot: false)
        try HTTPRemote.validate(destination, allowRoot: false)
        let url = try http.url(destination).absoluteString
        var headers = ["Destination": url, "Overwrite": tag == nil ? "F" : "T"]
        if let sourceTag { headers["If-Match"] = sourceTag }
        if let tag { headers["If"] = "<\(url)> ([\(tag)])" }
        try await http.send(http.request(method, source, headers: headers), path: destination, replacing: tag != nil)
    }

    func upload(from localURL: URL, to path: String, conflict: RemoteConflictPolicy,
                progress: @escaping @Sendable (RemoteTransferProgress) -> Void) async throws -> RemoteTransferOutcome {
        try HTTPRemote.validate(path, allowRoot: false)
        let (file, size) = try HTTPRemote.source(localURL)
        defer { try? file.close() }
        var replace: String?
        do {
            let resource = try await properties(path, children: false)[0]
            if conflict == .skip { return .skipped }
            guard conflict == .replace, !resource.isDirectory, let tag = resource.etag else {
                throw RemoteFileSystemError.conflict(path)
            }
            replace = tag
        } catch RemoteFileSystemError.notFound { }
        if let approved = HTTPRemote.approvedETag, replace != approved { throw RemoteFileSystemError.conflict(path) }
        let parent = (path as NSString).deletingLastPathComponent
        let staged = (parent == "/" ? "" : parent) + "/.ws-\(UUID())"
        var put = try http.request("PUT", staged, headers: ["If-None-Match": "*", "Content-Length": String(size),
                                                            "Content-Type": "application/octet-stream"])
        // Open the delivered descriptor, never the source pathname a second time.
        guard let stream = InputStream(fileAtPath: "/dev/fd/\(file.fileDescriptor)") else { throw POSIXError(.EIO) }
        put.httpBodyStream = stream
        let reply = try await http.send(put, path: path, progress: progress)
        let tag: String
        if let uploaded = reply.etag {
            tag = uploaded
        } else {
            // PUT may omit ETag. In that case, prove ownership by reading back
            // the entire temporary resource before using its validator.
            do {
                let comparison = try LocalComparison(localURL)
                defer { comparison.close() }
                let check = try await http.send(http.request("GET", staged), path: staged, accepted: [200], comparison: comparison)
                guard let verified = check.etag else { throw HTTPRemote.invalidResponse }
                tag = verified
            } catch {
                throw RemoteFileSystemError.stagedUploadKept(StagedEntry.kept(at: staged), after: error)
            }
        }
        do {
            try await transfer("MOVE", staged, path, sourceTag: tag, replacing: replace)
        } catch {
            do {
                try await Task.detached {
                    let cleanup = try http.request("DELETE", staged, headers: ["If-Match": tag])
                    try await http.send(cleanup, path: staged, accepted: [200, 204, 404])
                }.value
            } catch { throw RemoteFileSystemError.io(StagedEntry.kept(at: staged)) }
            if case RemoteFileSystemError.conflict = error, conflict == .skip { return .skipped }
            throw error
        }
        progress(.init(path: path, bytesTransferred: size, totalBytes: size))
        return .completed
    }

    func contentDigest(of path: String) async throws -> RemoteContentDigest? {
        try HTTPRemote.validate(path, allowRoot: false)
        let result = try await http.send(http.request("HEAD", path, headers: ["Want-Digest": "SHA-256"]),
                                         path: path, accepted: [200, 405, 501])
        guard result.response.statusCode == 200, let header = result.response.value(forHTTPHeaderField: "Digest") else { return nil }
        for item in header.split(separator: ",") {
            let fields = item.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if fields.count == 2, fields[0].lowercased() == "sha-256", let data = Data(base64Encoded: String(fields[1])) {
                return RemoteContentDigest(algorithm: .sha256, bytes: data)
            }
        }
        return nil
    }
}
