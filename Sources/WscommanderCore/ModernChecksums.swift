#if canImport(CryptoKit)
import CryptoKit
#endif
import Darwin
import Foundation

#if canImport(CryptoKit)
/// System SHA-3 hashers (macOS 26+) behind a non-availability-gated existential.
private protocol NativeSHA3Hasher: Sendable {
    mutating func update(_ input: UnsafeRawBufferPointer)
    func finalizedBytes() -> [UInt8]
}

@available(macOS 26.0, *)
private struct NativeSHA3_256: NativeSHA3Hasher {
    var hasher = CryptoKit.SHA3_256()
    mutating func update(_ input: UnsafeRawBufferPointer) { hasher.update(bufferPointer: input) }
    func finalizedBytes() -> [UInt8] { Array(hasher.finalize()) }
}

@available(macOS 26.0, *)
private struct NativeSHA3_512: NativeSHA3Hasher {
    var hasher = CryptoKit.SHA3_512()
    mutating func update(_ input: UnsafeRawBufferPointer) { hasher.update(bufferPointer: input) }
    func finalizedBytes() -> [UInt8] { Array(hasher.finalize()) }
}
#endif

/// Incremental SHA-3 (FIPS 202) and BLAKE3 hash implementations.
private struct KeccakState: Sendable {
    var a0: UInt64 = 0
    var a1: UInt64 = 0
    var a2: UInt64 = 0
    var a3: UInt64 = 0
    var a4: UInt64 = 0
    var a5: UInt64 = 0
    var a6: UInt64 = 0
    var a7: UInt64 = 0
    var a8: UInt64 = 0
    var a9: UInt64 = 0
    var a10: UInt64 = 0
    var a11: UInt64 = 0
    var a12: UInt64 = 0
    var a13: UInt64 = 0
    var a14: UInt64 = 0
    var a15: UInt64 = 0
    var a16: UInt64 = 0
    var a17: UInt64 = 0
    var a18: UInt64 = 0
    var a19: UInt64 = 0
    var a20: UInt64 = 0
    var a21: UInt64 = 0
    var a22: UInt64 = 0
    var a23: UInt64 = 0
    var a24: UInt64 = 0

    mutating func absorbSHA3_256(_ block: UnsafeRawBufferPointer) {
        a0 ^= block.loadUnaligned(fromByteOffset: 0, as: UInt64.self).littleEndian
        a1 ^= block.loadUnaligned(fromByteOffset: 8, as: UInt64.self).littleEndian
        a2 ^= block.loadUnaligned(fromByteOffset: 16, as: UInt64.self).littleEndian
        a3 ^= block.loadUnaligned(fromByteOffset: 24, as: UInt64.self).littleEndian
        a4 ^= block.loadUnaligned(fromByteOffset: 32, as: UInt64.self).littleEndian
        a5 ^= block.loadUnaligned(fromByteOffset: 40, as: UInt64.self).littleEndian
        a6 ^= block.loadUnaligned(fromByteOffset: 48, as: UInt64.self).littleEndian
        a7 ^= block.loadUnaligned(fromByteOffset: 56, as: UInt64.self).littleEndian
        a8 ^= block.loadUnaligned(fromByteOffset: 64, as: UInt64.self).littleEndian
        a9 ^= block.loadUnaligned(fromByteOffset: 72, as: UInt64.self).littleEndian
        a10 ^= block.loadUnaligned(fromByteOffset: 80, as: UInt64.self).littleEndian
        a11 ^= block.loadUnaligned(fromByteOffset: 88, as: UInt64.self).littleEndian
        a12 ^= block.loadUnaligned(fromByteOffset: 96, as: UInt64.self).littleEndian
        a13 ^= block.loadUnaligned(fromByteOffset: 104, as: UInt64.self).littleEndian
        a14 ^= block.loadUnaligned(fromByteOffset: 112, as: UInt64.self).littleEndian
        a15 ^= block.loadUnaligned(fromByteOffset: 120, as: UInt64.self).littleEndian
        a16 ^= block.loadUnaligned(fromByteOffset: 128, as: UInt64.self).littleEndian
    }

    mutating func absorbSHA3_512(_ block: UnsafeRawBufferPointer) {
        a0 ^= block.loadUnaligned(fromByteOffset: 0, as: UInt64.self).littleEndian
        a1 ^= block.loadUnaligned(fromByteOffset: 8, as: UInt64.self).littleEndian
        a2 ^= block.loadUnaligned(fromByteOffset: 16, as: UInt64.self).littleEndian
        a3 ^= block.loadUnaligned(fromByteOffset: 24, as: UInt64.self).littleEndian
        a4 ^= block.loadUnaligned(fromByteOffset: 32, as: UInt64.self).littleEndian
        a5 ^= block.loadUnaligned(fromByteOffset: 40, as: UInt64.self).littleEndian
        a6 ^= block.loadUnaligned(fromByteOffset: 48, as: UInt64.self).littleEndian
        a7 ^= block.loadUnaligned(fromByteOffset: 56, as: UInt64.self).littleEndian
        a8 ^= block.loadUnaligned(fromByteOffset: 64, as: UInt64.self).littleEndian
    }
}

public struct SHA3: Sendable {
    private var state = KeccakState()
    private var buffer: [UInt8] = []
    private let outputBytes: Int
    private let rate: Int
    #if canImport(CryptoKit)
    /// CryptoKit hasher when available; the scalar Keccak below serves macOS 13–25.
    private var native: (any NativeSHA3Hasher)?
    #endif

    public init(bits: Int) {
        precondition(bits == 256 || bits == 512)
        outputBytes = bits / 8
        rate = bits == 256 ? 136 : 72
        #if canImport(CryptoKit)
        if #available(macOS 26.0, *) {
            if bits == 256 { native = NativeSHA3_256() } else { native = NativeSHA3_512() }
            return
        }
        #endif
        buffer.reserveCapacity(rate)
    }

    public mutating func update(_ input: UnsafeRawBufferPointer) {
        #if canImport(CryptoKit)
        if native != nil {
            native!.update(input)
            return
        }
        #endif
        var offset = 0
        if !buffer.isEmpty {
            let amount = min(rate - buffer.count, input.count)
            if amount > 0 { buffer.append(contentsOf: input.bindMemory(to: UInt8.self)[0..<amount]) }
            offset = amount
            if buffer.count == rate {
                buffer.withUnsafeBytes { absorb($0) }
                buffer.removeAll(keepingCapacity: true)
            }
        }
        let bytes = input.bindMemory(to: UInt8.self)
        while input.count - offset >= rate {
            let block = UnsafeRawBufferPointer(start: bytes.baseAddress!.advanced(by: offset), count: rate)
            absorb(block)
            offset += rate
        }
        if offset < input.count { buffer.append(contentsOf: bytes[offset..<input.count]) }
    }

    public mutating func update(_ data: Data) { data.withUnsafeBytes { update($0) } }

    public mutating func finalize() -> [UInt8] {
        #if canImport(CryptoKit)
        if let native { return native.finalizedBytes() }
        #endif
        var final = buffer
        final.append(0x06)
        final.append(contentsOf: repeatElement(0, count: rate - final.count))
        final[rate - 1] |= 0x80
        final.withUnsafeBytes { absorb($0) }
        var result: [UInt8] = []
        result.reserveCapacity(outputBytes)
        func appendLane(_ lane: UInt64) {
            for byteIndex in 0..<8 where result.count < outputBytes {
                result.append(UInt8(truncatingIfNeeded: lane >> UInt64(byteIndex * 8)))
            }
        }
        appendLane(state.a0); appendLane(state.a1); appendLane(state.a2); appendLane(state.a3)
        appendLane(state.a4); appendLane(state.a5); appendLane(state.a6); appendLane(state.a7)
        return result
    }

    private mutating func absorb(_ block: UnsafeRawBufferPointer) {
        if rate == 136 { state.absorbSHA3_256(block) } else { state.absorbSHA3_512(block) }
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

    @inline(__always) private static func rotateLeft(_ value: UInt64, _ amount: UInt64) -> UInt64 {
        (value << amount) | (value >> (64 - amount))
    }

    private static func permute(_ state: inout KeccakState) {
        var a0 = state.a0
        var a1 = state.a1
        var a2 = state.a2
        var a3 = state.a3
        var a4 = state.a4
        var a5 = state.a5
        var a6 = state.a6
        var a7 = state.a7
        var a8 = state.a8
        var a9 = state.a9
        var a10 = state.a10
        var a11 = state.a11
        var a12 = state.a12
        var a13 = state.a13
        var a14 = state.a14
        var a15 = state.a15
        var a16 = state.a16
        var a17 = state.a17
        var a18 = state.a18
        var a19 = state.a19
        var a20 = state.a20
        var a21 = state.a21
        var a22 = state.a22
        var a23 = state.a23
        var a24 = state.a24
        for rc in roundConstants {
            let c0 = a0 ^ a5 ^ a10 ^ a15 ^ a20
            let c1 = a1 ^ a6 ^ a11 ^ a16 ^ a21
            let c2 = a2 ^ a7 ^ a12 ^ a17 ^ a22
            let c3 = a3 ^ a8 ^ a13 ^ a18 ^ a23
            let c4 = a4 ^ a9 ^ a14 ^ a19 ^ a24
            let d0 = c4 ^ Self.rotateLeft(c1, 1)
            let d1 = c0 ^ Self.rotateLeft(c2, 1)
            let d2 = c1 ^ Self.rotateLeft(c3, 1)
            let d3 = c2 ^ Self.rotateLeft(c4, 1)
            let d4 = c3 ^ Self.rotateLeft(c0, 1)
            a0 ^= d0
            a5 ^= d0
            a10 ^= d0
            a15 ^= d0
            a20 ^= d0
            a1 ^= d1
            a6 ^= d1
            a11 ^= d1
            a16 ^= d1
            a21 ^= d1
            a2 ^= d2
            a7 ^= d2
            a12 ^= d2
            a17 ^= d2
            a22 ^= d2
            a3 ^= d3
            a8 ^= d3
            a13 ^= d3
            a18 ^= d3
            a23 ^= d3
            a4 ^= d4
            a9 ^= d4
            a14 ^= d4
            a19 ^= d4
            a24 ^= d4
            // Apply the rho/pi permutation in-place along its 24-lane cycle.
            var temp = a1
            var saved = a10
            a10 = Self.rotateLeft(temp, 1)
            temp = saved
            saved = a7
            a7 = Self.rotateLeft(temp, 3)
            temp = saved
            saved = a11
            a11 = Self.rotateLeft(temp, 6)
            temp = saved
            saved = a17
            a17 = Self.rotateLeft(temp, 10)
            temp = saved
            saved = a18
            a18 = Self.rotateLeft(temp, 15)
            temp = saved
            saved = a3
            a3 = Self.rotateLeft(temp, 21)
            temp = saved
            saved = a5
            a5 = Self.rotateLeft(temp, 28)
            temp = saved
            saved = a16
            a16 = Self.rotateLeft(temp, 36)
            temp = saved
            saved = a8
            a8 = Self.rotateLeft(temp, 45)
            temp = saved
            saved = a21
            a21 = Self.rotateLeft(temp, 55)
            temp = saved
            saved = a24
            a24 = Self.rotateLeft(temp, 2)
            temp = saved
            saved = a4
            a4 = Self.rotateLeft(temp, 14)
            temp = saved
            saved = a15
            a15 = Self.rotateLeft(temp, 27)
            temp = saved
            saved = a23
            a23 = Self.rotateLeft(temp, 41)
            temp = saved
            saved = a19
            a19 = Self.rotateLeft(temp, 56)
            temp = saved
            saved = a13
            a13 = Self.rotateLeft(temp, 8)
            temp = saved
            saved = a12
            a12 = Self.rotateLeft(temp, 25)
            temp = saved
            saved = a2
            a2 = Self.rotateLeft(temp, 43)
            temp = saved
            saved = a20
            a20 = Self.rotateLeft(temp, 62)
            temp = saved
            saved = a14
            a14 = Self.rotateLeft(temp, 18)
            temp = saved
            saved = a22
            a22 = Self.rotateLeft(temp, 39)
            temp = saved
            saved = a9
            a9 = Self.rotateLeft(temp, 61)
            temp = saved
            saved = a6
            a6 = Self.rotateLeft(temp, 20)
            temp = saved
            saved = a1
            a1 = Self.rotateLeft(temp, 44)
            var t0 = a0
            var t1 = a1
            var t2 = a2
            var t3 = a3
            var t4 = a4
            a0 = t0 ^ ((~t1) & t2)
            a1 = t1 ^ ((~t2) & t3)
            a2 = t2 ^ ((~t3) & t4)
            a3 = t3 ^ ((~t4) & t0)
            a4 = t4 ^ ((~t0) & t1)
            t0 = a5
            t1 = a6
            t2 = a7
            t3 = a8
            t4 = a9
            a5 = t0 ^ ((~t1) & t2)
            a6 = t1 ^ ((~t2) & t3)
            a7 = t2 ^ ((~t3) & t4)
            a8 = t3 ^ ((~t4) & t0)
            a9 = t4 ^ ((~t0) & t1)

            t0 = a10
            t1 = a11
            t2 = a12
            t3 = a13
            t4 = a14
            a10 = t0 ^ ((~t1) & t2)
            a11 = t1 ^ ((~t2) & t3)
            a12 = t2 ^ ((~t3) & t4)
            a13 = t3 ^ ((~t4) & t0)
            a14 = t4 ^ ((~t0) & t1)

            t0 = a15
            t1 = a16
            t2 = a17
            t3 = a18
            t4 = a19
            a15 = t0 ^ ((~t1) & t2)
            a16 = t1 ^ ((~t2) & t3)
            a17 = t2 ^ ((~t3) & t4)
            a18 = t3 ^ ((~t4) & t0)
            a19 = t4 ^ ((~t0) & t1)

            t0 = a20
            t1 = a21
            t2 = a22
            t3 = a23
            t4 = a24
            a20 = t0 ^ ((~t1) & t2)
            a21 = t1 ^ ((~t2) & t3)
            a22 = t2 ^ ((~t3) & t4)
            a23 = t3 ^ ((~t4) & t0)
            a24 = t4 ^ ((~t0) & t1)
            a0 ^= rc
        }
        state.a0 = a0
        state.a1 = a1
        state.a2 = a2
        state.a3 = a3
        state.a4 = a4
        state.a5 = a5
        state.a6 = a6
        state.a7 = a7
        state.a8 = a8
        state.a9 = a9
        state.a10 = a10
        state.a11 = a11
        state.a12 = a12
        state.a13 = a13
        state.a14 = a14
        state.a15 = a15
        state.a16 = a16
        state.a17 = a17
        state.a18 = a18
        state.a19 = a19
        state.a20 = a20
        state.a21 = a21
        state.a22 = a22
        state.a23 = a23
        state.a24 = a24
    }
}

/// Incremental BLAKE3 with 256-bit output.
public struct BLAKE3: Sendable {
    private typealias Bytes256 = (SIMD64<UInt8>, SIMD64<UInt8>, SIMD64<UInt8>, SIMD64<UInt8>)
    private typealias Bytes1K = (Bytes256, Bytes256, Bytes256, Bytes256)
    private typealias Bytes4K = (Bytes1K, Bytes1K, Bytes1K, Bytes1K)
    private typealias CV4 = (SIMD8<UInt32>, SIMD8<UInt32>, SIMD8<UInt32>, SIMD8<UInt32>)
    private typealias CV16 = (CV4, CV4, CV4, CV4)
    private typealias CV64 = (CV16, CV16, CV16, CV16)
    /// Chaining values of up to four chunks compressed in parallel, one SIMD lane per chunk.
    private typealias LaneCVs = (
        SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>,
        SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>, SIMD4<UInt32>
    )

    /// Staging for up to four 1 KiB chunks; inline so hashing never allocates.
    private var chunk: Bytes4K
    private var chunkLength = 0
    private var chunkCounter: UInt64 = 0
    /// Merkle subtree stack; BLAKE3 needs at most 54 entries for 2^64 bytes of input.
    private var stack: CV64
    private var stackCount = 0

    public init() {
        let zeroBytes = SIMD64<UInt8>()
        let bytes256: Bytes256 = (zeroBytes, zeroBytes, zeroBytes, zeroBytes)
        let bytes1K: Bytes1K = (bytes256, bytes256, bytes256, bytes256)
        chunk = (bytes1K, bytes1K, bytes1K, bytes1K)
        let zeroCV = SIMD8<UInt32>()
        let cv4: CV4 = (zeroCV, zeroCV, zeroCV, zeroCV)
        let cv16: CV16 = (cv4, cv4, cv4, cv4)
        stack = (cv16, cv16, cv16, cv16)
    }

    public mutating func update(_ input: UnsafeRawBufferPointer) {
        guard let base = input.baseAddress, !input.isEmpty else { return }
        let total = input.count
        var offset = 0
        while offset < total {
            if chunkLength == 4096 {
                let counter = chunkCounter
                let cvs = withUnsafeBytes(of: &chunk) { Self.compressChunks($0.baseAddress!, count: 4, counter: counter) }
                pushCVs(cvs, count: 4)
                chunkLength = 0
            }
            // Whole 4 KiB groups that are not the final input compress straight from the caller's bytes.
            if chunkLength == 0 {
                while total - offset > 4096 {
                    let cvs = Self.compressChunks(base + offset, count: 4, counter: chunkCounter)
                    pushCVs(cvs, count: 4)
                    offset += 4096
                }
            }
            let start = chunkLength
            let amount = min(4096 - start, total - offset)
            withUnsafeMutableBytes(of: &chunk) { staging in
                (staging.baseAddress! + start).copyMemory(from: base + offset, byteCount: amount)
            }
            chunkLength = start + amount
            offset += amount
        }
    }
    public mutating func update(_ data: Data) { data.withUnsafeBytes { update($0) } }

    public mutating func finalize() -> [UInt8] {
        var offset = 0
        while chunkLength - offset > 1024 {
            let completedChunks = min(4, (chunkLength - offset - 1) / 1024)
            let start = offset
            let counter = chunkCounter
            let cvs = withUnsafeBytes(of: &chunk) {
                Self.compressChunks($0.baseAddress! + start, count: completedChunks, counter: counter)
            }
            pushCVs(cvs, count: completedChunks)
            offset += completedChunks * 1024
        }
        let start = offset
        let length = chunkLength - offset
        let counter = chunkCounter
        var output = withUnsafeBytes(of: &chunk) {
            Self.chunkOutput($0.baseAddress! + start, count: length, counter: counter)
        }
        var index = stackCount
        while index > 0 {
            index -= 1
            output = Self.parentOutput(stackValue(index), output.chainingValue)
        }
        return output.rootBytes(32)
    }

    private func stackValue(_ index: Int) -> SIMD8<UInt32> {
        withUnsafeBytes(of: stack) { $0.load(fromByteOffset: index * 32, as: SIMD8<UInt32>.self) }
    }

    private mutating func pushCVs(_ cvs: LaneCVs, count: Int) {
        for lane in 0..<count {
            pushCV(SIMD8(cvs.0[lane], cvs.1[lane], cvs.2[lane], cvs.3[lane], cvs.4[lane], cvs.5[lane], cvs.6[lane], cvs.7[lane]))
        }
    }

    private mutating func pushCV(_ input: SIMD8<UInt32>) {
        var cv = input
        chunkCounter += 1
        var total = chunkCounter
        var depth = stackCount
        withUnsafeMutableBytes(of: &stack) { slots in
            while total & 1 == 0 {
                depth -= 1
                let left = slots.load(fromByteOffset: depth * 32, as: SIMD8<UInt32>.self)
                cv = Self.parentOutput(left, cv).chainingValue
                total >>= 1
            }
            slots.storeBytes(of: cv, toByteOffset: depth * 32, as: SIMD8<UInt32>.self)
        }
        stackCount = depth + 1
    }

    /// Compresses `count` (1...4) consecutive 1 KiB chunks at `bytes`, one chunk per SIMD lane.
    private static func compressChunks(_ bytes: UnsafeRawPointer, count: Int, counter: UInt64) -> LaneCVs {
        precondition((1...4).contains(count))
        let iv = Self.iv
        var c0 = SIMD4<UInt32>(repeating: iv[0]), c1 = SIMD4<UInt32>(repeating: iv[1])
        var c2 = SIMD4<UInt32>(repeating: iv[2]), c3 = SIMD4<UInt32>(repeating: iv[3])
        var c4 = SIMD4<UInt32>(repeating: iv[4]), c5 = SIMD4<UInt32>(repeating: iv[5])
        var c6 = SIMD4<UInt32>(repeating: iv[6]), c7 = SIMD4<UInt32>(repeating: iv[7])
        var countersLow = SIMD4<UInt32>(repeating: 0)
        var countersHigh = SIMD4<UInt32>(repeating: 0)
        for lane in 0..<count {
            let value = counter + UInt64(lane)
            countersLow[lane] = UInt32(truncatingIfNeeded: value)
            countersHigh[lane] = UInt32(truncatingIfNeeded: value >> 32)
        }
        for blockIndex in 0..<16 {
            let block = blockIndex * 64
            var m0 = laneWords(bytes, count, block), m1 = laneWords(bytes, count, block + 4)
            var m2 = laneWords(bytes, count, block + 8), m3 = laneWords(bytes, count, block + 12)
            var m4 = laneWords(bytes, count, block + 16), m5 = laneWords(bytes, count, block + 20)
            var m6 = laneWords(bytes, count, block + 24), m7 = laneWords(bytes, count, block + 28)
            var m8 = laneWords(bytes, count, block + 32), m9 = laneWords(bytes, count, block + 36)
            var m10 = laneWords(bytes, count, block + 40), m11 = laneWords(bytes, count, block + 44)
            var m12 = laneWords(bytes, count, block + 48), m13 = laneWords(bytes, count, block + 52)
            var m14 = laneWords(bytes, count, block + 56), m15 = laneWords(bytes, count, block + 60)
            var v0 = c0, v1 = c1, v2 = c2, v3 = c3, v4 = c4, v5 = c5, v6 = c6, v7 = c7
            var v8 = SIMD4<UInt32>(repeating: iv[0]), v9 = SIMD4<UInt32>(repeating: iv[1])
            var v10 = SIMD4<UInt32>(repeating: iv[2]), v11 = SIMD4<UInt32>(repeating: iv[3])
            var v12 = countersLow, v13 = countersHigh
            var v14 = SIMD4<UInt32>(repeating: 64)
            var v15 = SIMD4<UInt32>(repeating: (blockIndex == 0 ? 1 : 0) | (blockIndex == 15 ? 2 : 0))
            for round in 0..<7 {
                g(&v0, &v4, &v8, &v12, m0, m1)
                g(&v1, &v5, &v9, &v13, m2, m3)
                g(&v2, &v6, &v10, &v14, m4, m5)
                g(&v3, &v7, &v11, &v15, m6, m7)
                g(&v0, &v5, &v10, &v15, m8, m9)
                g(&v1, &v6, &v11, &v12, m10, m11)
                g(&v2, &v7, &v8, &v13, m12, m13)
                g(&v3, &v4, &v9, &v14, m14, m15)
                if round < 6 {
                    (m0, m1, m2, m3, m4, m5, m6, m7, m8, m9, m10, m11, m12, m13, m14, m15) =
                        (m2, m6, m3, m10, m7, m0, m4, m13, m1, m11, m12, m5, m9, m14, m15, m8)
                }
            }
            c0 = v0 ^ v8; c1 = v1 ^ v9; c2 = v2 ^ v10; c3 = v3 ^ v11
            c4 = v4 ^ v12; c5 = v5 ^ v13; c6 = v6 ^ v14; c7 = v7 ^ v15
        }
        return (c0, c1, c2, c3, c4, c5, c6, c7)
    }

    /// Gathers the little-endian word at `offset` from each of `count` chunks; absent lanes are zero.
    @inline(__always) private static func laneWords(_ bytes: UnsafeRawPointer, _ count: Int, _ offset: Int) -> SIMD4<UInt32> {
        if count == 4 {
            return SIMD4(
                bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian,
                bytes.loadUnaligned(fromByteOffset: offset + 1024, as: UInt32.self).littleEndian,
                bytes.loadUnaligned(fromByteOffset: offset + 2048, as: UInt32.self).littleEndian,
                bytes.loadUnaligned(fromByteOffset: offset + 3072, as: UInt32.self).littleEndian
            )
        }
        var result = SIMD4<UInt32>(repeating: 0)
        for lane in 0..<count {
            result[lane] = bytes.loadUnaligned(fromByteOffset: offset + lane * 1024, as: UInt32.self).littleEndian
        }
        return result
    }

    @inline(__always) private static func g(
        _ a: inout SIMD4<UInt32>, _ b: inout SIMD4<UInt32>, _ c: inout SIMD4<UInt32>, _ d: inout SIMD4<UInt32>,
        _ x: SIMD4<UInt32>, _ y: SIMD4<UInt32>
    ) {
        a = a &+ b &+ x
        d = rotateRight(d ^ a, 16)
        c = c &+ d
        b = rotateRight(b ^ c, 12)
        a = a &+ b &+ y
        d = rotateRight(d ^ a, 8)
        c = c &+ d
        b = rotateRight(b ^ c, 7)
    }

    private struct Output {
        let cv: SIMD8<UInt32>
        let block: SIMD16<UInt32>
        let counter: UInt64
        let blockLength: UInt32
        let flags: UInt32
        var chainingValue: SIMD8<UInt32> {
            BLAKE3.compress(cv, block, counter, blockLength, flags).lowHalf
        }
        func rootBytes(_ count: Int) -> [UInt8] {
            var result: [UInt8] = []
            result.reserveCapacity(count)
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

    /// Output of the final (possibly partial or empty) chunk of `count` <= 1024 bytes.
    private static func chunkOutput(_ bytes: UnsafeRawPointer, count: Int, counter: UInt64) -> Output {
        let blocks = max(1, (count + 63) / 64)
        var cv = Self.iv
        if blocks > 1 {
            for index in 0..<(blocks-1) {
                let block = fullBlock(bytes + index * 64)
                cv = Self.compress(cv, block, counter, 64, (index == 0 ? 1 : 0)).lowHalf
            }
        }
        let start = (blocks-1)*64
        let lastCount = count - start
        var last = SIMD16<UInt32>(repeating: 0)
        withUnsafeMutableBytes(of: &last) { $0.baseAddress!.copyMemory(from: bytes + start, byteCount: lastCount) }
        for i in 0..<16 { last[i] = UInt32(littleEndian: last[i]) }
        return Output(cv: cv, block: last, counter: counter, blockLength: UInt32(lastCount), flags: 2 | (blocks == 1 ? 1 : 0))
    }

    @inline(__always) private static func fullBlock(_ bytes: UnsafeRawPointer) -> SIMD16<UInt32> {
        var result = SIMD16<UInt32>(repeating: 0)
        for i in 0..<16 { result[i] = bytes.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self).littleEndian }
        return result
    }

    private static func parentOutput(_ left: SIMD8<UInt32>, _ right: SIMD8<UInt32>) -> Output {
        Output(cv: Self.iv, block: SIMD16(lowHalf: left, highHalf: right), counter: 0, blockLength: 64, flags: 4)
    }
    private static let iv = SIMD8<UInt32>(0x6A09E667,0xBB67AE85,0x3C6EF372,0xA54FF53A,0x510E527F,0x9B05688C,0x1F83D9AB,0x5BE0CD19)

    private static func rotateRight(_ value: SIMD4<UInt32>, _ amount: UInt32) -> SIMD4<UInt32> {
        (value &>> SIMD4<UInt32>(repeating: amount)) | (value &<< SIMD4<UInt32>(repeating: 32 - amount))
    }

    private static func compress(_ cv: SIMD8<UInt32>, _ block: SIMD16<UInt32>, _ counter: UInt64, _ blockLen: UInt32, _ flags: UInt32) -> SIMD16<UInt32> {
        let iv = Self.iv
        var v0 = cv[0]
        var v1 = cv[1]
        var v2 = cv[2]
        var v3 = cv[3]
        var v4 = cv[4]
        var v5 = cv[5]
        var v6 = cv[6]
        var v7 = cv[7]
        var v8 = iv[0]
        var v9 = iv[1]
        var v10 = iv[2]
        var v11 = iv[3]
        var v12 = UInt32(truncatingIfNeeded: counter)
        var v13 = UInt32(truncatingIfNeeded: counter >> 32)
        var v14 = blockLen
        var v15 = flags
        let m0 = block[0]
        let m1 = block[1]
        let m2 = block[2]
        let m3 = block[3]
        let m4 = block[4]
        let m5 = block[5]
        let m6 = block[6]
        let m7 = block[7]
        let m8 = block[8]
        let m9 = block[9]
        let m10 = block[10]
        let m11 = block[11]
        let m12 = block[12]
        let m13 = block[13]
        let m14 = block[14]
        let m15 = block[15]
        v0 = v0 &+ v4 &+ m0
        v12 = (v12 ^ v0).rotateRight(16)
        v8 = v8 &+ v12
        v4 = (v4 ^ v8).rotateRight(12)
        v0 = v0 &+ v4 &+ m1
        v12 = (v12 ^ v0).rotateRight(8)
        v8 = v8 &+ v12
        v4 = (v4 ^ v8).rotateRight(7)
        v1 = v1 &+ v5 &+ m2
        v13 = (v13 ^ v1).rotateRight(16)
        v9 = v9 &+ v13
        v5 = (v5 ^ v9).rotateRight(12)
        v1 = v1 &+ v5 &+ m3
        v13 = (v13 ^ v1).rotateRight(8)
        v9 = v9 &+ v13
        v5 = (v5 ^ v9).rotateRight(7)
        v2 = v2 &+ v6 &+ m4
        v14 = (v14 ^ v2).rotateRight(16)
        v10 = v10 &+ v14
        v6 = (v6 ^ v10).rotateRight(12)
        v2 = v2 &+ v6 &+ m5
        v14 = (v14 ^ v2).rotateRight(8)
        v10 = v10 &+ v14
        v6 = (v6 ^ v10).rotateRight(7)
        v3 = v3 &+ v7 &+ m6
        v15 = (v15 ^ v3).rotateRight(16)
        v11 = v11 &+ v15
        v7 = (v7 ^ v11).rotateRight(12)
        v3 = v3 &+ v7 &+ m7
        v15 = (v15 ^ v3).rotateRight(8)
        v11 = v11 &+ v15
        v7 = (v7 ^ v11).rotateRight(7)
        v0 = v0 &+ v5 &+ m8
        v15 = (v15 ^ v0).rotateRight(16)
        v10 = v10 &+ v15
        v5 = (v5 ^ v10).rotateRight(12)
        v0 = v0 &+ v5 &+ m9
        v15 = (v15 ^ v0).rotateRight(8)
        v10 = v10 &+ v15
        v5 = (v5 ^ v10).rotateRight(7)
        v1 = v1 &+ v6 &+ m10
        v12 = (v12 ^ v1).rotateRight(16)
        v11 = v11 &+ v12
        v6 = (v6 ^ v11).rotateRight(12)
        v1 = v1 &+ v6 &+ m11
        v12 = (v12 ^ v1).rotateRight(8)
        v11 = v11 &+ v12
        v6 = (v6 ^ v11).rotateRight(7)
        v2 = v2 &+ v7 &+ m12
        v13 = (v13 ^ v2).rotateRight(16)
        v8 = v8 &+ v13
        v7 = (v7 ^ v8).rotateRight(12)
        v2 = v2 &+ v7 &+ m13
        v13 = (v13 ^ v2).rotateRight(8)
        v8 = v8 &+ v13
        v7 = (v7 ^ v8).rotateRight(7)
        v3 = v3 &+ v4 &+ m14
        v14 = (v14 ^ v3).rotateRight(16)
        v9 = v9 &+ v14
        v4 = (v4 ^ v9).rotateRight(12)
        v3 = v3 &+ v4 &+ m15
        v14 = (v14 ^ v3).rotateRight(8)
        v9 = v9 &+ v14
        v4 = (v4 ^ v9).rotateRight(7)
        v0 = v0 &+ v4 &+ m2
        v12 = (v12 ^ v0).rotateRight(16)
        v8 = v8 &+ v12
        v4 = (v4 ^ v8).rotateRight(12)
        v0 = v0 &+ v4 &+ m6
        v12 = (v12 ^ v0).rotateRight(8)
        v8 = v8 &+ v12
        v4 = (v4 ^ v8).rotateRight(7)
        v1 = v1 &+ v5 &+ m3
        v13 = (v13 ^ v1).rotateRight(16)
        v9 = v9 &+ v13
        v5 = (v5 ^ v9).rotateRight(12)
        v1 = v1 &+ v5 &+ m10
        v13 = (v13 ^ v1).rotateRight(8)
        v9 = v9 &+ v13
        v5 = (v5 ^ v9).rotateRight(7)
        v2 = v2 &+ v6 &+ m7
        v14 = (v14 ^ v2).rotateRight(16)
        v10 = v10 &+ v14
        v6 = (v6 ^ v10).rotateRight(12)
        v2 = v2 &+ v6 &+ m0
        v14 = (v14 ^ v2).rotateRight(8)
        v10 = v10 &+ v14
        v6 = (v6 ^ v10).rotateRight(7)
        v3 = v3 &+ v7 &+ m4
        v15 = (v15 ^ v3).rotateRight(16)
        v11 = v11 &+ v15
        v7 = (v7 ^ v11).rotateRight(12)
        v3 = v3 &+ v7 &+ m13
        v15 = (v15 ^ v3).rotateRight(8)
        v11 = v11 &+ v15
        v7 = (v7 ^ v11).rotateRight(7)
        v0 = v0 &+ v5 &+ m1
        v15 = (v15 ^ v0).rotateRight(16)
        v10 = v10 &+ v15
        v5 = (v5 ^ v10).rotateRight(12)
        v0 = v0 &+ v5 &+ m11
        v15 = (v15 ^ v0).rotateRight(8)
        v10 = v10 &+ v15
        v5 = (v5 ^ v10).rotateRight(7)
        v1 = v1 &+ v6 &+ m12
        v12 = (v12 ^ v1).rotateRight(16)
        v11 = v11 &+ v12
        v6 = (v6 ^ v11).rotateRight(12)
        v1 = v1 &+ v6 &+ m5
        v12 = (v12 ^ v1).rotateRight(8)
        v11 = v11 &+ v12
        v6 = (v6 ^ v11).rotateRight(7)
        v2 = v2 &+ v7 &+ m9
        v13 = (v13 ^ v2).rotateRight(16)
        v8 = v8 &+ v13
        v7 = (v7 ^ v8).rotateRight(12)
        v2 = v2 &+ v7 &+ m14
        v13 = (v13 ^ v2).rotateRight(8)
        v8 = v8 &+ v13
        v7 = (v7 ^ v8).rotateRight(7)
        v3 = v3 &+ v4 &+ m15
        v14 = (v14 ^ v3).rotateRight(16)
        v9 = v9 &+ v14
        v4 = (v4 ^ v9).rotateRight(12)
        v3 = v3 &+ v4 &+ m8
        v14 = (v14 ^ v3).rotateRight(8)
        v9 = v9 &+ v14
        v4 = (v4 ^ v9).rotateRight(7)
        v0 = v0 &+ v4 &+ m3
        v12 = (v12 ^ v0).rotateRight(16)
        v8 = v8 &+ v12
        v4 = (v4 ^ v8).rotateRight(12)
        v0 = v0 &+ v4 &+ m4
        v12 = (v12 ^ v0).rotateRight(8)
        v8 = v8 &+ v12
        v4 = (v4 ^ v8).rotateRight(7)
        v1 = v1 &+ v5 &+ m10
        v13 = (v13 ^ v1).rotateRight(16)
        v9 = v9 &+ v13
        v5 = (v5 ^ v9).rotateRight(12)
        v1 = v1 &+ v5 &+ m12
        v13 = (v13 ^ v1).rotateRight(8)
        v9 = v9 &+ v13
        v5 = (v5 ^ v9).rotateRight(7)
        v2 = v2 &+ v6 &+ m13
        v14 = (v14 ^ v2).rotateRight(16)
        v10 = v10 &+ v14
        v6 = (v6 ^ v10).rotateRight(12)
        v2 = v2 &+ v6 &+ m2
        v14 = (v14 ^ v2).rotateRight(8)
        v10 = v10 &+ v14
        v6 = (v6 ^ v10).rotateRight(7)
        v3 = v3 &+ v7 &+ m7
        v15 = (v15 ^ v3).rotateRight(16)
        v11 = v11 &+ v15
        v7 = (v7 ^ v11).rotateRight(12)
        v3 = v3 &+ v7 &+ m14
        v15 = (v15 ^ v3).rotateRight(8)
        v11 = v11 &+ v15
        v7 = (v7 ^ v11).rotateRight(7)
        v0 = v0 &+ v5 &+ m6
        v15 = (v15 ^ v0).rotateRight(16)
        v10 = v10 &+ v15
        v5 = (v5 ^ v10).rotateRight(12)
        v0 = v0 &+ v5 &+ m5
        v15 = (v15 ^ v0).rotateRight(8)
        v10 = v10 &+ v15
        v5 = (v5 ^ v10).rotateRight(7)
        v1 = v1 &+ v6 &+ m9
        v12 = (v12 ^ v1).rotateRight(16)
        v11 = v11 &+ v12
        v6 = (v6 ^ v11).rotateRight(12)
        v1 = v1 &+ v6 &+ m0
        v12 = (v12 ^ v1).rotateRight(8)
        v11 = v11 &+ v12
        v6 = (v6 ^ v11).rotateRight(7)
        v2 = v2 &+ v7 &+ m11
        v13 = (v13 ^ v2).rotateRight(16)
        v8 = v8 &+ v13
        v7 = (v7 ^ v8).rotateRight(12)
        v2 = v2 &+ v7 &+ m15
        v13 = (v13 ^ v2).rotateRight(8)
        v8 = v8 &+ v13
        v7 = (v7 ^ v8).rotateRight(7)
        v3 = v3 &+ v4 &+ m8
        v14 = (v14 ^ v3).rotateRight(16)
        v9 = v9 &+ v14
        v4 = (v4 ^ v9).rotateRight(12)
        v3 = v3 &+ v4 &+ m1
        v14 = (v14 ^ v3).rotateRight(8)
        v9 = v9 &+ v14
        v4 = (v4 ^ v9).rotateRight(7)
        v0 = v0 &+ v4 &+ m10
        v12 = (v12 ^ v0).rotateRight(16)
        v8 = v8 &+ v12
        v4 = (v4 ^ v8).rotateRight(12)
        v0 = v0 &+ v4 &+ m7
        v12 = (v12 ^ v0).rotateRight(8)
        v8 = v8 &+ v12
        v4 = (v4 ^ v8).rotateRight(7)
        v1 = v1 &+ v5 &+ m12
        v13 = (v13 ^ v1).rotateRight(16)
        v9 = v9 &+ v13
        v5 = (v5 ^ v9).rotateRight(12)
        v1 = v1 &+ v5 &+ m9
        v13 = (v13 ^ v1).rotateRight(8)
        v9 = v9 &+ v13
        v5 = (v5 ^ v9).rotateRight(7)
        v2 = v2 &+ v6 &+ m14
        v14 = (v14 ^ v2).rotateRight(16)
        v10 = v10 &+ v14
        v6 = (v6 ^ v10).rotateRight(12)
        v2 = v2 &+ v6 &+ m3
        v14 = (v14 ^ v2).rotateRight(8)
        v10 = v10 &+ v14
        v6 = (v6 ^ v10).rotateRight(7)
        v3 = v3 &+ v7 &+ m13
        v15 = (v15 ^ v3).rotateRight(16)
        v11 = v11 &+ v15
        v7 = (v7 ^ v11).rotateRight(12)
        v3 = v3 &+ v7 &+ m15
        v15 = (v15 ^ v3).rotateRight(8)
        v11 = v11 &+ v15
        v7 = (v7 ^ v11).rotateRight(7)
        v0 = v0 &+ v5 &+ m4
        v15 = (v15 ^ v0).rotateRight(16)
        v10 = v10 &+ v15
        v5 = (v5 ^ v10).rotateRight(12)
        v0 = v0 &+ v5 &+ m0
        v15 = (v15 ^ v0).rotateRight(8)
        v10 = v10 &+ v15
        v5 = (v5 ^ v10).rotateRight(7)
        v1 = v1 &+ v6 &+ m11
        v12 = (v12 ^ v1).rotateRight(16)
        v11 = v11 &+ v12
        v6 = (v6 ^ v11).rotateRight(12)
        v1 = v1 &+ v6 &+ m2
        v12 = (v12 ^ v1).rotateRight(8)
        v11 = v11 &+ v12
        v6 = (v6 ^ v11).rotateRight(7)
        v2 = v2 &+ v7 &+ m5
        v13 = (v13 ^ v2).rotateRight(16)
        v8 = v8 &+ v13
        v7 = (v7 ^ v8).rotateRight(12)
        v2 = v2 &+ v7 &+ m8
        v13 = (v13 ^ v2).rotateRight(8)
        v8 = v8 &+ v13
        v7 = (v7 ^ v8).rotateRight(7)
        v3 = v3 &+ v4 &+ m1
        v14 = (v14 ^ v3).rotateRight(16)
        v9 = v9 &+ v14
        v4 = (v4 ^ v9).rotateRight(12)
        v3 = v3 &+ v4 &+ m6
        v14 = (v14 ^ v3).rotateRight(8)
        v9 = v9 &+ v14
        v4 = (v4 ^ v9).rotateRight(7)
        v0 = v0 &+ v4 &+ m12
        v12 = (v12 ^ v0).rotateRight(16)
        v8 = v8 &+ v12
        v4 = (v4 ^ v8).rotateRight(12)
        v0 = v0 &+ v4 &+ m13
        v12 = (v12 ^ v0).rotateRight(8)
        v8 = v8 &+ v12
        v4 = (v4 ^ v8).rotateRight(7)
        v1 = v1 &+ v5 &+ m9
        v13 = (v13 ^ v1).rotateRight(16)
        v9 = v9 &+ v13
        v5 = (v5 ^ v9).rotateRight(12)
        v1 = v1 &+ v5 &+ m11
        v13 = (v13 ^ v1).rotateRight(8)
        v9 = v9 &+ v13
        v5 = (v5 ^ v9).rotateRight(7)
        v2 = v2 &+ v6 &+ m15
        v14 = (v14 ^ v2).rotateRight(16)
        v10 = v10 &+ v14
        v6 = (v6 ^ v10).rotateRight(12)
        v2 = v2 &+ v6 &+ m10
        v14 = (v14 ^ v2).rotateRight(8)
        v10 = v10 &+ v14
        v6 = (v6 ^ v10).rotateRight(7)
        v3 = v3 &+ v7 &+ m14
        v15 = (v15 ^ v3).rotateRight(16)
        v11 = v11 &+ v15
        v7 = (v7 ^ v11).rotateRight(12)
        v3 = v3 &+ v7 &+ m8
        v15 = (v15 ^ v3).rotateRight(8)
        v11 = v11 &+ v15
        v7 = (v7 ^ v11).rotateRight(7)
        v0 = v0 &+ v5 &+ m7
        v15 = (v15 ^ v0).rotateRight(16)
        v10 = v10 &+ v15
        v5 = (v5 ^ v10).rotateRight(12)
        v0 = v0 &+ v5 &+ m2
        v15 = (v15 ^ v0).rotateRight(8)
        v10 = v10 &+ v15
        v5 = (v5 ^ v10).rotateRight(7)
        v1 = v1 &+ v6 &+ m5
        v12 = (v12 ^ v1).rotateRight(16)
        v11 = v11 &+ v12
        v6 = (v6 ^ v11).rotateRight(12)
        v1 = v1 &+ v6 &+ m3
        v12 = (v12 ^ v1).rotateRight(8)
        v11 = v11 &+ v12
        v6 = (v6 ^ v11).rotateRight(7)
        v2 = v2 &+ v7 &+ m0
        v13 = (v13 ^ v2).rotateRight(16)
        v8 = v8 &+ v13
        v7 = (v7 ^ v8).rotateRight(12)
        v2 = v2 &+ v7 &+ m1
        v13 = (v13 ^ v2).rotateRight(8)
        v8 = v8 &+ v13
        v7 = (v7 ^ v8).rotateRight(7)
        v3 = v3 &+ v4 &+ m6
        v14 = (v14 ^ v3).rotateRight(16)
        v9 = v9 &+ v14
        v4 = (v4 ^ v9).rotateRight(12)
        v3 = v3 &+ v4 &+ m4
        v14 = (v14 ^ v3).rotateRight(8)
        v9 = v9 &+ v14
        v4 = (v4 ^ v9).rotateRight(7)
        v0 = v0 &+ v4 &+ m9
        v12 = (v12 ^ v0).rotateRight(16)
        v8 = v8 &+ v12
        v4 = (v4 ^ v8).rotateRight(12)
        v0 = v0 &+ v4 &+ m14
        v12 = (v12 ^ v0).rotateRight(8)
        v8 = v8 &+ v12
        v4 = (v4 ^ v8).rotateRight(7)
        v1 = v1 &+ v5 &+ m11
        v13 = (v13 ^ v1).rotateRight(16)
        v9 = v9 &+ v13
        v5 = (v5 ^ v9).rotateRight(12)
        v1 = v1 &+ v5 &+ m5
        v13 = (v13 ^ v1).rotateRight(8)
        v9 = v9 &+ v13
        v5 = (v5 ^ v9).rotateRight(7)
        v2 = v2 &+ v6 &+ m8
        v14 = (v14 ^ v2).rotateRight(16)
        v10 = v10 &+ v14
        v6 = (v6 ^ v10).rotateRight(12)
        v2 = v2 &+ v6 &+ m12
        v14 = (v14 ^ v2).rotateRight(8)
        v10 = v10 &+ v14
        v6 = (v6 ^ v10).rotateRight(7)
        v3 = v3 &+ v7 &+ m15
        v15 = (v15 ^ v3).rotateRight(16)
        v11 = v11 &+ v15
        v7 = (v7 ^ v11).rotateRight(12)
        v3 = v3 &+ v7 &+ m1
        v15 = (v15 ^ v3).rotateRight(8)
        v11 = v11 &+ v15
        v7 = (v7 ^ v11).rotateRight(7)
        v0 = v0 &+ v5 &+ m13
        v15 = (v15 ^ v0).rotateRight(16)
        v10 = v10 &+ v15
        v5 = (v5 ^ v10).rotateRight(12)
        v0 = v0 &+ v5 &+ m3
        v15 = (v15 ^ v0).rotateRight(8)
        v10 = v10 &+ v15
        v5 = (v5 ^ v10).rotateRight(7)
        v1 = v1 &+ v6 &+ m0
        v12 = (v12 ^ v1).rotateRight(16)
        v11 = v11 &+ v12
        v6 = (v6 ^ v11).rotateRight(12)
        v1 = v1 &+ v6 &+ m10
        v12 = (v12 ^ v1).rotateRight(8)
        v11 = v11 &+ v12
        v6 = (v6 ^ v11).rotateRight(7)
        v2 = v2 &+ v7 &+ m2
        v13 = (v13 ^ v2).rotateRight(16)
        v8 = v8 &+ v13
        v7 = (v7 ^ v8).rotateRight(12)
        v2 = v2 &+ v7 &+ m6
        v13 = (v13 ^ v2).rotateRight(8)
        v8 = v8 &+ v13
        v7 = (v7 ^ v8).rotateRight(7)
        v3 = v3 &+ v4 &+ m4
        v14 = (v14 ^ v3).rotateRight(16)
        v9 = v9 &+ v14
        v4 = (v4 ^ v9).rotateRight(12)
        v3 = v3 &+ v4 &+ m7
        v14 = (v14 ^ v3).rotateRight(8)
        v9 = v9 &+ v14
        v4 = (v4 ^ v9).rotateRight(7)
        v0 = v0 &+ v4 &+ m11
        v12 = (v12 ^ v0).rotateRight(16)
        v8 = v8 &+ v12
        v4 = (v4 ^ v8).rotateRight(12)
        v0 = v0 &+ v4 &+ m15
        v12 = (v12 ^ v0).rotateRight(8)
        v8 = v8 &+ v12
        v4 = (v4 ^ v8).rotateRight(7)
        v1 = v1 &+ v5 &+ m5
        v13 = (v13 ^ v1).rotateRight(16)
        v9 = v9 &+ v13
        v5 = (v5 ^ v9).rotateRight(12)
        v1 = v1 &+ v5 &+ m0
        v13 = (v13 ^ v1).rotateRight(8)
        v9 = v9 &+ v13
        v5 = (v5 ^ v9).rotateRight(7)
        v2 = v2 &+ v6 &+ m1
        v14 = (v14 ^ v2).rotateRight(16)
        v10 = v10 &+ v14
        v6 = (v6 ^ v10).rotateRight(12)
        v2 = v2 &+ v6 &+ m9
        v14 = (v14 ^ v2).rotateRight(8)
        v10 = v10 &+ v14
        v6 = (v6 ^ v10).rotateRight(7)
        v3 = v3 &+ v7 &+ m8
        v15 = (v15 ^ v3).rotateRight(16)
        v11 = v11 &+ v15
        v7 = (v7 ^ v11).rotateRight(12)
        v3 = v3 &+ v7 &+ m6
        v15 = (v15 ^ v3).rotateRight(8)
        v11 = v11 &+ v15
        v7 = (v7 ^ v11).rotateRight(7)
        v0 = v0 &+ v5 &+ m14
        v15 = (v15 ^ v0).rotateRight(16)
        v10 = v10 &+ v15
        v5 = (v5 ^ v10).rotateRight(12)
        v0 = v0 &+ v5 &+ m10
        v15 = (v15 ^ v0).rotateRight(8)
        v10 = v10 &+ v15
        v5 = (v5 ^ v10).rotateRight(7)
        v1 = v1 &+ v6 &+ m2
        v12 = (v12 ^ v1).rotateRight(16)
        v11 = v11 &+ v12
        v6 = (v6 ^ v11).rotateRight(12)
        v1 = v1 &+ v6 &+ m12
        v12 = (v12 ^ v1).rotateRight(8)
        v11 = v11 &+ v12
        v6 = (v6 ^ v11).rotateRight(7)
        v2 = v2 &+ v7 &+ m3
        v13 = (v13 ^ v2).rotateRight(16)
        v8 = v8 &+ v13
        v7 = (v7 ^ v8).rotateRight(12)
        v2 = v2 &+ v7 &+ m4
        v13 = (v13 ^ v2).rotateRight(8)
        v8 = v8 &+ v13
        v7 = (v7 ^ v8).rotateRight(7)
        v3 = v3 &+ v4 &+ m7
        v14 = (v14 ^ v3).rotateRight(16)
        v9 = v9 &+ v14
        v4 = (v4 ^ v9).rotateRight(12)
        v3 = v3 &+ v4 &+ m13
        v14 = (v14 ^ v3).rotateRight(8)
        v9 = v9 &+ v14
        v4 = (v4 ^ v9).rotateRight(7)
        var result = SIMD16<UInt32>(repeating: 0)
        result[0] = v0 ^ v8
        result[1] = v1 ^ v9
        result[2] = v2 ^ v10
        result[3] = v3 ^ v11
        result[4] = v4 ^ v12
        result[5] = v5 ^ v13
        result[6] = v6 ^ v14
        result[7] = v7 ^ v15
        result[8] = v8 ^ cv[0]
        result[9] = v9 ^ cv[1]
        result[10] = v10 ^ cv[2]
        result[11] = v11 ^ cv[3]
        result[12] = v12 ^ cv[4]
        result[13] = v13 ^ cv[5]
        result[14] = v14 ^ cv[6]
        result[15] = v15 ^ cv[7]
        return result
    }

}

private extension UInt32 {
    @inline(__always) func rotateRight(_ n: UInt32) -> UInt32 { (self >> n) | (self << (32-n)) }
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
