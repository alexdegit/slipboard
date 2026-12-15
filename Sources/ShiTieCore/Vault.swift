import CryptoKit
import Foundation
import Security

/// 加密落盘数据。AES-256-GCM：既看不到内容，也无法悄悄篡改。
public struct Vault {
    private let key: SymmetricKey

    public init(key: SymmetricKey) { self.key = key }

    /// `context` 绑定用途，防止把一条密文挪到另一处使用。
    func seal(_ data: Data, context: String) throws -> Data {
        try AES.GCM.seal(data, using: key, authenticating: Data(context.utf8)).combined!
    }

    func open(_ data: Data, context: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: Data(context.utf8))
    }

    /// 带密钥的指纹。普通哈希会让人靠猜来验证短密码。
    func fingerprint(_ digest: Data) -> String {
        HMAC<SHA256>.authenticationCode(for: digest, using: key).map { String(format: "%02x", $0) }.joined()
    }
}

/// 密钥放在登录钥匙串，系统只允许签名相同的拾贴直接读取，其他程序读取会弹窗要密码。
public enum KeyStore {
    static let service = "拾贴历史加密密钥"

    /// `allowCreate` 为 false 时绝不生成新密钥：已有历史却丢了密钥，换新钥匙只会掩盖问题。
    public static func vault(account: String, allowCreate: Bool) throws -> Vault {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            return Vault(key: SymmetricKey(data: data))
        }
        guard status == errSecItemNotFound else { throw failure("读取钥匙串失败", status) }
        guard allowCreate else {
            throw StoreError(description: "钥匙串里找不到历史记录的密钥。历史文件没有改动，恢复钥匙串后即可重新打开。")
        }
        let key = SymmetricKey(size: .bits256)
        let added = SecItemAdd(query.merging([
            kSecValueData: key.withUnsafeBytes { Data($0) }, kSecAttrSynchronizable: false,
        ]) { $1 } as CFDictionary, nil)
        guard added == errSecSuccess else { throw failure("写入钥匙串失败", added) }
        return Vault(key: key)
    }

    private static func failure(_ message: String, _ status: OSStatus) -> StoreError {
        StoreError(description: "\(message)：\(SecCopyErrorMessageString(status, nil) as String? ?? "\(status)")")
    }
}
