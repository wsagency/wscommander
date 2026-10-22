import Darwin
import Foundation

/// Incremental SHA-3 (FIPS 202) and BLAKE3 hash implementations.
public struct SHA3: Sendable {
    private var state = [UInt64](repeating: 0, count: 25)
    private var buffer: [UInt8] = []
    private let outputBytes: Int
    private let rate: Int

    public init(bits: Int) {
        precondition(bits == 256 || bits == 512)
        outputBytes = bits / 8
        rate = bits == 256 ? 136 : 72
        buffer.reserveCapacity(rate)
    }

    public mutating func update(_ input: UnsafeRawBufferPointer) {
        var offset = 0
        if !buffer.isEmpty {
            let amount = min(rate - buffer.count, input.count)
            if amount > 0 { buffer.append(contentsOf: input.bindMemory(to: UInt8.self)[0..<amount]) }
            offset = amount
            if buffer.count == rate { buffer.withUnsafeBufferPointer { absorb($0) }; buffer.removeAll(keepingCapacity: true) }
        }
        let bytes = input.bindMemory(to: UInt8.self)
        while input.count - offset >= rate {
            let block = UnsafeBufferPointer(start: bytes.baseAddress!.advanced(by: offset), count: rate)
            absorb(block)
            offset += rate
        }
        if offset < input.count { buffer.append(contentsOf: bytes[offset..<input.count]) }
    }

    public mutating func update(_ data: Data) { data.withUnsafeBytes { update($0) } }

    public mutating func finalize() -> [UInt8] {
        var final = buffer
        final.append(0x06)
        final.append(contentsOf: repeatElement(0, count: rate - final.count))
        final[rate - 1] |= 0x80
        final.withUnsafeBufferPointer { absorb($0) }
        var result: [UInt8] = []
        result.reserveCapacity(outputBytes)
        for i in 0..<outputBytes { result.append(UInt8(truncatingIfNeeded: state[i >> 3] >> UInt64((i & 7) * 8))) }
        return result
    }

    private mutating func absorb(_ block: UnsafeBufferPointer<UInt8>) {
        for i in 0..<rate { state[i >> 3] ^= UInt64(block[i]) << UInt64((i & 7) * 8) }
        Self.permute(&state)
    }

    private static let roundConstants: [UInt64] = [
        0x0000000000000001,0x0000000000008082,0x800000000000808a,0x8000000080008000,
        0x000000000000808b,0x0000000080000001,0x8000000080008081,0x8000000000008009,
        0x000000000000008a,0x0000000000000088,0x0000000080008009,0x000000008000000a,
        0x000000008000808b,0x800000000000008b,0x8000000000008089,0x8000000000008003,
        0x8000000000008002,0x8000000000000080,0x000000000000800a,0x800000008000000a,
        0x8000000080008081,0x8000000000008080,0x0000000080000001,0x8000000080008008
    ]
    private static let rotations: [Int] = [0,1,62,28,27,36,44,6,55,20,3,10,43,25,39,41,45,15,21,8,18,2,61,56,14]

    private static func permute(_ a: inout [UInt64]) {
        withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 30) { scratch in
            let c = scratch.baseAddress!
            let b = c.advanced(by: 5)
            for rc in roundConstants {
                for x in 0..<5 { c[x] = a[x] ^ a[x+5] ^ a[x+10] ^ a[x+15] ^ a[x+20] }
                for y in 0..<5 { for x in 0..<5 { a[x+5*y] ^= c[(x+4)%5] ^ ((c[(x+1)%5] << 1) | (c[(x+1)%5] >> 63)) } }
                for y in 0..<5 { for x in 0..<5 {
                    let value = a[x+5*y], r = rotations[x+5*y]
                    let rotated = r == 0 ? value : (value << UInt64(r)) | (value >> UInt64(64-r))
                    b[y + 5*((2*x+3*y)%5)] = rotated
                } }
                for y in 0..<5 { for x in 0..<5 { a[x+5*y] = b[x+5*y] ^ ((~b[(x+1)%5+5*y]) & b[(x+2)%5+5*y]) } }
                a[0] ^= rc
            }
        }
    }

}

/// Incremental BLAKE3 with 256-bit output.
public struct BLAKE3: Sendable {
    private var chunk = [UInt8]()
    private var chunkCounter: UInt64 = 0
    private var stack = [[UInt32]]()
    public init() { chunk.reserveCapacity(1024) }

    public mutating func update(_ input: UnsafeRawBufferPointer) {
        let bytes = input.bindMemory(to: UInt8.self)
        var offset = 0
        while offset < bytes.count {
            if chunk.count == 1024 { pushChunk() }
            let amount = min(1024 - chunk.count, bytes.count - offset)
            chunk.append(contentsOf: bytes[offset..<(offset+amount)])
            offset += amount
        }
    }
    public mutating func update(_ data: Data) { data.withUnsafeBytes { update($0) } }

    public mutating func finalize() -> [UInt8] {
        var output = chunkOutput(chunk, counter: chunkCounter)
        var parents = stack
        while let left = parents.popLast() { output = parentOutput(left, output.chainingValue) }
        return output.rootBytes(32)
    }

    private mutating func pushChunk() {
        var cv = chunkOutput(chunk, counter: chunkCounter).chainingValue
        chunkCounter += 1
        var total = chunkCounter
        while total & 1 == 0 {
            cv = parentOutput(stack.removeLast(), cv).chainingValue
            total >>= 1
        }
        stack.append(cv)
        chunk.removeAll(keepingCapacity: true)
    }

    private struct Output {
        let cv: [UInt32]
        let block: SIMD16<UInt32>
        let counter: UInt64
        let blockLength: UInt32
        let flags: UInt32
        var chainingValue: [UInt32] {
            let output = BLAKE3.compress(cv, block, counter, blockLength, flags)
            return (0..<8).map { output[$0] }
        }
        func rootBytes(_ count: Int) -> [UInt8] {
            var result: [UInt8] = []
            var outputCounter: UInt64 = 0
            while result.count < count {
                let words = BLAKE3.compress(cv, block, outputCounter, blockLength, flags | 8)
                for i in 0..<16 {
                    let word = words[i]
                    for j in 0..<4 where result.count < count { result.append(UInt8(truncatingIfNeeded: word >> UInt32(j * 8))) }
                }
                outputCounter += 1
            }
            return result
        }
    }

    private func chunkOutput(_ bytes: [UInt8], counter: UInt64) -> Output {
        let blocks = max(1, (bytes.count + 63) / 64)
        var cv = Self.iv
        if blocks > 1 {
            for index in 0..<(blocks-1) {
                let block = words(bytes, startingAt: index * 64, count: 64)
                let output = Self.compress(cv, block, counter, 64, (index == 0 ? 1 : 0))
                for word in 0..<8 { cv[word] = output[word] }
            }
        }
        let start = (blocks-1)*64
        let lastCount = bytes.count - start
        return Output(cv: cv, block: words(bytes, startingAt: start, count: lastCount), counter: counter, blockLength: UInt32(lastCount), flags: 2 | (blocks == 1 ? 1 : 0))
    }

    private func parentOutput(_ left: [UInt32], _ right: [UInt32]) -> Output {
        var block = SIMD16<UInt32>(repeating: 0)
        for i in 0..<8 { block[i] = left[i]; block[i + 8] = right[i] }
        return Output(cv: Self.iv, block: block, counter: 0, blockLength: 64, flags: 4)
    }
    private func words(_ bytes: [UInt8], startingAt start: Int, count: Int) -> SIMD16<UInt32> {
        var result = SIMD16<UInt32>(repeating: 0)
        for i in 0..<count { result[i >> 2] |= UInt32(bytes[start + i]) << UInt32((i & 3) * 8) }
        return result
    }
    private static let iv: [UInt32] = [0x6A09E667,0xBB67AE85,0x3C6EF372,0xA54FF53A,0x510E527F,0x9B05688C,0x1F83D9AB,0x5BE0CD19]
    private static func compress(_ cv: [UInt32], _ block: SIMD16<UInt32>, _ counter: UInt64, _ blockLen: UInt32, _ flags: UInt32) -> SIMD16<UInt32> {
        var s = SIMD16<UInt32>(repeating: 0)
        for i in 0..<8 { s[i] = cv[i] }
        s[8] = iv[0]; s[9] = iv[1]; s[10] = iv[2]; s[11] = iv[3]
        s[12] = UInt32(truncatingIfNeeded: counter)
        s[13] = UInt32(truncatingIfNeeded: counter >> 32)
        s[14] = blockLen
        s[15] = flags
        let m = block
        func g(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt32, _ y: UInt32, _ s: inout SIMD16<UInt32>) {
            s[a] = s[a] &+ s[b] &+ x; s[d] = (s[d] ^ s[a]).rotateRight(16)
            s[c] = s[c] &+ s[d]; s[b] = (s[b] ^ s[c]).rotateRight(12)
            s[a] = s[a] &+ s[b] &+ y; s[d] = (s[d] ^ s[a]).rotateRight(8)
            s[c] = s[c] &+ s[d]; s[b] = (s[b] ^ s[c]).rotateRight(7)
        }
g(0,4,8,12,m[0],m[1],&s); g(1,5,9,13,m[2],m[3],&s); g(2,6,10,14,m[4],m[5],&s); g(3,7,11,15,m[6],m[7],&s); g(0,5,10,15,m[8],m[9],&s); g(1,6,11,12,m[10],m[11],&s); g(2,7,8,13,m[12],m[13],&s); g(3,4,9,14,m[14],m[15],&s)
        g(0,4,8,12,m[2],m[6],&s); g(1,5,9,13,m[3],m[10],&s); g(2,6,10,14,m[7],m[0],&s); g(3,7,11,15,m[4],m[13],&s); g(0,5,10,15,m[1],m[11],&s); g(1,6,11,12,m[12],m[5],&s); g(2,7,8,13,m[9],m[14],&s); g(3,4,9,14,m[15],m[8],&s)
        g(0,4,8,12,m[3],m[4],&s); g(1,5,9,13,m[10],m[12],&s); g(2,6,10,14,m[13],m[2],&s); g(3,7,11,15,m[7],m[14],&s); g(0,5,10,15,m[6],m[5],&s); g(1,6,11,12,m[9],m[0],&s); g(2,7,8,13,m[11],m[15],&s); g(3,4,9,14,m[8],m[1],&s)
        g(0,4,8,12,m[10],m[7],&s); g(1,5,9,13,m[12],m[9],&s); g(2,6,10,14,m[14],m[3],&s); g(3,7,11,15,m[13],m[15],&s); g(0,5,10,15,m[4],m[0],&s); g(1,6,11,12,m[11],m[2],&s); g(2,7,8,13,m[5],m[8],&s); g(3,4,9,14,m[1],m[6],&s)
        g(0,4,8,12,m[12],m[13],&s); g(1,5,9,13,m[9],m[11],&s); g(2,6,10,14,m[15],m[10],&s); g(3,7,11,15,m[14],m[8],&s); g(0,5,10,15,m[7],m[2],&s); g(1,6,11,12,m[5],m[3],&s); g(2,7,8,13,m[0],m[1],&s); g(3,4,9,14,m[6],m[4],&s)
        g(0,4,8,12,m[9],m[14],&s); g(1,5,9,13,m[11],m[5],&s); g(2,6,10,14,m[8],m[12],&s); g(3,7,11,15,m[15],m[1],&s); g(0,5,10,15,m[13],m[3],&s); g(1,6,11,12,m[0],m[10],&s); g(2,7,8,13,m[2],m[6],&s); g(3,4,9,14,m[4],m[7],&s)
        g(0,4,8,12,m[11],m[15],&s); g(1,5,9,13,m[5],m[0],&s); g(2,6,10,14,m[1],m[9],&s); g(3,7,11,15,m[8],m[6],&s); g(0,5,10,15,m[14],m[10],&s); g(1,6,11,12,m[2],m[12],&s); g(2,7,8,13,m[3],m[4],&s); g(3,4,9,14,m[7],m[13],&s)
        for i in 0..<8 { s[i] ^= s[i+8] }
        for i in 8..<16 { s[i] ^= cv[i-8] }
        return s
    }

}

private extension UInt32 {
    func rotateRight(_ n: UInt32) -> UInt32 { (self >> n) | (self << (32-n)) }
}

public extension ChecksumResult {
    /// The lowercase hexadecimal output, independent of the selected hash algorithm.
    var digest: String { sha256 }
}

private protocol StreamingDigest {
    mutating func update(_ input: UnsafeRawBufferPointer)
    mutating func finalize() -> [UInt8]
}
extension SHA3: StreamingDigest {}
extension BLAKE3: StreamingDigest {}

public extension Checksums {
    static func sha3_256(of url: URL, bufferSize: Int = 64 * 1024) throws -> ChecksumResult {
        try modernChecksum(url, bufferSize: bufferSize) { SHA3(bits: 256) }
    }
    static func sha3_512(of url: URL, bufferSize: Int = 64 * 1024) throws -> ChecksumResult {
        try modernChecksum(url, bufferSize: bufferSize) { SHA3(bits: 512) }
    }
    static func blake3(of url: URL, bufferSize: Int = 64 * 1024) throws -> ChecksumResult {
        try modernChecksum(url, bufferSize: bufferSize) { BLAKE3() }
    }
}

private func modernChecksum<H: StreamingDigest>(_ url: URL, bufferSize: Int, makeHasher: () -> H) throws -> ChecksumResult {
    guard bufferSize > 0 else { throw CorePOSIXError(EINVAL) }
    var info = stat()
    guard lstat(url.path, &info) == 0 else { throw CorePOSIXError(errno) }
    guard (info.st_mode & S_IFMT) == S_IFREG else { throw ChecksumError.notRegularFile }
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
    guard descriptor >= 0 else { throw CorePOSIXError(errno) }
    defer { _ = close(descriptor) }
    var opened = stat()
    guard fstat(descriptor, &opened) == 0 else { throw CorePOSIXError(errno) }
    guard info.st_dev == opened.st_dev, info.st_ino == opened.st_ino, (opened.st_mode & S_IFMT) == S_IFREG else { throw CorePOSIXError(ESTALE) }
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 1)
    defer { buffer.deallocate() }
    var hasher = makeHasher()
    var total: UInt64 = 0
    while true {
        try Task.checkCancellation()
        let count = read(descriptor, buffer, bufferSize)
        if count == 0 { break }
        if count < 0 { if errno == EINTR { continue }; throw CorePOSIXError(errno) }
        hasher.update(UnsafeRawBufferPointer(start: buffer, count: count))
        total += UInt64(count)
    }
    let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    return ChecksumResult(sha256: digest, bytesRead: total)
}

import Darwin
