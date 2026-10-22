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
    public init() { chunk.reserveCapacity(4096) }

    public mutating func update(_ input: UnsafeRawBufferPointer) {
        let bytes = input.bindMemory(to: UInt8.self)
        var offset = 0
        while offset < bytes.count {
            if chunk.count == 4096 { processChunks(4) }
            let amount = min(4096 - chunk.count, bytes.count - offset)
            chunk.append(contentsOf: bytes[offset..<(offset + amount)])
            offset += amount
        }
    }
    public mutating func update(_ data: Data) { data.withUnsafeBytes { update($0) } }

    public mutating func finalize() -> [UInt8] {
        while chunk.count > 1024 {
            let completedChunks = min(4, (chunk.count - 1) / 1024)
            processChunks(completedChunks)
        }
        var output = chunkOutput(chunk, counter: chunkCounter)
        var parents = stack
        while let left = parents.popLast() { output = parentOutput(left, output.chainingValue) }
        return output.rootBytes(32)
    }

    private mutating func pushCV(_ input: [UInt32]) {
        var cv = input
        chunkCounter += 1
        var total = chunkCounter
        while total & 1 == 0 {
            cv = parentOutput(stack.removeLast(), cv).chainingValue
            total >>= 1
        }
        stack.append(cv)
    }

    private mutating func processChunks(_ count: Int) {
        precondition((1...4).contains(count) && chunk.count >= count * 1024)
        let iv = Self.iv
        var cv = (0..<8).map { SIMD4<UInt32>(repeating: iv[$0]) }
        var state = [SIMD4<UInt32>](repeating: SIMD4<UInt32>(repeating: 0), count: 16)
        var message = [SIMD4<UInt32>](repeating: SIMD4<UInt32>(repeating: 0), count: 16)
        var countersLow = SIMD4<UInt32>(repeating: 0)
        var countersHigh = SIMD4<UInt32>(repeating: 0)
        for lane in 0..<count {
            let value = chunkCounter + UInt64(lane)
            countersLow[lane] = UInt32(truncatingIfNeeded: value)
            countersHigh[lane] = UInt32(truncatingIfNeeded: value >> 32)
        }
        for blockIndex in 0..<16 {
            for wordIndex in 0..<16 {
                var word = SIMD4<UInt32>(repeating: 0)
                for lane in 0..<count {
                    let offset = lane * 1024 + blockIndex * 64 + wordIndex * 4
                    word[lane] = UInt32(chunk[offset]) | UInt32(chunk[offset + 1]) << 8 | UInt32(chunk[offset + 2]) << 16 | UInt32(chunk[offset + 3]) << 24
                }
                message[wordIndex] = word
            }
            Self.compressFourChunks(
                chainingValues: &cv,
                state: &state,
                message: message,
                countersLow: countersLow,
                countersHigh: countersHigh,
                flags: (blockIndex == 0 ? 1 : 0) | (blockIndex == 15 ? 2 : 0)
            )
        }
        for lane in 0..<count {
            var scalarCV = [UInt32](repeating: 0, count: 8)
            for word in 0..<8 { scalarCV[word] = cv[word][lane] }
            pushCV(scalarCV)
        }
        chunk.removeSubrange(0..<(count * 1024))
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
    private static let messageSchedule: [[Int]] = [[0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15],[2,6,3,10,7,0,4,13,1,11,12,5,9,14,15,8],[3,4,10,12,13,2,7,14,6,5,9,0,11,15,8,1],[10,7,12,9,14,3,13,15,4,0,11,2,5,8,1,6],[12,13,9,11,15,10,14,8,7,2,5,3,0,1,6,4],[9,14,11,5,8,12,15,1,13,3,0,10,2,6,4,7],[11,15,5,0,1,9,8,6,14,10,2,12,3,4,7,13]]

    private static func rotateRight(_ value: SIMD4<UInt32>, _ amount: UInt32) -> SIMD4<UInt32> {
        (value &>> SIMD4<UInt32>(repeating: amount)) | (value &<< SIMD4<UInt32>(repeating: 32 - amount))
    }

    @inline(__always) private static func mix(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: SIMD4<UInt32>, _ y: SIMD4<UInt32>, _ state: inout [SIMD4<UInt32>]) {
        state[a] = state[a] &+ state[b] &+ x
        state[d] = rotateRight(state[d] ^ state[a], 16)
        state[c] = state[c] &+ state[d]
        state[b] = rotateRight(state[b] ^ state[c], 12)
        state[a] = state[a] &+ state[b] &+ y
        state[d] = rotateRight(state[d] ^ state[a], 8)
        state[c] = state[c] &+ state[d]
        state[b] = rotateRight(state[b] ^ state[c], 7)
    }

    private static func compressFourChunks(
        chainingValues: inout [SIMD4<UInt32>],
        state: inout [SIMD4<UInt32>],
        message: [SIMD4<UInt32>],
        countersLow: SIMD4<UInt32>,
        countersHigh: SIMD4<UInt32>,
        flags: UInt32
    ) {
        for i in 0..<8 { state[i] = chainingValues[i] }
        let iv = Self.iv
        state[8] = SIMD4(repeating: iv[0]); state[9] = SIMD4(repeating: iv[1])
        state[10] = SIMD4(repeating: iv[2]); state[11] = SIMD4(repeating: iv[3])
        state[12] = countersLow; state[13] = countersHigh
        state[14] = SIMD4(repeating: 64); state[15] = SIMD4(repeating: flags)
        for round in 0..<7 {
            let p = Self.messageSchedule[round]
            mix(0,4,8,12,message[p[0]],message[p[1]],&state)
            mix(1,5,9,13,message[p[2]],message[p[3]],&state)
            mix(2,6,10,14,message[p[4]],message[p[5]],&state)
            mix(3,7,11,15,message[p[6]],message[p[7]],&state)
            mix(0,5,10,15,message[p[8]],message[p[9]],&state)
            mix(1,6,11,12,message[p[10]],message[p[11]],&state)
            mix(2,7,8,13,message[p[12]],message[p[13]],&state)
            mix(3,4,9,14,message[p[14]],message[p[15]],&state)
        }
        for i in 0..<8 { chainingValues[i] = state[i] ^ state[i+8] }
    }

    private static func compress(_ cv: [UInt32], _ block: SIMD16<UInt32>, _ counter: UInt64, _ blockLen: UInt32, _ flags: UInt32) -> SIMD16<UInt32> {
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
