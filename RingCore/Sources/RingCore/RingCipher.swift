#if canImport(CommonCrypto)
import CommonCrypto
import Foundation

/// Answers the ring's login challenge: AES-128-ECB with PKCS#7 padding over the
/// nonce. The ring's firmware dictates this scheme.
public enum RingCipher {
    public static func response(nonce: [UInt8], key: [UInt8]) throws -> [UInt8] {
        guard key.count == kCCKeySizeAES128, nonce.count < kCCBlockSizeAES128 else {
            throw RingError.unexpectedReply("login challenge")
        }
        var output = [UInt8](repeating: 0, count: kCCBlockSizeAES128)
        var written = 0
        let status = CCCrypt(
            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
            key, key.count, nil, nonce, nonce.count, &output, output.count, &written)
        guard status == kCCSuccess, written == output.count else {
            throw RingError.unexpectedReply("login challenge")
        }
        return output
    }
}
#endif
