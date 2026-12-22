import Foundation
import Security

/// Only the containing app has access to this device's private key. This
/// service never receives or opens the SQLCipher store or its credentials.
actor SharedPaymentInbox {
    static let shared = SharedPaymentInbox()
    private typealias Problem = SharedPayment.Problem

    func open(bookCreated: Date) throws -> [SharedPayment] {
        let drop = try PaymentDrop.shared()
        let key = try privateKey(bookCreated: bookCreated)
        return try Self.prepare(drop, key: key, now: Date())
    }

    static func prepare(_ drop: PaymentDrop, key: SecKey, now: Date) throws -> [SharedPayment] {
        guard let publicKey = SecKeyCopyPublicKey(key),
              let external = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?,
              SecKeyIsAlgorithmSupported(key, .decrypt, PaymentDrop.algorithm) else { throw Problem.unavailable }
        var folder = drop.directory
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete]
        )
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return try drop.coordinated {
            try Task.checkCancellation()
            let manager = FileManager.default
            if manager.fileExists(atPath: drop.recipient.path) {
                let current = try PaymentDrop.read(drop.recipient)
                if current != external {
                    // The book or local key changed. No previous envelope
                    // can be opened with the new recipient's private key.
                    for url in try drop.files() { try manager.removeItem(at: url) }
                }
            }
            try external.write(to: drop.recipient, options: [.atomic, .completeFileProtection])
            var items: [SharedPayment] = []
            for url in try drop.files() {
                let data = try PaymentDrop.read(url)
                guard data.count <= 4096, let payload = SecKeyCreateDecryptedData(
                    key, PaymentDrop.algorithm, data as CFData, nil
                ) else { throw Problem.unavailable }
                let item = try JSONDecoder().decode(SharedPayment.self, from: payload as Data)
                guard url.lastPathComponent == drop.file(item.id).lastPathComponent else { throw Problem.unavailable }
                if now.timeIntervalSince(item.created) >= 86_400 {
                    try manager.removeItem(at: url)
                } else if item.canReview(at: now) {
                    items.append(item)
                }
            }
            return items.sorted { $0.created > $1.created }
        }
    }

    func remove(_ id: UUID) throws {
        let drop = try PaymentDrop.shared()
        try drop.coordinated {
            let url = drop.file(id)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    func erase() throws {
        try Self.deleteKey()
        // Unsigned simulators have no App Group container.
        guard let drop = try? PaymentDrop.shared(),
              FileManager.default.fileExists(atPath: drop.directory.path) else { return }
        try drop.coordinated {
            if FileManager.default.fileExists(atPath: drop.recipient.path) {
                try FileManager.default.removeItem(at: drop.recipient)
            }
            for url in try drop.files() { try FileManager.default.removeItem(at: url) }
        }
    }

    private static var tag: Data { Data("com.laiwenkang.MoneyUp.payment-inbox.v1".utf8) }
    private static var query: [CFString: Any] {
        [kSecClass: kSecClassKey, kSecAttrKeyClass: kSecAttrKeyClassPrivate,
         kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrApplicationTag: tag]
    }

    private static func deleteKey() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw Problem.unavailable }
    }

    private func privateKey(bookCreated: Date) throws -> SecKey {
        let label = "MoneyUp.payment-inbox." + String(bookCreated.timeIntervalSince1970.rounded())
        var query = Self.query
        query[kSecAttrLabel] = label
        query[kSecReturnRef] = true
        query[kSecMatchLimit] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let keys = result as? [SecKey], keys.count == 1, let key = keys.first {
            return key
        }
        guard status == errSecItemNotFound else { throw Problem.unavailable }
        try Task.checkCancellation()
        try Self.deleteKey()
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256,
            kSecPrivateKeyAttrs: [
                kSecAttrIsPermanent: true, kSecAttrApplicationTag: Self.tag, kSecAttrLabel: label,
                kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            ] as [CFString: Any]
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil) else { throw Problem.unavailable }
        return key
    }
}
