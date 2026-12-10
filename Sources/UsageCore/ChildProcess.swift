import Darwin
import Foundation

final class ChildProcess {
    enum Read { case bytes(Data), idle, ended }
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var inputClosed = false

    init(executable: String, arguments: [String], environment: [String: String], directory: URL) throws {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
    }

    deinit { stop() }

    func send(_ text: String) throws {
        try input.fileHandleForWriting.write(contentsOf: Data(text.utf8))
    }

    func closeInput() {
        guard !inputClosed else { return }
        inputClosed = true
        try? input.fileHandleForWriting.close()
    }

    func read(milliseconds: Int32 = 250) throws -> Read {
        let fd = output.fileHandleForReading.fileDescriptor
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let available = poll(&descriptor, 1, milliseconds)
        if available == 0 || (available == -1 && errno == EINTR) { return .idle }
        guard available > 0 else { throw TrackerError.requestFailed("Could not read the CLI output.") }
        var buffer = [UInt8](repeating: 0, count: 8192)
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count == 0 { return .ended }
        if count == -1 && errno == EINTR { return .idle }
        guard count > 0 else { throw TrackerError.requestFailed("Could not read the CLI output.") }
        return .bytes(Data(buffer.prefix(count)))
    }

    func collect(timeout: TimeInterval) throws -> Data {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var result = Data()
        while ProcessInfo.processInfo.systemUptime < deadline {
            switch try read() {
            case .ended: return result
            case .idle: continue
            case .bytes(let data):
                result.append(data)
                guard result.count < 2_000_000 else { throw TrackerError.requestFailed("The CLI response was too large.") }
            }
        }
        throw TrackerError.timedOut("The CLI did not respond in time.")
    }

    private func stop() {
        closeInput()
        guard process.isRunning else { return }
        process.terminate()
        for _ in 0..<10 where process.isRunning { usleep(20_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
    }
}

final class CodexRPC {
    private let process: ChildProcess
    private var buffer = Data()
    private var sequence = 0

    init(executable: String, environment: [String: String], directory: URL) throws {
        process = try ChildProcess(executable: executable, arguments: ["app-server"],
                                   environment: environment, directory: directory)
        _ = try request("initialize", parameters: ["clientInfo": ["name": "ai_usage_tracker", "version": "1.0"]])
        try send(["method": "initialized"])
    }

    func request(_ method: String, parameters: [String: Any]? = nil) throws -> [String: Any] {
        sequence += 1
        var message: [String: Any] = ["method": method, "id": sequence]
        if let parameters { message["params"] = parameters }
        try send(message)
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        while ProcessInfo.processInfo.systemUptime < deadline {
            while let newline = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<newline])
                buffer.removeSubrange(...newline)
                guard let response = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      response["id"] as? Int == sequence else { continue }
                if let result = response["result"] as? [String: Any] { return result }
                let error = response["error"] as? [String: Any]
                let details = error?["message"] as? String ?? ""
                if details.contains("401") || details.localizedCaseInsensitiveContains("not logged") {
                    throw TrackerError.signInRequired(.chatGPT)
                }
                throw TrackerError.requestFailed("Codex could not read this account’s usage. Refresh again or check the sign-in.")
            }
            switch try process.read() {
            case .ended: throw TrackerError.requestFailed("Codex closed before returning the requested usage.")
            case .idle: continue
            case .bytes(let data):
                buffer.append(data)
                guard buffer.count < 2_000_000 else { throw TrackerError.requestFailed("The Codex response was too large.") }
            }
        }
        throw TrackerError.timedOut("Codex did not return usage in time.")
    }

    private func send(_ message: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes])
        try process.send(String(decoding: data, as: UTF8.self) + "\n")
    }
}
