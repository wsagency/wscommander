import Darwin
import Foundation

struct CorePOSIXError: Error, LocalizedError {
    let code: Int32
    let path: String?

    init(_ code: Int32) {
        self.code = code
        self.path = nil
    }

    init(code: Int32, path: String? = nil) {
        self.code = code
        self.path = path
    }

    var errorDescription: String? {
        let reason = String(cString: strerror(code))
        guard let path else { return reason }
        return "\(reason) (\(path))"
    }
}
