import Foundation
import Security

/// One-way handoff. The share process receives only a public key. File
/// coordination serializes capacity checks with concurrent shares and resets.
struct PaymentDrop: Sendable {
    typealias Problem = SharedPayment.Problem
    static let capacity = 12
    static var algorithm: SecKeyAlgorithm { .eciesEncryptionCofactorVariableIVX963SHA256AESGCM }
    let directory: URL

    static func shared() throws -> Self {
        guard let group = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.laiwenkang.MoneyUp"
        ) else { throw Problem.unavailable }
        return Self(directory: group.appendingPathComponent("SharedPaymentInbox-v1", isDirectory: true))
    }

    var recipient: URL { directory.appendingPathComponent("recipient") }

    func file(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("payment")
    }

    static func read(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw Problem.unavailable }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var buffer = Data()
        while buffer.count <= 4096 {
            guard let part = try file.read(upToCount: 4097 - buffer.count), !part.isEmpty else { return buffer }
            buffer.append(part)
        }
        throw Problem.tooLarge
    }

    func files() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "payment" }
    }

    func coordinated<T>(_ operation: () throws -> T) throws -> T {
        guard FileManager.default.fileExists(atPath: directory.path) else { throw Problem.setup }
        var failure: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(writingItemAt: directory, options: .forMerging, error: &failure) { _ in
            result = Result { try operation() }
        }
        guard failure == nil, let result else { throw Problem.unavailable }
        return try result.get()
    }

    func submit(_ payment: SharedPayment) throws {
        try coordinated {
            guard let data = try? Self.read(recipient), data.count == 65 else { throw Problem.setup }
            let options: [CFString: Any] = [
                kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPublic,
                kSecAttrKeySizeInBits: 256
            ]
            guard let key = SecKeyCreateWithData(data as CFData, options as CFDictionary, nil),
                  SecKeyIsAlgorithmSupported(key, .encrypt, Self.algorithm) else { throw Problem.unavailable }
            let url = file(payment.id)
            guard !FileManager.default.fileExists(atPath: url.path) else { return }
            guard try files().count < Self.capacity else { throw Problem.full }
            let payload = try JSONEncoder().encode(payment)
            guard payload.count <= 2048, let sealed = SecKeyCreateEncryptedData(
                key, Self.algorithm, payload as CFData, nil
            ) else { throw Problem.unavailable }
            try (sealed as Data).write(to: url, options: [.atomic, .completeFileProtection])
        }
    }
}
