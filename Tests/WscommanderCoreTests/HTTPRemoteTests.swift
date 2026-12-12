import Foundation
import XCTest
import os
@testable import WscommanderCore

private final class FixtureHTTP: URLProtocol {
    struct Response {
        let status: Int
        let headers: [String: String]
        let bytes: Data
        init(_ status: Int = 200, _ body: String = "", headers: [String: String] = [:]) {
            self.status = status
            self.headers = headers
            bytes = Data(body.utf8)
        }
    }

    private static let lock = NSLock()
    private static var handlers = [(URLRequest) -> Response]()

    static func expect(_ steps: [(URLRequest) -> Response]) {
        lock.withLock {
            XCTAssertTrue(handlers.isEmpty)
            handlers = steps
        }
    }

    static func finish() {
        lock.withLock {
            XCTAssertTrue(handlers.isEmpty, "\(handlers.count) unconsumed requests")
            handlers = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let step = Self.lock.withLock { Self.handlers.isEmpty ? nil : Self.handlers.removeFirst() }
        guard let step else {
            XCTFail("Unexpected HTTP request")
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let reply = step(request)
        if reply.status == 0 {
            client?.urlProtocol(self, didFailWithError: URLError(.serverCertificateUntrusted))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.bytes.isEmpty {
            client?.urlProtocol(self, didLoad: reply.bytes.prefix(2))
            client?.urlProtocol(self, didLoad: reply.bytes.dropFirst(2))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

private actor FixtureSecrets: RemoteCredentialStore {
    var values: [String: String] = [:]
    func password(for id: String) -> String? { values[id] }
    func setPassword(_ password: String, for id: String) { values[id] = password }
    func removePassword(for id: String) { values[id] = nil }
}

final class HTTPRemoteTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let empty = "<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>"
    private let dav = """
    <d:multistatus xmlns:d="DAV:">
    <d:response><d:href>/dav/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
    <d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
    <d:response><d:href>https://files.example/dav/a%20b%2B%23%25</d:href>
    <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>5</d:getcontentlength><d:getetag>"v1"</d:getetag></d:prop>
    <d:status>HTTP/1.1 200 OK</d:status></d:propstat>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 404 Missing</d:status></d:propstat>
    </d:response></d:multistatus>
    """

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        FixtureHTTP.finish()
        try? FileManager.default.removeItem(at: folder)
    }

    private func client(_ kind: RemoteProtocol, virtual: Bool = false, bearer: Bool = false) throws -> HTTPRemote {
        let options: RemoteHTTPOptions = kind == .s3 ? .init(bucket: "bucket", region: "auto", virtualHost: virtual) :
            .init(authentication: bearer ? .bearer : .basic)
        let profile = try RemoteConnectionProfile.https(kind: kind,
            endpoint: kind == .s3 ? "https://files.example:9443" : "https://files.example/dav/",
            username: bearer ? "" : "fixture-id", options: options)
        return try HTTPRemote(profile: profile, secret: "fixture-secret", protocolClasses: [FixtureHTTP.self])
    }

    func testSigV4FixedVectorAndAddressing() throws {
        let http = try client(.s3)
        let url = try http.url("/a b+%", query: ["list-type": "2", "continuation-token": "+=/"])
        XCTAssertEqual(url.absoluteString, "https://files.example:9443/bucket/a%20b%2B%25?continuation-token=%2B%3D%2F&list-type=2")
        var request = URLRequest(url: url)
        try S3Signature.sign(&request, profile: http.profile, secret: http.secret,
                             date: XCTUnwrap(ISO8601DateFormatter().date(from: "2024-12-01T00:00:00Z")))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),
            "AWS4-HMAC-SHA256 Credential=fixture-id/20241201/auto/s3/aws4_request,SignedHeaders=host;x-amz-content-sha256;x-amz-date,Signature=e92f5ec60ffc8845718418c4ac63b98a8b092d3c6df1bb9eb0036fd82bdcefb5")
        XCTAssertEqual(try client(.s3, virtual: true).url("/č?").absoluteString, "https://bucket.files.example:9443/%C4%8D%3F")
    }

    func testProfilesRejectUnsafeEndpointsAndScopeSecrets() async throws {
        for endpoint in ["http://files.example", "https://u:p@files.example", "https://files.example#x",
                         "https://files.example/?token=hidden", "https://files.example/a/%2e%2e/b",
                         "https://files.example/a%2Fb", "https://files.example:65536/"] {
            XCTAssertThrowsError(try RemoteConnectionProfile.https(kind: .webdav, endpoint: endpoint, username: "u", options: .init()))
        }
        XCTAssertThrowsError(try RemoteConnectionProfile.https(kind: .webdav, endpoint: "https://files.example",
                                                              username: "u", options: .init(certificateSHA256: "invalid")))
        let http = try client(.s3)
        let store = FixtureSecrets()
        await store.setPassword(http.secret, for: http.profile.credentialID)
        let data = try JSONEncoder().encode(http.profile)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(http.secret))
        let saved = try JSONDecoder().decode(RemoteConnectionProfile.self, from: data)
        XCTAssertEqual(saved, http.profile)
        let instance = try await saved.makeFileSystem(credentials: store)
        XCTAssertTrue(instance is S3Client)
        var edited = saved
        edited.host = "other.example"
        do { _ = try await edited.makeFileSystem(credentials: store); XCTFail() }
        catch RemoteFileSystemError.authenticationFailed {}
        XCTAssertEqual(AutomationRemoteProfile(profile: saved, isConnected: true).username, "")
        let router = PaneLocationRouter(remote: RemotePaneLocationProvider(profiles: [saved], credentials: store))
        XCTAssertEqual(router.displayString(for: .remote(profileID: saved.id, path: "/a #")), "s3://files.example:9443/bucket/a%20%23")
    }

    func testS3ListingPaginatesPreservingEncodedKeys() async throws {
        let s3 = S3Client(http: try client(.s3))
        FixtureHTTP.expect([{ request in
            XCTAssertEqual(request.url?.query, "delimiter=%2F&encoding-type=url&list-type=2&prefix=docs%2F")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("AWS4-HMAC-SHA256") == true)
            return .init(200, """
            <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><EncodingType>url</EncodingType>
            <Contents><Key>docs%2F</Key></Contents><Contents><Key>docs%2Fa%20%23%2B%25</Key><Size>5</Size>
            <LastModified>2024-12-01T00:00:00.000Z</LastModified></Contents>
            <IsTruncated>true</IsTruncated><NextContinuationToken>+/=&amp;</NextContinuationToken></ListBucketResult>
            """)
        }, { request in
            XCTAssertTrue(request.url?.query?.contains("continuation-token=%2B%2F%3D%26") == true)
            return .init(200, "<ListBucketResult><CommonPrefixes><Prefix>docs/č/</Prefix></CommonPrefixes><IsTruncated>false</IsTruncated></ListBucketResult>")
        }])
        let entries = try await s3.list(path: "/docs")
        XCTAssertEqual(entries.map(\.name), ["a #+%", "č"])
        XCTAssertEqual(entries.first?.size, 5)
        XCTAssertNotNil(entries.first?.modified)
        XCTAssertTrue(entries[1].isDirectory)
    }

    func testMultipartAndAbortOnEmbeddedFailure() async throws {
        let s3 = S3Client(http: try client(.s3))
        let file = folder.appendingPathComponent("payload")
        try Data(repeating: 7, count: 8 * 1024 * 1024 + 3).write(to: file)
        for fail in [false, true] {
            var steps: [(URLRequest) -> FixtureHTTP.Response] = [
                { _ in .init(200, self.empty) },
                { request in
                    XCTAssertEqual(request.url?.query, "uploads=")
                    return .init(200, "<InitiateMultipartUploadResult><UploadId>+&amp;=</UploadId></InitiateMultipartUploadResult>")
                },
                { request in
                    XCTAssertEqual(request.url?.query, "partNumber=1&uploadId=%2B%26%3D")
                    return .init(headers: ["ETag": "\"first\""])
                },
                { request in
                    XCTAssertEqual(request.url?.query, "partNumber=2&uploadId=%2B%26%3D")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "x-amz-content-sha256"), HTTPRemote.hash(Data([7, 7, 7])))
                    return .init(headers: ["ETag": "\"second\""])
                },
                { request in
                    XCTAssertEqual(request.httpMethod, "POST")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "*")
                    return .init(200, fail ? "<Error/>" : " \n\t<?xml version=\"1.0\"?><CompleteMultipartUploadResult><ETag>&quot;final&quot;</ETag></CompleteMultipartUploadResult>")
                }
            ]
            if fail {
                steps.append { request in
                    XCTAssertEqual(request.httpMethod, "DELETE")
                    XCTAssertEqual(request.url?.query, "uploadId=%2B%26%3D")
                    return .init(204)
                }
            }
            FixtureHTTP.expect(steps)
            do { _ = try await s3.upload(from: file, to: "/a +"); XCTAssertFalse(fail) }
            catch RemoteFileSystemError.invalidResponse { XCTAssertTrue(fail) }
        }
    }

    func testWebDAVListingAndFileOperations() async throws {
        let fs = WebDAVClient(http: try client(.webdav))
        FixtureHTTP.expect([{ request in
            XCTAssertEqual(request.httpMethod, "PROPFIND")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Depth"), "1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic " + Data("fixture-id:fixture-secret".utf8).base64EncodedString())
            return .init(207, self.dav)
        }, { request in
            XCTAssertEqual(request.httpMethod, "MKCOL")
            return .init(201)
        }, { request in
            XCTAssertEqual(request.httpMethod, "COPY")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Overwrite"), "F")
            return .init(201)
        }, { request in
            XCTAssertEqual(request.httpMethod, "MOVE")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Destination"), "https://files.example/dav/a%23%3F")
            return .init(412)
        }])
        let entries = try await fs.list(path: "/")
        XCTAssertEqual(entries.map(\.name), ["a b+#%"])
        XCTAssertFalse(entries[0].isDirectory)
        XCTAssertEqual(entries[0].size, 5)
        try await fs.makeDirectory(path: "/test")
        try await fs.copy(from: "/a", to: "/b")
        do { try await fs.rename(from: "/a", to: "/a#?"); XCTFail() }
        catch RemoteFileSystemError.conflict("/a#?") {}
    }

    func testWebDAVPutPublishesConditionally() async throws {
        let fs = WebDAVClient(http: try client(.webdav, bearer: true))
        let file = folder.appendingPathComponent("payload")
        try Data("hello".utf8).write(to: file)
        FixtureHTTP.expect([{ _ in .init(404) }, { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-secret")
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "*")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Length"), "5")
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 8)
                XCTAssertEqual(stream.read(&bytes, maxLength: 8), 5)
                XCTAssertEqual(Data(bytes.prefix(5)), Data("hello".utf8))
            } else { XCTAssertEqual(request.httpBody, Data("hello".utf8)) }
            return .init(201, headers: ["ETag": "\"new\""])
        }, { request in
            XCTAssertEqual(request.httpMethod, "MOVE")
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"new\"")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Overwrite"), "F")
            return .init(201)
        }])
        _ = try await fs.upload(from: file, to: "/file")
    }

    func testErrorsRedirectsAndUnsafeChildrenAreRejected() async throws {
        let fs = WebDAVClient(http: try client(.webdav))
        for status in [301, 401, 403, 404, 500] {
            FixtureHTTP.expect([{ _ in .init(status, "fixture-secret", headers: ["Location": "https://other.example"]) }])
            do { _ = try await fs.list(path: "/"); XCTFail() }
            catch let error as RemoteFileSystemError {
                XCTAssertFalse(error.localizedDescription.contains("fixture-secret"))
                if status == 401 { XCTAssertEqual(error, .authenticationFailed) }
                if status == 403 { XCTAssertEqual(error, .permissionDenied("/")) }
                if status == 404 { XCTAssertEqual(error, .notFound("/")) }
            }
        }
        for href in ["../other", "%2E%2E", "child%2Fsub", "https://other.example/dav/a"] {
            let xml = dav.replacingOccurrences(of: "https://files.example/dav/a%20b%2B%23%25", with: href)
            FixtureHTTP.expect([{ _ in .init(207, xml) }])
            do { _ = try await fs.list(path: "/"); XCTFail() } catch is RemoteFileSystemError {}
        }
    }

    func testUntrustedTLSAndTruncatedGETLeaveNoOutput() async throws {
        let fs = S3Client(http: try client(.s3))
        let file = folder.appendingPathComponent("payload")
        FixtureHTTP.expect([{ _ in .init(0) }, { _ in .init(200, "short", headers: ["Content-Length": "256"]) }])
        do { _ = try await fs.download(from: "/key", to: file); XCTFail() }
        catch RemoteFileSystemError.certificateRejected {}
        do { _ = try await fs.download(from: "/key", to: file); XCTFail() }
        catch is RemoteFileSystemError {}
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    func testS3ListingRejectsRepeatedTokenAndAmbiguousNames() async throws {
        let fs = S3Client(http: try client(.s3))
        let page = "<ListBucketResult><IsTruncated>true</IsTruncated><NextContinuationToken>same</NextContinuationToken></ListBucketResult>"
        FixtureHTTP.expect([{ _ in .init(200, page) }, { _ in .init(200, page) }, { _ in
            .init(200, "<ListBucketResult><Contents><Key>dir</Key></Contents><CommonPrefixes><Prefix>dir/</Prefix></CommonPrefixes><IsTruncated>false</IsTruncated></ListBucketResult>")
        }])
        for _ in 0..<2 {
            do { _ = try await fs.list(path: "/"); XCTFail() } catch RemoteFileSystemError.invalidResponse {}
        }
    }

    func testRevocationDuringWebDAVUploadCleansOnlyStagedVersion() async throws {
        let allowed = OSAllocatedUnfairLock(initialState: true)
        let authority = OperationAuthority(holds: { allowed.withLock { $0 } })
        let fs = WebDAVClient(http: try client(.webdav))
        let file = folder.appendingPathComponent("file")
        try Data("data".utf8).write(to: file)
        FixtureHTTP.expect([{ _ in .init(404) }, { _ in
            allowed.withLock { $0 = false }
            return .init(201, headers: ["ETag": "\"stage\""])
        }, { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertTrue(request.url?.path.hasPrefix("/dav/.ws-") == true)
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"stage\"")
            return .init(204)
        }])
        do {
            _ = try await OperationAuthority.$current.withValue(authority) { try await fs.upload(from: file, to: "/file") }
            XCTFail("Published after revocation")
        } catch is OperationAuthority.Revoked {}
    }

    func testS3QueueMovesOnlyAfterWholeObjectChecksum() async throws {
        let http = try client(.s3)
        let fs = S3Client(http: http)
        let provider = RemotePaneLocationProvider(profiles: [http.profile]) { _ in fs }
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(remote: provider))
        for verified in [false, true] {
            let file = folder.appendingPathComponent("hello")
            try Data("hello".utf8).write(to: file)
            let digest = "LPJNul+wow4m6DsqxbninhsWHlwfp0JecwQzYpOLmCQ="
            FixtureHTTP.expect([{ _ in .init(200, self.empty) }, { _ in .init(200, self.empty) }, { request in
                XCTAssertEqual(request.httpMethod, "PUT")
                XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "*")
                XCTAssertEqual(request.value(forHTTPHeaderField: "x-amz-checksum-sha256"), digest)
                return .init()
            }, { request in
                XCTAssertEqual(request.httpMethod, "HEAD")
                return .init(headers: verified ? ["x-amz-checksum-sha256": digest] : ["ETag": "\"opaque\""])
            }])
            let id = await queue.enqueue(.move([.local(file)], to: .remote(profileID: http.profile.id, path: "/")))
            await queue.waitUntilFinished(id)
            let row = await queue.paneSnapshot()?.operations.first { $0.id == id }
            XCTAssertEqual(row?.state, .completed)
            XCTAssertEqual(FileManager.default.fileExists(atPath: file.path), !verified)
        }
    }

    func testWebDAVSameAccountServerSideQueueTransfer() async throws {
        let http = try client(.webdav)
        let fs = WebDAVClient(http: http)
        let provider = RemotePaneLocationProvider(profiles: [http.profile]) { _ in fs }
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(remote: provider))
        for move in [false, true] {
            FixtureHTTP.expect([{ request in
                XCTAssertEqual(request.httpMethod, move ? "MOVE" : "COPY")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Destination"), "https://files.example/dav/other/file")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Overwrite"), "F")
                return .init(201)
            }])
            let operation = PaneOperation(kind: move ? .move : .copy, sources: [.remote(profileID: http.profile.id, path: "/file")],
                                          destination: .remote(profileID: http.profile.id, path: "/other"))
            let id = await queue.enqueue(operation)
            await queue.waitUntilFinished(id)
            let row = await queue.paneSnapshot()?.operations.first { $0.id == id }
            XCTAssertEqual(row?.state, .completed)
        }
    }

    func testPaneMoveReadsBackBeforeConditionalDelete() async throws {
        let http = try client(.webdav)
        let fs = WebDAVClient(http: http)
        let provider = RemotePaneLocationProvider(profiles: [http.profile]) { _ in fs }
        let queue = FileOperationQueue(paneOperations: PaneFileOperations(remote: provider))
        let get: (URLRequest) -> FixtureHTTP.Response = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.absoluteString, "https://files.example/dav/a%20b%2B%23%25")
            return .init(200, "hello", headers: ["Content-Length": "5", "ETag": "\"v1\""])
        }
        let fileOnly = "<d:multistatus xmlns:d=\"DAV:\">" + dav.components(separatedBy: "</d:response>")[1] + "</d:response></d:multistatus>"
        FixtureHTTP.expect([{ _ in .init(207, self.dav) }, { _ in .init(207, fileOnly) }, get, get, { _ in .init(207, fileOnly) }, { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"v1\"")
            return .init(204)
        }])
        let listing = try await provider.list(.remote(profileID: http.profile.id, path: "/"))
        XCTAssertEqual(listing.entries.map(\.name), ["a b+#%"])
        let id = await queue.enqueue(.move([.remote(profileID: http.profile.id, path: "/a b+#%")], to: .local(folder)))
        await queue.waitUntilFinished(id)
        let row = await queue.paneSnapshot()?.operations.first { $0.id == id }
        XCTAssertEqual(row?.state, .completed)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("a b+#%")), Data("hello".utf8))
    }

    private func provider(_ fs: any HTTPFileSystem) -> RemotePaneLocationProvider {
        RemotePaneLocationProvider(profiles: [fs.http.profile]) { _ in fs }
    }

    private func davEntry(_ path: String, directory: Bool = false, tag: String = "v1") -> String {
        """
        <response><href>/dav/\(path)</href><propstat><prop>
        <resourcetype>\(directory ? "<collection/>" : "")</resourcetype><getetag>"\(tag)"</getetag>
        </prop><status>HTTP/1.1 200 OK</status></propstat></response>
        """
    }

    private func multistatus(_ entries: String) -> FixtureHTTP.Response {
        .init(207, "<multistatus xmlns=\"DAV:\">\(entries)</multistatus>")
    }

    private func page(_ contents: String, next: String? = nil) -> FixtureHTTP.Response {
        let token = next.map { "<NextContinuationToken>\($0)</NextContinuationToken>" } ?? ""
        return .init(200, """
        <ListBucketResult><EncodingType>url</EncodingType>\(contents)
        <IsTruncated>\(next != nil)</IsTruncated>\(token)</ListBucketResult>
        """)
    }

    func testMoveNeverRemovesTruncatedOrChangedReadback() async throws {
        let fs = S3Client(http: try client(.s3))
        let queue = PaneOperationQueue(executor: PaneFileOperations(remote: provider(fs)))
        for (length, tag) in [("10", "v2"), ("10", "v1"), ("5", "v2")] {
            let name = "file-\(length)-\(tag)"
            FixtureHTTP.expect([{ _ in
                .init(200, "hello", headers: ["Content-Length": "5", "ETag": "\"v1\""])
            }, { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"v1\"")
                return .init(200, "hello", headers: ["Content-Length": length, "ETag": "\"\(tag)\""])
            }])
            let id = await queue.enqueue(.move([.remote(profileID: fs.http.profile.id, path: "/" + name)], to: .local(folder)))
            await queue.waitUntilFinished(id)
            let row = await queue.snapshot().operations.first { $0.id == id }
            guard case .failed = row?.report?.items.first?.outcome else { return XCTFail("Unverified move succeeded") }
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name)), Data("hello".utf8))
        }
    }

    func testComparisonPreservesHTTPFailureAndRejectsShortWebDAVStage() async throws {
        let fs = WebDAVClient(http: try client(.webdav))
        let file = folder.appendingPathComponent("payload")
        try Data("hello".utf8).write(to: file)
        FixtureHTTP.expect([{ _ in .init(503, "busy") }, { _ in .init(404) }, { _ in .init(201) }, { request in
            XCTAssertEqual(request.httpMethod, "GET")
            return .init(200, "hello", headers: ["Content-Length": "10", "ETag": "\"v2\""])
        }])
        do { try await fs.removeDownloadedFile("/file", matching: file); XCTFail() }
        catch RemoteFileSystemError.invalidResponse("HTTP 503") {}
        do { _ = try await fs.upload(from: file, to: "/file"); XCTFail("Published a short readback") }
        catch RemoteFileSystemError.io(let message) { XCTAssertTrue(message.contains(".ws-")) }
    }

    func testWebDAVFolderCannotBecomeAnHTMLFileInEitherQueueMode() async throws {
        let fs = WebDAVClient(http: try client(.webdav))
        let remote = provider(fs)
        let queue = PaneOperationQueue(executor: PaneFileOperations(remote: remote))
        let parent = davEntry("", directory: true)
        let child = davEntry("docs/", directory: true)
        for foreground in [false, true] {
            var steps: [(URLRequest) -> FixtureHTTP.Response] = [{ _ in self.multistatus(parent + child) }]
            if foreground { steps.append { _ in self.multistatus(parent + child) } }
            steps.append { request in
                XCTAssertEqual(request.httpMethod, "PROPFIND")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Depth"), "0")
                return self.multistatus(child)
            }
            FixtureHTTP.expect(steps)
            let entry = try await remote.list(.remote(profileID: fs.http.profile.id, path: "/")).entries[0]
            XCTAssertEqual(entry.kind, .directory)
            let operation = PaneOperation.copy([entry.reference], to: .local(folder))
            if foreground {
                let started = await queue.startForeground(operation)
                XCTAssertEqual(started, .started)
            } else { _ = await queue.enqueue(operation) }
            await queue.waitUntilFinished(operation.id)
            let row = await queue.snapshot().operations.first { $0.id == operation.id }
            guard case .failed = row?.report?.items.first?.outcome else { return XCTFail("Copied a collection") }
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        }
    }

    func testWebDAVReplacementIsBoundToTheVersionBeforeApproval() async throws {
        let fs = WebDAVClient(http: try client(.webdav))
        let operations = PaneFileOperations(remote: provider(fs))
        let file = folder.appendingPathComponent("file")
        try Data("hello".utf8).write(to: file)
        for version in ["v2", "missing", "v1"] {
            let approved = OSAllocatedUnfairLock(initialState: false)
            var steps: [(URLRequest) -> FixtureHTTP.Response] = [{ _ in
                self.multistatus(self.davEntry("", directory: true) + self.davEntry("file"))
            }, { request in
                XCTAssertTrue(approved.withLock { $0 })
                XCTAssertEqual(request.httpMethod, "PROPFIND")
                return version == "missing" ? .init(404) : self.multistatus(self.davEntry("file", tag: version))
            }]
            if version == "v1" {
                steps.append { _ in .init(201, headers: ["ETag": "\"stage\""]) }
                steps.append { request in
                    XCTAssertEqual(request.httpMethod, "MOVE")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "If"), "<https://files.example/dav/file> ([\"v1\"])")
                    return .init(204)
                }
            }
            FixtureHTTP.expect(steps)
            let report = await operations.perform(.copy([.local(file)], to: .remote(profileID: fs.http.profile.id, path: "/")),
                resolveConflict: { conflict in
                    XCTAssertTrue(conflict.canOverwrite)
                    approved.withLock { $0 = true }
                    return .replace
                })
            XCTAssertTrue(approved.withLock { $0 })
            XCTAssertEqual(report.items.first?.outcome == .completed, version == "v1")
        }
    }

    func testS3ReplacementFetchesMissingValidatorBeforeApprovalAndRejectsChanges() async throws {
        let fs = S3Client(http: try client(.s3))
        let operations = PaneFileOperations(remote: provider(fs))
        let file = folder.appendingPathComponent("file")
        try Data("hello".utf8).write(to: file)
        let listed = page("<Contents><Key>file</Key><Size>5</Size></Contents>")
        for version in ["v2", "v1"] {
            let approved = OSAllocatedUnfairLock(initialState: false)
            var steps: [(URLRequest) -> FixtureHTTP.Response] = [{ _ in listed }, { request in
                XCTAssertEqual(request.httpMethod, "HEAD")
                XCTAssertFalse(approved.withLock { $0 })
                return .init(headers: ["ETag": "\"v1\""])
            }, { _ in listed }, { request in
                XCTAssertEqual(request.httpMethod, "HEAD")
                XCTAssertTrue(approved.withLock { $0 })
                return .init(headers: ["ETag": "\"\(version)\""])
            }]
            if version == "v1" {
                steps.append { request in
                    XCTAssertEqual(request.httpMethod, "PUT")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"v1\"")
                    return .init()
                }
            }
            FixtureHTTP.expect(steps)
            let report = await operations.perform(.copy([.local(file)], to: .remote(profileID: fs.http.profile.id, path: "/")),
                resolveConflict: { conflict in
                    XCTAssertTrue(conflict.canOverwrite)
                    approved.withLock { $0 = true }
                    return .replace
                })
            XCTAssertTrue(approved.withLock { $0 })
            XCTAssertEqual(report.items.first?.outcome == .completed, version == "v1")
        }
    }
}

extension HTTPRemoteTests {
    func testS3ListedValidatorAndLateConflictBothPinThePrePromptVersion() async throws {
        let fs = S3Client(http: try client(.s3))
        let file = folder.appendingPathComponent("file")
        try Data("hello".utf8).write(to: file)
        let operations = PaneFileOperations(remote: provider(fs))
        let v1 = page("<Contents><Key>file</Key><ETag>\"v1\"</ETag></Contents>")
        let v2 = page("<Contents><Key>file</Key><ETag>\"v2\"</ETag></Contents>")
        for late in [false, true] {
            let approved = OSAllocatedUnfairLock(initialState: false)
            var steps: [(URLRequest) -> FixtureHTTP.Response] = []
            if late {
                steps.append { _ in self.page("") }
                steps.append { _ in v1 }
                steps.append { request in
                    XCTAssertEqual(request.httpMethod, "HEAD")
                    XCTAssertFalse(approved.withLock { $0 })
                    return .init(headers: ["ETag": "\"v1\""])
                }
            } else { steps.append { _ in v1 } }
            steps.append { request in
                XCTAssertTrue(approved.withLock { $0 })
                XCTAssertEqual(request.httpMethod, "GET")
                return v2
            }
            steps.append { request in
                XCTAssertEqual(request.httpMethod, "HEAD")
                return .init(headers: ["ETag": "\"v2\""])
            }
            FixtureHTTP.expect(steps)
            let report = await operations.perform(.copy([.local(file)], to: .remote(profileID: fs.http.profile.id, path: "/")),
                resolveConflict: { conflict in
                    XCTAssertTrue(conflict.canOverwrite)
                    approved.withLock { $0 = true }
                    return .replace
                })
            guard case .failed = report.items.first?.outcome else { return XCTFail("Overwrote changed destination") }
        }
    }

    func testCancelledMultipartAbortsOnlyItsUpload() async throws {
        let fs = S3Client(http: try client(.s3))
        let file = folder.appendingPathComponent("payload")
        try Data(repeating: 2, count: 8 * 1024 * 1024 + 1).write(to: file)
        FixtureHTTP.expect([{ _ in self.page("") }, { _ in
            .init(200, "<InitiateMultipartUploadResult><UploadId>fixture</UploadId></InitiateMultipartUploadResult>")
        }, { _ in .init(headers: ["ETag": "\"part\""]) }, { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.query, "uploadId=fixture")
            return .init(204)
        }])
        let transfer = Task {
            try await fs.upload(from: file, to: "/large", conflict: .fail) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { _ = try await transfer.value; XCTFail("Cancelled transfer completed") }
        catch is CancellationError {}
    }

    func testSmallS3RenameCopiesWholeSourceAndVerifiesBeforeDelete() async throws {
        let fs = S3Client(http: try client(.s3))
        FixtureHTTP.expect([{ _ in self.page("<Contents><Key>small</Key><Size>5</Size></Contents>") }, { request in
            XCTAssertEqual(request.httpMethod, "HEAD")
            return .init(headers: ["ETag": "\"source\"", "Content-Length": "5"])
        }, { _ in
            .init(200, "<InitiateMultipartUploadResult><UploadId>fixture</UploadId></InitiateMultipartUploadResult>")
        }, { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-amz-copy-source"), "/bucket/small")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-amz-copy-source-if-match"), "\"source\"")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-amz-copy-source-range"))
            return .init(200, "<CopyPartResult><ETag>\"part\"</ETag></CopyPartResult>")
        }, { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "*")
            return .init(200, " \r\n <?xml version=\"1.0\"?><CompleteMultipartUploadResult><ETag>\"dest\"</ETag></CompleteMultipartUploadResult>")
        }, { request in
            XCTAssertEqual(request.httpMethod, "HEAD")
            XCTAssertEqual(request.url?.path, "/bucket/new")
            return .init(headers: ["ETag": "\"dest\"", "Content-Length": "5"])
        }, { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.path, "/bucket/small")
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"source\"")
            return .init(204)
        }])
        try await fs.rename(from: "/small", to: "/new")
    }

    func testS3OnlyDeletesProvenEmptyMarkerWithStrongPrecondition() async throws {
        let fs = S3Client(http: try client(.s3))
        func marker(_ size: String, _ tag: String) -> String {
            "<Contents><Key>folder%2F</Key><Size>\(size)</Size><ETag>\(tag)</ETag></Contents>"
        }
        let good = marker("0", "\"v1\"")
        for contents in ["", marker("99", "\"v1\""), marker("0", ""), marker("0", "W/\"weak\""),
                         marker("", "\"v1\""), good + "<Contents><Key>folder%2Ffile</Key></Contents>"] {
            FixtureHTTP.expect([{ _ in self.page(contents) }])
            do { try await fs.delete(path: "/folder", isDirectory: true); XCTFail("Unproven marker was deleted") }
            catch RemoteFileSystemError.conflict("/folder") {}
        }
        FixtureHTTP.expect([{ _ in self.page(good, next: "next") }, { _ in self.page("") }, { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertTrue(request.url?.absoluteString.hasSuffix("/bucket/folder/") == true)
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Match"), "\"v1\"")
            return .init(412)
        }])
        do { try await fs.delete(path: "/folder", isDirectory: true); XCTFail("Replaced marker deleted") }
        catch RemoteFileSystemError.conflict("/folder") {}
    }

    func testPrefixRenameIsUnavailableAndRejectedBeforeCopy() async throws {
        let fs = S3Client(http: try client(.s3))
        let remote = provider(fs)
        let listing = page("<CommonPrefixes><Prefix>docs/</Prefix></CommonPrefixes>")
        FixtureHTTP.expect([{ _ in listing }, { _ in listing }])
        let pane = try await remote.list(.remote(profileID: fs.http.profile.id, path: "/"))
        XCTAssertFalse(pane.capabilities.contains(.rename))
        let report = await PaneFileOperations(remote: remote).perform(.rename(pane.entries[0].reference, to: "other"))
        guard case .failed(let reason) = report.items.first?.outcome else { return XCTFail("Prefix rename accepted") }
        XCTAssertTrue(reason.contains("S3 prefix rename"))
    }

    func testMultipartAbortErrorsAreReportedWithoutUploadID() async throws {
        let fs = S3Client(http: try client(.s3))
        let file = folder.appendingPathComponent("payload")
        try Data(repeating: 1, count: 8 * 1024 * 1024 + 1).write(to: file)
        FixtureHTTP.expect([{ _ in self.page("") }, { _ in
            .init(200, "<InitiateMultipartUploadResult><UploadId>private-id</UploadId></InitiateMultipartUploadResult>")
        }, { _ in .init(403) }, { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            return .init(500, "sensitive server message")
        }])
        do { _ = try await fs.upload(from: file, to: "/large"); XCTFail() }
        catch let error as RemoteFileSystemError {
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("AbortMultipartUpload"))
            XCTAssertTrue(message.contains("HTTP 500"))
            XCTAssertFalse(message.contains("private-id"))
            XCTAssertFalse(message.contains("sensitive server message"))
        }
    }

    func testRemoteDirectoryLookupMatchesExactUTF8() async throws {
        let names = ["é", "e\u{301}"]
        let s3 = S3Client(http: try client(.s3))
        let dav = WebDAVClient(http: try client(.webdav))
        let prefixes = names.map { "<CommonPrefixes><Prefix>\(HTTPRemote.encode($0))%2F</Prefix></CommonPrefixes>" }.joined()
        let directories = names.map { davEntry(HTTPRemote.encode($0) + "/", directory: true) }.joined()
        FixtureHTTP.expect([{ _ in self.page(prefixes) },
                            { _ in self.multistatus(self.davEntry("", directory: true) + directories) }])
        for fs in [s3 as any HTTPFileSystem, dav] {
            let id = fs.http.profile.id
            let listing = try await provider(fs).list(.remote(profileID: id, path: "/"))
            XCTAssertEqual(listing.entries.count, 2)
            for name in names {
                XCTAssertEqual(listing.directory(named: name)?.reference, .remote(profileID: id, path: "/" + name))
            }
        }
    }

    func testWebDAVTransferDistinguishesEquivalentUnicodePaths() async throws {
        let http = try client(.webdav)
        let id = http.profile.id
        let queue = PaneOperationQueue(executor: PaneFileOperations(remote: provider(WebDAVClient(http: http))))
        for move in [false, true] {
            for (source, folder, leaf) in [("/é/item", "/e\u{301}", "item"), ("/é", "/e\u{301}/child", "é")] {
                FixtureHTTP.expect([{ request in
                    XCTAssertEqual(request.httpMethod, move ? "MOVE" : "COPY")
                    XCTAssertEqual(request.url?.absoluteString, "https://files.example/dav" + HTTPRemote.encode(source, path: true))
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Destination"),
                                   "https://files.example/dav" + HTTPRemote.encode(folder + "/" + leaf, path: true))
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Overwrite"), "F")
                    return .init(201)
                }])
                let operation = PaneOperation(kind: move ? .move : .copy, sources: [.remote(profileID: id, path: source)],
                                              destination: .remote(profileID: id, path: folder))
                _ = await queue.enqueue(operation)
                await queue.waitUntilFinished(operation.id)
                let row = await queue.snapshot().operations.first { $0.id == operation.id }
                XCTAssertEqual(row?.state, .completed)
            }
        }
    }

    func testWireNamesSurvivePaginationSelectionAndWebDAVDecoding() async throws {
        let fs = S3Client(http: try client(.s3))
        let remote = provider(fs)
        let names = ["e\u{301}", "é", "👩‍💻.txt"]
        let keys = names.map { HTTPRemote.encode($0) }
        let items = keys.map { "<Contents><Key>\($0)</Key></Contents>" }
        FixtureHTTP.expect([{ _ in self.page(items[0], next: "next") }, { _ in self.page(items[1] + items[2]) }])
        let pane = try await remote.list(.remote(profileID: fs.http.profile.id, path: "/"))
        XCTAssertEqual(pane.entries.map { Data($0.name.utf8) }, names.map { Data($0.utf8) })
        XCTAssertEqual(Set(pane.entries.map(\.id)).count, 3)
        XCTAssertEqual(Set(pane.entries.map(\.reference)).count, 3)
        XCTAssertNotEqual(PaneLocation.remote(profileID: "p", path: "/" + names[0]), .remote(profileID: "p", path: "/" + names[1]))
        let selected = try await InteractiveRenameSource(capturing: pane.entries[0])
        let other = RemoteEntry(name: names[1], isDirectory: false, isSymlink: false, size: nil, modified: nil, permissions: nil)
        XCTAssertThrowsError(try selected.requireUnchangedRemoteEntry(in: [other]))

        let dav = WebDAVClient(http: try client(.webdav))
        let xml = davEntry("", directory: true) + keys.map { davEntry($0) }.joined()
        FixtureHTTP.expect([{ _ in self.multistatus(xml) }, { request in
            XCTAssertTrue(request.url?.absoluteString.hasSuffix("/" + keys[2]) == true)
            return .init(204)
        }])
        let entries = try await dav.list(path: "/")
        XCTAssertEqual(entries.map { Data($0.name.utf8) }, names.map { Data($0.utf8) })
        XCTAssertEqual(Set(entries.map(\.id)).count, 3)
        try await fs.delete(path: "/" + names[2], isDirectory: false)
        XCTAssertThrowsError(try HTTPRemote.validate("/bad\u{1f}"))
        XCTAssertThrowsError(try HTTPRemote.validate("/bad\\child"))
    }
}
