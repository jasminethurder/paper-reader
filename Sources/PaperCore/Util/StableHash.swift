import Foundation
import CryptoKit

/// 跨进程稳定的哈希（Swift 的 `hashValue` 每次启动都会变，不能用于缓存键或文件名）
public enum StableHash {
    public static func hex(_ s: String, bytes: Int = 12) -> String {
        let digest = SHA256.hash(data: Data(s.utf8))
        return digest.prefix(bytes).map { String(format: "%02x", $0) }.joined()
    }
}
