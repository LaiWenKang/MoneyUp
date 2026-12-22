import Foundation
import Security

/// Only the containing app has access to this device's private key. This
/// service never receives or opens the SQLCipher store or its credentials.
actor SharedPaymentInbox {
    static let shared = SharedPaymentInbox()
    private let tag: Data
    private let location: @Sendable () throws -> PaymentDrop

    private init() {
        tag = Data("com.laiwenkang.MoneyUp.payment-inbox.v1".utf8)
        location = { try PaymentDrop.shared() }
    }

    #if DEBUG
    init(testDirectory: URL) {
        tag = Data(("MoneyUp.test.inbox." + UUID().uuidString).utf8)
        location = { PaymentDrop(directory: testDirectory) }
    }
    #endif

    private typealias Problem = SharedPayment.Problem

    func open(bookCreated: Date) throws -> [SharedPayment] {
        let drop = try location()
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
                // Isolate a damaged file so the other country's drafts are
                // still available. A transient file access error is retryable.
                let data: Data
                do { data = try PaymentDrop.read(url) }
                catch Problem.tooLarge {
                    try manager.removeItem(at: url)
                    continue
                }
                guard let payload = SecKeyCreateDecryptedData(key, PaymentDrop.algorithm, data as CFData, nil),
                      let item = try? JSONDecoder().decode(SharedPayment.self, from: payload as Data),
                      url.lastPathComponent == drop.file(item.id).lastPathComponent else {
                    try manager.removeItem(at: url)
                    continue
                }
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
        let drop = try location()
        try drop.coordinated {
            let url = drop.file(id)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    func erase() throws {
        try deleteKey()
        // Unsigned simulators have no App Group container.
        guard let drop = try? location(),
              FileManager.default.fileExists(atPath: drop.directory.path) else { return }
        try drop.coordinated {
            if FileManager.default.fileExists(atPath: drop.recipient.path) {
                try FileManager.default.removeItem(at: drop.recipient)
            }
            for url in try drop.files() { try FileManager.default.removeItem(at: url) }
        }
    }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassKey, kSecAttrKeyClass: kSecAttrKeyClassPrivate,
         kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrApplicationTag: tag]
    }

    private func deleteKey() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw Problem.unavailable }
    }

    private func privateKey(bookCreated: Date) throws -> SecKey {
        let label = "MoneyUp.payment-inbox." + String(bookCreated.timeIntervalSince1970.rounded())
        var query = self.query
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
        try deleteKey()
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256,
            kSecPrivateKeyAttrs: [
                kSecAttrIsPermanent: true, kSecAttrApplicationTag: tag, kSecAttrLabel: label,
                kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            ] as [CFString: Any]
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil) else { throw Problem.unavailable }
        return key
    }
}
