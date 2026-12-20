import Foundation
import Darwin

struct ProcessOutput {
    let status: Int32
    let stdout: String
    let stderr: String
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
    var string: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

private final class PIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t = 0
    private var finished = false
    func set(_ p: pid_t) { lock.lock(); pid = p; lock.unlock() }
    func finish() { lock.lock(); finished = true; lock.unlock() }
    func terminate() { lock.lock(); if pid > 0 && !finished { kill(pid, SIGTERM) }; lock.unlock() }
}

private func drain(_ fd: Int32, into buffer: LockedData) {
    var chunk = [UInt8](repeating: 0, count: 65_536)
    while true {
        let n = read(fd, &chunk, chunk.count)
        if n > 0 { buffer.append(Data(chunk[0..<n])) }
        else if n < 0 && errno == EINTR { continue }
        else { break }
    }
}

/// Runs an executable to completion using posix_spawn (Foundation's `Process` does not exist on iOS).
/// Cancelling the surrounding Task sends SIGTERM to the child.
///
/// On iOS this only works when the app is allowed to spawn processes, i.e. it is installed on a
/// jailbroken device (or via TrollStore) with the entitlements in iOS/BeerWrench.entitlements.
func runProcess(_ executable: URL, arguments: [String]) async throws -> ProcessOutput {
    var outFds: [Int32] = [-1, -1]
    var errFds: [Int32] = [-1, -1]
    guard pipe(&outFds) == 0, pipe(&errFds) == 0 else {
        throw IPAToolError.commandFailed("Could not create pipes (errno \(errno)).")
    }
    for fd in outFds + errFds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }

    var actions: posix_spawn_file_actions_t? = nil
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_adddup2(&actions, outFds[1], STDOUT_FILENO)
    posix_spawn_file_actions_adddup2(&actions, errFds[1], STDERR_FILENO)
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)

    let argv: [UnsafeMutablePointer<CChar>?] = ([executable.path] + arguments).map { strdup($0) } + [nil]
    let envp: [UnsafeMutablePointer<CChar>?] = ProcessInfo.processInfo.environment
        .map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
        argv.forEach { free($0) }
        envp.forEach { free($0) }
    }

    var pid: pid_t = 0
    let rc = posix_spawn(&pid, executable.path, &actions, nil, argv, envp)
    close(outFds[1]); close(errFds[1])
    guard rc == 0 else {
        close(outFds[0]); close(errFds[0])
        throw IPAToolError.commandFailed(
            "Could not launch ipatool: \(String(cString: strerror(rc))). On iOS the app needs to be installed with spawn/no-sandbox entitlements (jailbreak or TrollStore).")
    }

    let childPID = pid
    let box = PIDBox()
    box.set(childPID)
    let readOut = outFds[0], readErr = errFds[0]

    return await withTaskCancellationHandler {
        await withCheckedContinuation { (cont: CheckedContinuation<ProcessOutput, Never>) in
            DispatchQueue.global().async {
                let outBuf = LockedData(), errBuf = LockedData()
                let group = DispatchGroup()
                for (fd, buf) in [(readOut, outBuf), (readErr, errBuf)] {
                    group.enter()
                    DispatchQueue.global().async {
                        drain(fd, into: buf)
                        close(fd)
                        group.leave()
                    }
                }
                var status: Int32 = 0
                while waitpid(childPID, &status, 0) < 0 && errno == EINTR {}
                box.finish()
                group.wait()
                let sig = status & 0x7f
                let code: Int32 = sig == 0 ? (status >> 8) & 0xff : 128 + sig
                cont.resume(returning: ProcessOutput(status: code, stdout: outBuf.string, stderr: errBuf.string))
            }
        }
    } onCancel: {
        box.terminate()
    }
}

/// Limits how many ipatool processes run at once (Apple rate-limits aggressively).
actor Limiter {
    private let maxConcurrent: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(_ maxConcurrent: Int) { self.maxConcurrent = maxConcurrent }

    func acquire() async {
        if running < maxConcurrent { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() }
    }
}
