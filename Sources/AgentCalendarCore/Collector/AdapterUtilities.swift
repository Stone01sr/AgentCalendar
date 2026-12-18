import CryptoKit
import Foundation

public struct ProcessOutput: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
}

public enum AdapterProcessError: Error, LocalizedError {
    case executableNotFound(String)
    case timedOut(String, Double)
    case launchFailed(String, String)

    public var errorDescription: String? {
        switch self {
        case .executableNotFound(let name):
            return "未找到可执行文件: \(name)"
        case .timedOut(let name, let secs):
            return "命令执行超时 (\(Int(secs))s): \(name)"
        case .launchFailed(let name, let msg):
            return "命令启动失败 (\(name)): \(msg)"
        }
    }
}

public enum AdapterUtilities {
    /// Returns the first 8 lowercase hex characters of SHA-256(input).
    /// Used to derive stable, non-PII `account_id` values across machines.
    public static func shortHash(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    public static func capitalizePlan(_ raw: String?) -> String {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return "Standard"
        }
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst().lowercased()
    }

    public static func findExecutable(
        named name: String,
        envOverrideKey: String? = nil,
        extraCandidates: [String] = []
    ) -> String? {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment

        if let envOverrideKey,
           let override = env[envOverrideKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty,
           fm.isExecutableFile(atPath: override) {
            return override
        }

        let home = fm.homeDirectoryForCurrentUser.path
        var candidates = extraCandidates
        candidates.append(contentsOf: [
            "\(home)/.local/bin/\(name)",
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)",
            "/bin/\(name)"
        ])

        if let pathEnv = env["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append("\(dir)/\(name)")
            }
        }

        for candidate in candidates {
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    public static func runProcess(
        executablePath: String,
        arguments: [String],
        extraPATH: [String] = [],
        timeoutSeconds: Double = 15
    ) async throws -> ProcessOutput {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: executablePath) else {
            throw AdapterProcessError.executableNotFound(executablePath)
        }

        let home = fm.homeDirectoryForCurrentUser.path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        let defaultPaths = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        let existingPath = env["PATH"]?.split(separator: ":").map(String.init) ?? []
        var merged: [String] = []
        for item in extraPATH + defaultPaths + existingPath where !item.isEmpty && !merged.contains(item) {
            merged.append(item)
        }
        env["PATH"] = merged.joined(separator: ":")
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw AdapterProcessError.launchFailed(executablePath, error.localizedDescription)
        }

        return try await withCheckedThrowingContinuation { continuation in
            let state = ProcessResumeState()

            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler {
                if state.markFinished() {
                    if process.isRunning {
                        process.terminate()
                    }
                    continuation.resume(throwing: AdapterProcessError.timedOut(executablePath, timeoutSeconds))
                }
            }
            timer.resume()

            DispatchQueue.global(qos: .utility).async {
                process.waitUntilExit()
                timer.cancel()

                let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let stdoutStr = String(decoding: outData, as: UTF8.self)
                let stderrStr = String(decoding: errData, as: UTF8.self)

                if state.markFinished() {
                    continuation.resume(returning: ProcessOutput(
                        exitCode: process.terminationStatus,
                        stdout: stdoutStr,
                        stderr: stderrStr
                    ))
                }
            }
        }
    }
}

private final class ProcessResumeState: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false

    func markFinished() -> Bool {
        lock.withLock {
            if finished { return false }
            finished = true
            return true
        }
    }
}
