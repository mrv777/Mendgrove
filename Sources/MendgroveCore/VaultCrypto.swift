import CommonCrypto
import CryptoKit
import Foundation

// Format v1 uses the same chunking for the app's compressed manifest and every original file.
// Object tokens are independent of user-visible identifiers and are never reused on replacement.
struct VaultObject: Equatable {
    static let chunkBytes = 1 << 20
    let token: UUID
    let size: Int

    init(size: Int, token: UUID = UUID()) {
        self.token = token
        self.size = size
    }

    var chunkCount: Int { max(1, (size + Self.chunkBytes - 1) / Self.chunkBytes) }

    func length(of part: Int) -> Int {
        min(Self.chunkBytes, size - part * Self.chunkBytes)
    }

    func context(vault: Data, part: Int) -> Data {
        var bytes = Data("Linden/v1/piece".utf8)
        bytes.append(vault)
        bytes.appendUUID(token)
        bytes.appendUInt64(size)
        bytes.appendUInt64(part)
        return bytes
    }
}

/// The only mapping between attachment IDs and database rows. An authenticated inventory makes
/// missing objects detectable, including the last piece of the last attachment.
struct VaultCatalog {
    static let maximumEntries = 100_000
    static let maximumBoxBytes = 24 + maximumEntries * 40 + VaultCipher.overhead
    var manifest: VaultObject
    var attachments: [UUID: VaultObject]

    init(manifest: VaultObject, attachments: [UUID: VaultObject] = [:]) {
        self.manifest = manifest
        self.attachments = attachments
    }

    func encode() -> Data {
        var result = Data(capacity: 24 + 40 * attachments.count)
        result.appendUUID(manifest.token)
        result.appendUInt64(manifest.size)
        for (id, object) in attachments {
            result.appendUUID(id)
            result.appendUUID(object.token)
            result.appendUInt64(object.size)
        }
        return result
    }

    init(decoding data: Data) throws {
        guard data.count >= 24, (data.count - 24).isMultiple(of: 40),
              (data.count - 24) / 40 <= Self.maximumEntries else { throw VaultError.corrupted }
        let (body, files) = try data.withUnsafeBytes { buffer -> (VaultObject, [UUID: VaultObject]) in
            func uuid(_ offset: Int) -> UUID {
                UUID(uuid: buffer.loadUnaligned(fromByteOffset: offset, as: uuid_t.self))
            }
            func object(_ offset: Int, maximum: Int) throws -> VaultObject {
                let count = UInt64(bigEndian: buffer.loadUnaligned(fromByteOffset: offset + 16, as: UInt64.self))
                guard count <= UInt64(maximum) else { throw VaultError.corrupted }
                return VaultObject(size: Int(count), token: uuid(offset))
            }
            let body = try object(0, maximum: VaultStore.maximumMetadataBytes)
            var tokens: Set<UUID> = [body.token]
            var files = [UUID: VaultObject](minimumCapacity: (buffer.count - 24) / 40)
            for offset in stride(from: 24, to: buffer.count, by: 40) {
                let file = try object(offset + 16, maximum: VaultStore.maximumAttachmentBytes)
                guard tokens.insert(file.token).inserted,
                      files.updateValue(file, forKey: uuid(offset)) == nil else { throw VaultError.corrupted }
            }
            return (body, files)
        }
        self.init(manifest: body, attachments: files)
    }
}

struct VaultCipher {
    static let overhead = 12 + 16 // The default CryptoKit GCM nonce and authentication tag.
    static let maximumSlotBytes = 1 + 16 + 16 + 32 + overhead
    private static let rounds: UInt32 = 600_000
    let vault: Data
    let key: SymmetricKey
    let slot: Data

    static func needsPassword(_ slot: Data) throws -> Bool {
        switch (slot.first, slot.count) {
        case (0, 1 + 16 + 32): return false
        case (1, maximumSlotBytes): return true
        default: throw VaultError.corrupted
        }
    }

    init(password: String, vault: Data? = nil) throws {
        let id = vault ?? Self.random16()
        let content = SymmetricKey(size: .bits256)
        var raw = content.withUnsafeBytes { Data($0) }
        defer { raw.resetBytes(in: 0..<raw.count) }
        self.vault = id
        self.key = content
        if password.isEmpty {
            // Deliberately unprotected. Anyone who can read this local file can read all records.
            self.slot = Data([0]) + id + raw
        } else {
            let salt = Self.random16()
            let wrapper = try Self.derive(password, salt: salt, creating: true)
            let prefix = Data([1]) + id + salt
            let context = Data("Linden/v1/key".utf8) + prefix
            self.slot = prefix + (try Self.seal(raw, key: wrapper, context: context))
        }
    }

    init(slot: Data, password: String) throws {
        let protected = try Self.needsPassword(slot)
        let id = Data(slot.dropFirst().prefix(16))
        self.vault = id
        self.slot = slot
        if !protected {
            guard password.isEmpty else { throw VaultError.cannotUnlock }
            self.key = SymmetricKey(data: slot.suffix(32))
            return
        }
        let salt = Data(slot.dropFirst(17).prefix(16))
        let wrapper = try Self.derive(password, salt: salt, creating: false)
        let context = Data("Linden/v1/key".utf8) + slot.prefix(33)
        var raw: Data
        do {
            raw = try Self.open(Data(slot.dropFirst(33)), key: wrapper, context: context)
        } catch {
            // An invalid password and a damaged key slot cannot be distinguished.
            throw VaultError.cannotUnlock
        }
        defer { raw.resetBytes(in: 0..<raw.count) }
        self.key = SymmetricKey(data: raw)
    }

    func sealCatalog(_ catalog: VaultCatalog) throws -> Data {
        try Self.seal(catalog.encode(), key: key, context: Data("Linden/v1/catalog".utf8) + slot)
    }

    func openCatalog(_ sealed: Data) throws -> VaultCatalog {
        let bytes = try Self.open(sealed, key: key, context: Data("Linden/v1/catalog".utf8) + slot)
        return try VaultCatalog(decoding: bytes)
    }

    func sealChunk(_ bytes: Data, object: VaultObject, part: Int) throws -> Data {
        try Self.seal(bytes, key: key, context: object.context(vault: vault, part: part))
    }

    func openChunk(_ sealed: Data, object: VaultObject, part: Int) throws -> Data {
        guard sealed.count == object.length(of: part) + Self.overhead else { throw VaultError.corrupted }
        return try Self.open(sealed, key: key, context: object.context(vault: vault, part: part))
    }

    private static func random16() -> Data {
        SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    }

    private static func derive(_ password: String, salt: Data, creating: Bool) throws -> SymmetricKey {
        let text = password.precomposedStringWithCanonicalMapping
        guard text.utf8.count <= VaultStore.maximumPasswordBytes,
              text.count >= VaultStore.minimumPasswordLength,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw creating ? VaultError.invalidPassword : VaultError.cannotUnlock
        }
        try Task.checkCancellation()
        var result = Data(count: 32)
        defer { result.resetBytes(in: 0..<result.count) }
        let status = result.withUnsafeMutableBytes { output in
            salt.withUnsafeBytes { saltBytes in
                text.withCString { utf8 in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), utf8, text.utf8.count,
                                        saltBytes.bindMemory(to: UInt8.self).baseAddress, saltBytes.count,
                                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), Self.rounds,
                                        output.bindMemory(to: UInt8.self).baseAddress, output.count)
                }
            }
        }
        guard status == kCCSuccess else { throw VaultError.storageFailure }
        try Task.checkCancellation()
        return SymmetricKey(data: result)
    }

    private static func seal(_ data: Data, key: SymmetricKey, context: Data) throws -> Data {
        // Never supply a nonce. CryptoKit generates a fresh random nonce for each box.
        guard let box = try AES.GCM.seal(data, using: key, authenticating: context).combined else {
            throw VaultError.storageFailure
        }
        return box
    }

    private static func open(_ data: Data, key: SymmetricKey, context: Data) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: data)
            return try AES.GCM.open(box, using: key, authenticating: context)
        } catch {
            throw VaultError.corrupted
        }
    }
}

extension Data {
    fileprivate mutating func appendUUID(_ value: UUID) {
        Swift.withUnsafeBytes(of: value.uuid) { append(contentsOf: $0) }
    }

    fileprivate mutating func appendUInt64(_ value: Int) {
        Swift.withUnsafeBytes(of: UInt64(value).bigEndian) { append(contentsOf: $0) }
    }

    init(vaultToken token: UUID) {
        self = Swift.withUnsafeBytes(of: token.uuid) { Data($0) }
    }

    func vaultToken() throws -> UUID {
        guard count == 16 else { throw VaultError.corrupted }
        return withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}
