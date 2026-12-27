import Foundation
import CommonCrypto

/// Small CommonCrypto-backed primitives used by the MusicFree plugin bridge.
/// They exist separately from `LXCrypto` because MusicFree's `crypto-js` shim
/// needs hashes/HMACs and AES in both directions with explicit padding modes.
enum MusicFreeCrypto {
    private static let hexDigits = Array("0123456789abcdef".utf8)

    static func normalizeAlgorithm(_ raw: String) -> String {
        raw.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
    }

    static func hashHex(algorithm: String, data: Data) -> String {
        switch normalizeAlgorithm(algorithm) {
        case "md5":
            var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_MD5($0.baseAddress, CC_LONG(data.count), &digest) }
            return hex(digest)
        case "sha1":
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA1($0.baseAddress, CC_LONG(data.count), &digest) }
            return hex(digest)
        case "sha224":
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA224_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA224($0.baseAddress, CC_LONG(data.count), &digest) }
            return hex(digest)
        case "sha256":
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(data.count), &digest) }
            return hex(digest)
        case "sha384":
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA384_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA384($0.baseAddress, CC_LONG(data.count), &digest) }
            return hex(digest)
        case "sha512":
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA512_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA512($0.baseAddress, CC_LONG(data.count), &digest) }
            return hex(digest)
        default:
            return ""
        }
    }

    static func hmacHex(algorithm: String, key: Data, data: Data) -> String {
        let normalized = normalizeAlgorithm(algorithm)
        let resolved: (CCHmacAlgorithm, Int)
        switch normalized {
        case "md5": resolved = (CCHmacAlgorithm(kCCHmacAlgMD5), Int(CC_MD5_DIGEST_LENGTH))
        case "sha1": resolved = (CCHmacAlgorithm(kCCHmacAlgSHA1), Int(CC_SHA1_DIGEST_LENGTH))
        case "sha256": resolved = (CCHmacAlgorithm(kCCHmacAlgSHA256), Int(CC_SHA256_DIGEST_LENGTH))
        case "sha512": resolved = (CCHmacAlgorithm(kCCHmacAlgSHA512), Int(CC_SHA512_DIGEST_LENGTH))
        default: return ""
        }
        var digest = [UInt8](repeating: 0, count: resolved.1)
        key.withUnsafeBytes { keyBytes in
            data.withUnsafeBytes { dataBytes in
                CCHmac(
                    resolved.0,
                    keyBytes.baseAddress,
                    key.count,
                    dataBytes.baseAddress,
                    data.count,
                    &digest
                )
            }
        }
        return hex(digest)
    }

    static func aesEncrypt(
        data: Data,
        key: Data,
        iv: Data,
        mode: String,
        padding: Bool
    ) -> Data? {
        aes(
            data: data,
            key: key,
            iv: iv,
            mode: mode,
            padding: padding,
            operation: CCOperation(kCCEncrypt)
        )
    }

    static func aesDecrypt(
        data: Data,
        key: Data,
        iv: Data,
        mode: String,
        padding: Bool
    ) -> Data? {
        aes(
            data: data,
            key: key,
            iv: iv,
            mode: mode,
            padding: padding,
            operation: CCOperation(kCCDecrypt)
        )
    }

    static func randomBytes(_ count: Int) -> Data {
        let limited = max(0, min(count, 1_048_576))
        guard limited > 0 else { return Data() }
        var generator = SystemRandomNumberGenerator()
        return Data((0..<limited).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    private static func aes(
        data: Data,
        key: Data,
        iv: Data,
        mode: String,
        padding: Bool,
        operation: CCOperation
    ) -> Data? {
        guard key.count == 16 || key.count == 24 || key.count == 32 else { return nil }
        let normalizedMode = mode.uppercased()
        let isECB = normalizedMode == "ECB"
        var options = CCOptions()
        if isECB {
            options |= CCOptions(kCCOptionECBMode)
        }
        if padding {
            options |= CCOptions(kCCOptionPKCS7Padding)
        }

        var output = [UInt8](repeating: 0, count: max(1, data.count + kCCBlockSizeAES128))
        var outputLength = 0
        var status: CCCryptorStatus

        if isECB {
            status = key.withUnsafeBytes { keyBytes in
                data.withUnsafeBytes { dataBytes in
                    CCCrypt(
                        operation,
                        CCAlgorithm(kCCAlgorithmAES),
                        options,
                        keyBytes.baseAddress,
                        key.count,
                        nil,
                        dataBytes.baseAddress,
                        data.count,
                        &output,
                        output.count,
                        &outputLength
                    )
                }
            }
        } else {
            let ivData = normalizedIV(iv)
            status = key.withUnsafeBytes { keyBytes in
                ivData.withUnsafeBytes { ivBytes in
                    data.withUnsafeBytes { dataBytes in
                        CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            options,
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            dataBytes.baseAddress,
                            data.count,
                            &output,
                            output.count,
                            &outputLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return Data(output.prefix(outputLength))
    }

    private static func normalizedIV(_ iv: Data) -> Data {
        if iv.count == kCCBlockSizeAES128 { return iv }
        if iv.count > kCCBlockSizeAES128 { return Data(iv.prefix(kCCBlockSizeAES128)) }
        return iv + Data(repeating: 0, count: kCCBlockSizeAES128 - iv.count)
    }

    private static func hex(_ bytes: [UInt8]) -> String {
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            output.append(hexDigits[Int(byte >> 4)])
            output.append(hexDigits[Int(byte & 0x0f)])
        }
        return String(decoding: output, as: UTF8.self)
    }
}
