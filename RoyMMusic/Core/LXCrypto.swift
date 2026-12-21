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

    /// RSA public-key encryption without padding, matching LX Music's mobile
    /// `lx.utils.crypto.rsaEncrypt` behavior. The input is left-padded to the
    /// modulus size before exponentiation.
    static func rsaEncryptNoPadding(input: Data, publicKeyPEM: String) -> Data? {
        guard let key = parseRSAPublicKey(publicKeyPEM) else { return nil }
        guard input.count <= key.modulus.count else { return nil }
        let modulus = LXBigUInt(data: key.modulus)
        var padded = Data(repeating: 0, count: key.modulus.count - input.count)
        padded.append(input)
        let message = LXBigUInt(data: padded)
        return message.pow(key.exponent, mod: modulus).data(count: key.modulus.count)
    }

    private static func parseRSAPublicKey(_ pem: String) -> (modulus: Data, exponent: UInt32)? {
        let isPKCS1 = pem.contains("BEGIN RSA PUBLIC KEY")
        let base64 = pem
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("-----") }
            .joined()
        guard let der = Data(base64Encoded: base64) else { return nil }

        let keyDER: Data
        if isPKCS1 {
            keyDER = der
        } else {
            var outer = DERReader(data: der)
            guard let sequence = outer.next(), sequence.tag == 0x30 else { return nil }
            var inner = DERReader(data: sequence.value)
            guard let algorithm = inner.next(), algorithm.tag == 0x30 else { return nil }
            guard let bitString = inner.next(), bitString.tag == 0x03,
                  bitString.value.count > 1 else { return nil }
            keyDER = bitString.value.subdata(in: 1..<bitString.value.count)
        }

        var reader = DERReader(data: keyDER)
        guard let sequence = reader.next(), sequence.tag == 0x30 else { return nil }
        var fields = DERReader(data: sequence.value)
        guard let modulusValue = fields.next(), modulusValue.tag == 0x02,
              let exponentValue = fields.next(), exponentValue.tag == 0x02 else {
            return nil
        }
        var modulus = modulusValue.value
        while modulus.count > 1, modulus.first == 0 {
            modulus.removeFirst()
        }
        var exponentBytes = exponentValue.value
        while exponentBytes.count > 1, exponentBytes.first == 0 {
            exponentBytes.removeFirst()
        }
        guard exponentBytes.count <= 4 else { return nil }
        var exponent: UInt32 = 0
        for byte in exponentBytes {
            exponent = (exponent << 8) | UInt32(byte)
        }
        guard !modulus.isEmpty, exponent > 0 else { return nil }
        return (modulus, exponent)
    }
}

private extension Array where Element == UInt8 {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

private struct DERReader {
    let data: Data
    var offset: Int = 0

    mutating func next() -> (tag: UInt8, value: Data)? {
        guard offset < data.count else { return nil }
        let tag = data[offset]
        offset += 1
        guard offset < data.count else { return nil }
        let firstLengthByte = data[offset]
        offset += 1
        let length: Int
        if firstLengthByte & 0x80 == 0 {
            length = Int(firstLengthByte)
        } else {
            let byteCount = Int(firstLengthByte & 0x7F)
            guard byteCount > 0, byteCount <= 4, offset + byteCount <= data.count else {
                return nil
            }
            var parsed = 0
            for _ in 0..<byteCount {
                parsed = (parsed << 8) | Int(data[offset])
                offset += 1
            }
            length = parsed
        }
        guard offset + length <= data.count else { return nil }
        let value = data.subdata(in: offset..<(offset + length))
        offset += length
        return (tag, value)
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
            if !(remainder < divisor) {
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
