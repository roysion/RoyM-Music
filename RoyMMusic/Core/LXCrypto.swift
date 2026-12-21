import Foundation
import CommonCrypto

/// Small crypto helpers shared by the LX host bridge and the built-in platform
/// search adapters. Binary compatibility with LX Music requires the same
/// transformations that the official 客户端 uses for its public platform APIs.
enum LXCrypto {
    static func md5Hex(_ value: String) -> String {
        md5Hex(Data(value.utf8))
    }

    static func md5Hex(_ data: Data) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        data.withUnsafeBytes { bytes in
            _ = CC_MD5(bytes.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.hexString
    }

    static func sha1Hex(_ value: String) -> String {
        let data = Data(value.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        data.withUnsafeBytes { bytes in
            _ = CC_SHA1(bytes.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.hexString
    }

    static func randomBytes(_ count: Int) -> Data {
        guard count > 0 else { return Data() }
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    static func base64(_ data: Data) -> String {
        data.base64EncodedString()
    }

    static func data(base64: String) -> Data? {
        Data(base64Encoded: base64, options: [.ignoreUnknownCharacters])
    }

    /// AES encryption using PKCS#7 padding by default. LX's mobile bridge uses
    /// PKCS#7 for CBC and disables padding for ECB; callers can choose.
    static func aesEncrypt(
        _ data: Data,
        key: Data,
        iv: Data = Data(),
        mode: AESMode,
        padding: Bool = true
    ) -> Data? {
        guard !data.isEmpty, !key.isEmpty else { return nil }
        var options = CCOptions()
        switch mode {
        case .cbc:
            options = padding ? CCOptions(kCCOptionPKCS7Padding) : CCOptions()
        case .ecb:
            options = CCOptions(kCCOptionECBMode)
            if padding { options |= CCOptions(kCCOptionPKCS7Padding) }
        }

        var output = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
        var outputLength: size_t = 0
        let ivData = mode == .cbc && iv.isEmpty ? Data(repeating: 0, count: kCCBlockSizeAES128) : iv
        let status = key.withUnsafeBytes { keyBytes in
            ivData.withUnsafeBytes { ivBytes in
                data.withUnsafeBytes { inputBytes in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        options,
                        keyBytes.baseAddress,
                        key.count,
                        mode == .ecb ? nil : ivBytes.baseAddress,
                        inputBytes.baseAddress,
                        data.count,
                        &output,
                        output.count,
                        &outputLength
                    )
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return Data(output.prefix(outputLength))
    }

    enum AESMode {
        case cbc
        case ecb
    }

    /// Raw RSA (no padding): m^exponent mod modulus, rendered as big-endian bytes.
    static func rawRSA(
        input: Data,
        modulusHex: String,
        exponent: UInt32,
        outputCount: Int
    ) -> Data? {
        let modulus = LXBigUInt(hexString: modulusHex)
        guard !modulus.isZero else { return nil }
        let message = LXBigUInt(data: input)
        return message.pow(exponent, mod: modulus).data(count: outputCount)
    }
}

private extension Array where Element == UInt8 {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

/// Minimal unsigned big integer for the RSA transformation used by NetEase's
/// weapi request format. The limb arithmetic is adapted from Beans Music (MIT).
struct LXBigUInt {
    private(set) var limbs: [UInt32]

    init(limbs: [UInt32]) {
        self.limbs = limbs
        normalize()
    }

    init(integer: UInt32) {
        self.limbs = integer == 0 ? [] : [integer]
    }

    init(data: Data) {
        let bytes = [UInt8](data)
        var result: [UInt32] = []
        var index = bytes.count
        while index > 0 {
            let start = max(0, index - 4)
            var value: UInt32 = 0
            for offset in start..<index {
                value = (value << 8) | UInt32(bytes[offset])
            }
            result.append(value)
            index = start
        }
        self.init(limbs: result)
    }

    init(hexString: String) {
        var value = hexString
        if value.hasPrefix("0x") { value.removeFirst(2) }
        if value.count.isMultiple(of: 2) == false { value = "0" + value }
        var bytes: [UInt8] = []
        var index = value.startIndex
        while index < value.endIndex {
            let next = value.index(index, offsetBy: 2)
            bytes.append(UInt8(value[index..<next], radix: 16) ?? 0)
            index = next
        }
        self.init(data: Data(bytes))
    }

    var isZero: Bool {
        limbs.allSatisfy { $0 == 0 }
    }

    private mutating func normalize() {
        while let last = limbs.last, last == 0 {
            limbs.removeLast()
        }
    }

    private var bitWidth: Int {
        guard let top = limbs.last else { return 0 }
        return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
    }

    private func bit(at index: Int) -> Bool {
        let limbIndex = index / 32
        guard limbIndex < limbs.count else { return false }
        return limbs[limbIndex] & (1 << UInt32(index % 32)) != 0
    }

    static func < (lhs: LXBigUInt, rhs: LXBigUInt) -> Bool {
        if lhs.limbs.count != rhs.limbs.count { return lhs.limbs.count < rhs.limbs.count }
        for index in stride(from: lhs.limbs.count - 1, through: 0, by: -1)
        where lhs.limbs[index] != rhs.limbs[index] {
            return lhs.limbs[index] < rhs.limbs[index]
        }
        return false
    }

    private static func >= (lhs: LXBigUInt, rhs: LXBigUInt) -> Bool {
        !(lhs < rhs)
    }

    private func doubled() -> LXBigUInt {
        var result: [UInt32] = []
        var carry: UInt32 = 0
        for limb in limbs {
            let value = (limb << 1) | carry
            result.append(value)
            carry = limb >> 31
        }
        if carry != 0 { result.append(carry) }
        return LXBigUInt(limbs: result)
    }

    private func incremented() -> LXBigUInt {
        var result = limbs
        var index = 0
        while index < result.count {
            let value = result[index] &+ 1
            result[index] = value
            if value != 0 { break }
            index += 1
        }
        if index == result.count { result.append(1) }
        return LXBigUInt(limbs: result)
    }

    private func subtracting(_ other: LXBigUInt) -> LXBigUInt {
        var result: [UInt32] = []
        var borrow: UInt32 = 0
        let count = max(limbs.count, other.limbs.count)
        for index in 0..<count {
            let left = index < limbs.count ? limbs[index] : 0
            let right = index < other.limbs.count ? other.limbs[index] : 0
            let (first, firstBorrow) = left.subtractingReportingOverflow(right)
            let (second, secondBorrow) = first.subtractingReportingOverflow(borrow)
            result.append(second)
            borrow = (firstBorrow || secondBorrow) ? 1 : 0
        }
        return LXBigUInt(limbs: result)
    }

    private func multiplied(by other: LXBigUInt) -> LXBigUInt {
        var result = [UInt64](repeating: 0, count: limbs.count + other.limbs.count)
        for leftIndex in 0..<limbs.count {
            var carry: UInt64 = 0
            for rightIndex in 0..<other.limbs.count {
                let position = leftIndex + rightIndex
                let current =
                    result[position]
                    + UInt64(limbs[leftIndex]) * UInt64(other.limbs[rightIndex])
                    + carry
                result[position] = current & 0xFFFF_FFFF
                carry = current >> 32
            }
            var position = leftIndex + other.limbs.count
            var pendingCarry = carry
            while pendingCarry != 0, position < result.count {
                let sum = result[position] + pendingCarry
                result[position] = sum & 0xFFFF_FFFF
                pendingCarry = sum >> 32
                position += 1
            }
        }
        return LXBigUInt(limbs: result.map { UInt32($0 & 0xFFFF_FFFF) })
    }

    private func mod(_ divisor: LXBigUInt) -> LXBigUInt {
        guard !divisor.isZero else { return LXBigUInt(integer: 0) }
        if self < divisor { return self }
        var remainder = LXBigUInt(integer: 0)
        let width = bitWidth
        guard width > 0 else { return remainder }
        for index in stride(from: width - 1, through: 0, by: -1) {
            remainder = remainder.doubled()
            if bit(at: index) {
                remainder = remainder.incremented()
            }
            if remainder >= divisor {
                remainder = remainder.subtracting(divisor)
            }
        }
        return remainder
    }

    func pow(_ exponent: UInt32, mod modulus: LXBigUInt) -> LXBigUInt {
        var result = LXBigUInt(integer: 1)
        var base = self.mod(modulus)
        var remaining = exponent
        while remaining > 0 {
            if remaining & 1 == 1 {
                result = result.multiplied(by: base).mod(modulus)
            }
            base = base.multiplied(by: base).mod(modulus)
            remaining >>= 1
        }
        return result
    }

    func data(count: Int) -> Data {
        var bytes: [UInt8] = []
        for limb in limbs.reversed() {
            bytes.append(UInt8((limb >> 24) & 0xFF))
            bytes.append(UInt8((limb >> 16) & 0xFF))
            bytes.append(UInt8((limb >> 8) & 0xFF))
            bytes.append(UInt8(limb & 0xFF))
        }
        while bytes.count > count {
            bytes.removeFirst()
        }
        while bytes.count < count {
            bytes.insert(0, at: 0)
        }
        return Data(bytes)
    }
}
