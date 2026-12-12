import Foundation
import CryptoKit

enum S3Signature {
    /// Sign the same encoded path and sorted query sent to URLSession. S3 does
    /// not normalize a key's path or re-encode percent signs for the signature.
    static func sign(_ request: inout URLRequest, profile: RemoteConnectionProfile, secret: String, date: Date) throws {
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host, let region = profile.http?.region else { throw HTTPRemote.invalidEndpoint }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let timestamp = formatter.string(from: date)
        let day = String(timestamp.prefix(8))
        let scope = "\(day)/\(region)/s3/aws4_request"
        let digest = HTTPRemote.hash(request.httpBody ?? Data())
        request.setValue(host + (components.port.map { ":\($0)" } ?? ""), forHTTPHeaderField: "Host")
        request.setValue(timestamp, forHTTPHeaderField: "x-amz-date")
        request.setValue(digest, forHTTPHeaderField: "x-amz-content-sha256")
        let fields = (request.allHTTPHeaderFields ?? [:]).map { ($0.key.lowercased(), $0.value) }
            .filter { $0.0 != "accept-encoding" }.sorted { $0.0 < $1.0 }
        let headers = fields.map { name, value in
            let canonicalValue = value.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
            return "\(name):\(canonicalValue)\n"
        }.joined()
        let names = fields.map { $0.0 }.joined(separator: ";")
        let canonical = [request.httpMethod ?? "GET", components.percentEncodedPath, components.percentEncodedQuery ?? "",
                         headers, names, digest].joined(separator: "\n")
        let stringToSign = ["AWS4-HMAC-SHA256", timestamp, scope, HTTPRemote.hash(Data(canonical.utf8))].joined(separator: "\n")
        func hmac(_ key: Data, _ text: String) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: key)))
        }
        let key = [day, region, "s3", "aws4_request"].reduce(Data(("AWS4" + secret).utf8), hmac)
        let signature = hmac(key, stringToSign).map { String(format: "%02x", $0) }.joined()
        request.setValue("AWS4-HMAC-SHA256 Credential=\(profile.username)/\(scope),SignedHeaders=\(names),Signature=\(signature)",
                         forHTTPHeaderField: "Authorization")
    }
}
