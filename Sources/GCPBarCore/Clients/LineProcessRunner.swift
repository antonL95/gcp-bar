import Foundation

enum LineAction: Equatable, Sendable {
    case wait
    case send([String])
    case finish(Data)
}

protocol LineProcessRunning: Sendable {
    func run(_ url: URL, _ arguments: [String], first: String,
             receive: @escaping @Sendable (String) async throws -> LineAction) async throws -> Data
}

struct LineProcessRunner: LineProcessRunning {
    let timeout: TimeInterval

    init(timeout: TimeInterval = 10) {
        self.timeout = timeout
    }

    func run(_ url: URL, _ arguments: [String], first: String,
             receive: @escaping @Sendable (String) async throws -> LineAction) async throws -> Data {
        let session = LineSession()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await session.start(url, arguments, timeout: timeout, first: first, receive: receive)
        } onCancel: {
            Task { await session.abort(CancellationError()) }
        }
    }
}

private actor LineSession {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var completion: CheckedContinuation<Data, Error>?
    private var failure: Error?
    private var deadline: Task<Void, Never>?
    private var reader: Task<Void, Never>?
    private var exitCode: Int32?
    private var result: Data?
    private var eof = false

    func start(_ url: URL, _ arguments: [String], timeout: TimeInterval, first: String,
               receive: @escaping @Sendable (String) async throws -> LineAction) async throws -> Data {
        if let failure { throw failure }
        try Task.checkCancellation()
        process.executableURL = url
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.environment = FoundationProcessRunner.augmentedEnvironment()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] child in
            Task { await self?.exited(child.terminationStatus) }
        }
        let writer = input.fileHandleForWriting.fileDescriptor
        let source = output.fileHandleForReading.fileDescriptor
        guard fcntl(writer, F_SETNOSIGPIPE, 1) != -1,
              fcntl(writer, F_SETFL, O_NONBLOCK) != -1,
              fcntl(source, F_SETFL, O_NONBLOCK) != -1 else { throw UsageFailure.commandFailed }
        try process.run()
        return try await withCheckedThrowingContinuation { continuation in
            completion = continuation
            deadline = Task {
                do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                abort(ProcessRunnerError.timedOut(seconds: timeout))
            }
            reader = Task {
                do {
                    try await send(first)
                    try await drain(receive)
                    guard result != nil else { throw UsageFailure.invalidOutput }
                    eof = true
                    completeIfReady()
                } catch {
                    abort(error)
                }
            }
        }
    }

    private func send(_ line: String) async throws {
        guard !line.contains("\n"), !line.contains("\r") else { throw UsageFailure.invalidOutput }
        let bytes = Array((line + "\n").utf8)
        var offset = 0
        while offset < bytes.count {
            try Task.checkCancellation()
            let count = bytes.withUnsafeBytes {
                write(input.fileHandleForWriting.fileDescriptor, $0.baseAddress!.advanced(by: offset), bytes.count - offset)
            }
            if count > 0 {
                offset += count
            } else if errno == EAGAIN || errno == EINTR {
                try await Task.sleep(for: .milliseconds(5))
            } else {
                throw UsageFailure.commandFailed
            }
        }
    }

    private func drain(_ receive: @Sendable (String) async throws -> LineAction) async throws {
        var buffer = [UInt8](repeating: 0, count: 16384)
        var frame = Data()
        while true {
            await Task.yield()
            try Task.checkCancellation()
            let count = read(output.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
            if count == 0 {
                guard frame.isEmpty else { throw UsageFailure.invalidOutput }
                return
            }
            if count < 0 {
                guard errno == EAGAIN || errno == EINTR else { throw UsageFailure.commandFailed }
                try await Task.sleep(for: .milliseconds(10))
                continue
            }
            for byte in buffer.prefix(count) {
                if byte != 10 {
                    guard frame.count < 1_048_576 else { throw UsageFailure.invalidOutput }
                    frame.append(byte)
                    continue
                }
                if frame.last == 13 { frame.removeLast() }
                guard let line = String(data: frame, encoding: .utf8) else { throw UsageFailure.invalidOutput }
                frame.removeAll(keepingCapacity: true)
                guard result == nil else { continue }
                let action = try await receive(line)
                try Task.checkCancellation()
                switch action {
                case .wait: break
                case .send(let lines):
                    for message in lines { try await send(message) }
                case .finish(let data):
                    result = data
                    try input.fileHandleForWriting.close()
                }
            }
        }
    }

    func abort(_ error: Error) {
        guard failure == nil else { return }
        failure = error
        reader?.cancel()
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        if process.isRunning {
            process.terminate()
            Task {
                try? await Task.sleep(for: .milliseconds(250))
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        completeIfReady()
    }

    private func exited(_ status: Int32) {
        exitCode = status
        if status != 0 { abort(UsageFailure.commandFailed) }
        completeIfReady()
    }

    private func completeIfReady() {
        guard exitCode != nil, let completion, failure != nil || eof else { return }
        self.completion = nil
        deadline?.cancel()
        reader?.cancel()
        process.terminationHandler = nil
        try? output.fileHandleForReading.close()
        if let failure {
            completion.resume(throwing: failure)
        } else if let result {
            completion.resume(returning: result)
        }
    }
}
