import Foundation

public struct BrewCommandResult: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var succeeded: Bool { exitCode == 0 }
}

public protocol BrewCommandExecuting: Sendable {
    var brewPath: String? { get }
    func run(arguments: [String], onOutput: (@Sendable (String) -> Void)?) async throws -> BrewCommandResult
}

public enum BrewExecutionError: LocalizedError, Sendable {
    case brewNotFound
    case commandFailed(arguments: [String], exitCode: Int32, stderr: String)

    public var errorDescription: String? {
        switch self {
        case .brewNotFound:
            return "Homebrew binary not found in /opt/homebrew/bin or /usr/local/bin."
        case let .commandFailed(arguments, exitCode, stderr):
            let cmd = (["brew"] + arguments).joined(separator: " ")
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "'\(cmd)' failed with exit code \(exitCode)."
            }
            let firstLine = trimmed.components(separatedBy: .newlines).last ?? trimmed
            return "'\(cmd)' failed (\(exitCode)): \(firstLine)"
        }
    }
}

private final class LockedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var pendingLine = Data()

    func append(_ chunk: Data, emitLine: ((String) -> Void)?) {
        lock.lock()
        data.append(chunk)
        var linesToEmit: [String] = []
        if emitLine != nil {
            pendingLine.append(chunk)
            while let newlineRange = pendingLine.range(of: Data([0x0A])) {
                let lineData = pendingLine.subdata(in: 0..<newlineRange.lowerBound)
                pendingLine.removeSubrange(0...newlineRange.lowerBound)
                if let str = String(data: lineData, encoding: .utf8) {
                    linesToEmit.append(str)
                }
            }
        }
        lock.unlock()

        for line in linesToEmit {
            emitLine?(line)
        }
    }

    func flushRemaining(emitLine: ((String) -> Void)?) -> String {
        lock.lock()
        let remaining = pendingLine
        pendingLine.removeAll()
        let full = String(data: data, encoding: .utf8) ?? ""
        lock.unlock()

        if !remaining.isEmpty, let tail = String(data: remaining, encoding: .utf8) {
            let trimmed = tail.trimmingCharacters(in: .newlines)
            if !trimmed.isEmpty {
                emitLine?(trimmed)
            }
        }
        return full
    }
}

public final class SystemBrewExecutor: BrewCommandExecuting, @unchecked Sendable {
    private let customBrewPath: String?

    public init(brewPath: String? = nil) {
        self.customBrewPath = brewPath
    }

    public var brewPath: String? {
        customBrewPath ?? BrewCommandBuilder.detectBrewPath()
    }

    public func run(
        arguments: [String],
        onOutput: (@Sendable (String) -> Void)? = nil
    ) async throws -> BrewCommandResult {
        guard let executable = brewPath else {
            throw BrewExecutionError.brewNotFound
        }

        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments

            var env = ProcessInfo.processInfo.environment
            let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/local/sbin:\(existingPath)"
            env["HOMEBREW_NO_ENV_HINTS"] = "1"
            env["HOMEBREW_COLOR"] = "0"
            if arguments.first != "update" {
                env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
            }
            process.environment = env

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let stdoutBuffer = LockedDataBuffer()
            let stderrBuffer = LockedDataBuffer()

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    stdoutBuffer.append(chunk, emitLine: onOutput)
                }
            }

            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    stderrBuffer.append(chunk, emitLine: onOutput)
                }
            }

            process.terminationHandler = { proc in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                let trailingOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                if !trailingOut.isEmpty {
                    stdoutBuffer.append(trailingOut, emitLine: onOutput)
                }
                let trailingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                if !trailingErr.isEmpty {
                    stderrBuffer.append(trailingErr, emitLine: onOutput)
                }

                let stdout = stdoutBuffer.flushRemaining(emitLine: onOutput)
                let stderr = stderrBuffer.flushRemaining(emitLine: onOutput)
                continuation.resume(
                    returning: BrewCommandResult(
                        exitCode: proc.terminationStatus,
                        stdout: stdout,
                        stderr: stderr
                    )
                )
            }

            do {
                try process.run()
            } catch {
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }
}
