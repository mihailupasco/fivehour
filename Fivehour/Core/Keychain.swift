import Foundation

/// Generic-password items in the login Keychain. The app's only way in is `/usr/bin/security`
/// (docs/adr/0002): it is on Claude Code's item's access list, and items it writes stay readable
/// by Claude Code without a permission prompt.
protocol Keychain: Sendable {
    /// nil when the item doesn't exist.
    func read(service: String, account: String) throws -> Data?
    func write(service: String, account: String, data: Data) throws
    func delete(service: String, account: String) throws
}

enum KeychainError: Error, Equatable {
    case failed(String, Int32)
    case timedOut(String)
}

/// The account attribute Claude Code uses for its item: the login name.
let keychainUser: String = ProcessInfo.processInfo.environment["USER"].flatMap { $0.isEmpty ? nil : $0 } ?? NSUserName()

struct SecurityToolKeychain: Keychain {
    private static let tool = URL(fileURLWithPath: "/usr/bin/security")
    /// `security -i` reads its commands with a 4096-byte buffer; longer lines are cut.
    private static let stdinLineLimit = 4096 - 64

    func read(service: String, account: String) throws -> Data? {
        let (status, out) = try Self.run(["find-generic-password", "-a", account, "-s", service, "-w"], what: "read")
        if status == 44 { return nil }   // errSecItemNotFound
        guard status == 0 else { throw KeychainError.failed("read \(service)", status) }
        var data = out
        if data.last == 0x0A { data.removeLast() }
        // `-w` prints a value that isn't plain text as hex.
        if (try? JSONSerialization.jsonObject(with: data)) == nil, let decoded = Self.fromHex(data) { return decoded }
        return data
    }

    func write(service: String, account: String, data: Data) throws {
        let hex = data.map { String(format: "%02x", $0) }.joined()
        let line = "add-generic-password -U -a \(Self.quote(account)) -s \(Self.quote(service)) -X \(hex)\n"
        let status: Int32
        if line.utf8.count <= Self.stdinLineLimit {
            // On stdin, so the secret never shows in the process list.
            status = try Self.run(["-i"], stdin: Data(line.utf8), what: "write").0
        } else {
            // Too long for stdin: on the command line, as Claude Code itself does.
            status = try Self.run(["add-generic-password", "-U", "-a", account, "-s", service, "-X", hex], what: "write").0
        }
        guard status == 0 else { throw KeychainError.failed("write \(service)", status) }
    }

    func delete(service: String, account: String) throws {
        let status = try Self.run(["delete-generic-password", "-a", account, "-s", service], what: "delete").0
        guard status == 0 || status == 44 else { throw KeychainError.failed("delete \(service)", status) }
    }

    private static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func fromHex(_ data: Data) -> Data? {
        guard data.count % 2 == 0, !data.isEmpty, let s = String(data: data, encoding: .ascii) else { return nil }
        var out = Data(capacity: data.count / 2)
        var index = s.startIndex
        while index < s.endIndex {
            let next = s.index(index, offsetBy: 2)
            guard let byte = UInt8(s[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        return out
    }

    /// Runs `security` and waits, at most 5 s. Blocks the calling thread: never call on the main thread.
    private static func run(_ args: [String], stdin: Data? = nil, what: String) throws -> (Int32, Data) {
        let process = Process()
        process.executableURL = tool
        process.arguments = args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        let input = stdin.map { _ in Pipe() }
        process.standardInput = input ?? FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        if let input, let stdin {
            input.fileHandleForWriting.write(stdin)
            try? input.fileHandleForWriting.close()
        }
        // Read alongside, so a full pipe can't stall the tool and a hung tool can't stall us.
        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box()
        let reading = DispatchGroup()
        reading.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            box.data = out.fileHandleForReading.readDataToEndOfFile()
            reading.leave()
        }
        if done.wait(timeout: .now() + 5) == .timedOut {
            process.terminate()
            throw KeychainError.timedOut(what)
        }
        reading.wait()
        return (process.terminationStatus, box.data)
    }
}

/// An in-memory Keychain for tests and previews.
final class MemoryKeychain: Keychain, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    var failWrites: Set<String> = []   // services whose writes fail

    init() {}

    func read(service: String, account: String) throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        return items["\(service)|\(account)"]
    }

    func write(service: String, account: String, data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        if failWrites.contains(service) { throw KeychainError.failed("write \(service)", 1) }
        items["\(service)|\(account)"] = data
    }

    func delete(service: String, account: String) throws {
        lock.lock(); defer { lock.unlock() }
        items["\(service)|\(account)"] = nil
    }
}
