import CommonCrypto
import CryptoKit
import Foundation

/// Version 1 is a magic header, a 16-byte random salt, then the CryptoKit
/// combined AES-GCM representation. The header and salt are authenticated.
/// No password, API key, plaintext label or configuration XML is written.
enum RecoveryCopy {
    static let magic = Data("HarborBackup1\n".utf8)
    static let rounds: UInt32 = 600_000
    static let saltSize = 16

    private static func key(_ passphrase: String, salt: Data) throws -> SymmetricKey {
        var input = Array(passphrase.utf8)
        defer { input.resetBytes(in: input.indices) }
        guard !input.isEmpty, input.count < 4096, salt.count == saltSize else {
            throw Problem("Check the backup password.")
        }
        var output = [UInt8](repeating: 0, count: 32)
        defer { output.resetBytes(in: output.indices) }
        let result = input.withUnsafeBytes { password in
            salt.withUnsafeBytes { bytes in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2), password.bindMemory(to: Int8.self).baseAddress, password.count,
                    bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, &output, 32)
            }
        }
        guard result == kCCSuccess else { throw Problem("Could not protect the recovery copy.") }
        return SymmetricKey(data: output)
    }

    static func seal(_ xml: Data, password: String) throws -> Data {
        guard password.clean.count >= 12 else {
            throw Problem("Choose at least 12 characters for your recovery password.")
        }
        guard !xml.isEmpty, xml.count <= RuleSnapshot.limit else { throw Problem("Invalid backup size.") }
        var salt = Data(count: saltSize)
        let status = salt.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, saltSize, bytes.baseAddress!)
        }
        guard status == errSecSuccess else { throw Problem("Secure randomness unavailable.") }
        let header = magic + salt
        let key = try key(password, salt: salt)
        guard let encrypted = try AES.GCM.seal(xml, using: key, authenticating: header).combined else {
            throw Problem("Could not encrypt the recovery copy.")
        }
        return header + encrypted
    }
    static func open(_ data: Data, password: String) throws -> Data {
        let offset = magic.count + saltSize
        guard data.starts(with: magic), data.count > offset + 28, data.count <= RuleSnapshot.limit + offset + 28 else {
            throw Problem("Choose a mSense recovery file.")
        }
        let header = data.prefix(offset)
        let key = try key(password, salt: Data(header.suffix(saltSize)))
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(offset))
            return try AES.GCM.open(box, using: key, authenticating: header)
        } catch { throw Problem("Incorrect password or damaged recovery copy.") }
    }
    static func save(_ data: Data, to url: URL, password: String) throws {
        let encrypted = try seal(data, password: password)
        try encrypted.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let readback = try Data(contentsOf: url)
        guard try open(readback, password: password) == data else {
            throw Problem("The saved recovery file failed verification.")
        }
    }
    static func recover(from url: URL, password: String) throws -> Data {
        guard let count = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, count < RuleSnapshot.limit + 1000
        else {
            throw Problem("Invalid recovery file size.")
        }
        let xml = try open(Data(contentsOf: url), password: password)
        _ = try RuleSnapshot.parse(xml)
        return xml
    }
}

extension RecoveryCopy {
    /// Only after an explicit plaintext-export confirmation. No overwrite or
    /// plaintext temporary files. Set 0600 when the file is created.
    static func export(from url: URL, to target: URL, password: String) throws {
        let xml = try recover(from: url, password: password)
        let fd = target.withUnsafeFileSystemRepresentation { name -> Int32 in
            guard let name else { return -1 }
            return Darwin.open(name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        }
        guard fd >= 0 else { throw Problem("Choose a new, writable file. Existing files won’t be replaced.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: xml)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: target)
            throw Problem("Couldn’t finish exporting the configuration. Check the destination.")
        }
    }
}
