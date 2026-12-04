//
//  LinuxNodeKitTests
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

@testable import LinuxNodeKit
import ContainerizationError
import Foundation
import MachineKit
import Testing

// MARK: - LinuxGuestExecutionTests

private final class LinuxGuestExecutionTests {

	/// 自行結束：結束碼原樣回、不走終止流程，收尾照跑。
	@Test
	private func `natural exit returns exit code`() async {
		let process: FakeExecProcess = .init()
		let execution: LinuxGuestExecution = process.makeExecution()
		process.finish(7)
		#expect(await execution.wait(timeout: nil) == .exited(7))
		#expect(process.terminateCount == 0)
		#expect(process.cleanupCount == 1)
	}

	/// 等待擲錯＝執行通道失敗，帶容器錯誤的訊息。
	@Test
	private func `wait failure maps to transport failure`() async {
		let process: FakeExecProcess = .init()
		let execution: LinuxGuestExecution = process.makeExecution()
		process.fail(ContainerizationError(.interrupted, message: "vsock closed"))
		#expect(await execution.wait(timeout: nil) == .transportFailure("vsock closed"))
	}

	/// 逾時：走終止流程，終局標逾時。
	@Test
	private func `timeout runs termination and reports timed out`() async {
		let process: FakeExecProcess = .init()
		let execution: LinuxGuestExecution = process.makeExecution()
		#expect(await execution.wait(timeout: .milliseconds(50)) == .timedOut)
		#expect(process.terminateCount == 1)
	}

	/// 取消與逾時同一條終止流程，終局標取消；重複取消不再跑第二趟。
	@Test
	private func `cancel runs termination once and reports cancelled`() async {
		let process: FakeExecProcess = .init()
		let execution: LinuxGuestExecution = process.makeExecution()
		await execution.cancel()
		await execution.cancel()
		#expect(await execution.wait(timeout: nil) == .cancelled)
		#expect(process.terminateCount == 1)
	}

	/// 已結束的命令取消不做事、終局維持原結束碼。
	@Test
	private func `cancel after exit is a no-op`() async {
		let process: FakeExecProcess = .init()
		let execution: LinuxGuestExecution = process.makeExecution()
		process.finish(0)
		#expect(await execution.wait(timeout: nil) == .exited(0))
		await execution.cancel()
		#expect(await execution.wait(timeout: nil) == .exited(0))
		#expect(process.terminateCount == 0)
	}

	/// 計時器只起一次：先帶的上限生效，之後較短的上限不理。
	@Test
	private func `only the first timeout arms the timer`() async throws {
		let process: FakeExecProcess = .init()
		let execution: LinuxGuestExecution = process.makeExecution()
		let first: Task<MacGuestExecOutcome, Never> = Task { await execution.wait(timeout: .seconds(30)) }
		try await Task.sleep(for: .milliseconds(50))
		let second: Task<MacGuestExecOutcome, Never> = Task { await execution.wait(timeout: .milliseconds(10)) }
		try await Task.sleep(for: .milliseconds(200))
		#expect(process.terminateCount == 0)
		process.finish(0)
		#expect(await first.value == .exited(0))
		#expect(await second.value == .exited(0))
	}

	/// 外層 shell 把自己的行程編號寫進群組檔，再以 `exec` 換成原命令：argv 原樣傳到、行程編號不變。
	@Test
	private func `wrapped command records its pid and passes argv through`() throws {
		let groupFile: String = LinuxGuestExecution.groupFilePath(token: UUID().uuidString.lowercased())
		defer { try? FileManager.default.removeItem(atPath: groupFile) }
		let command: [String] = ["/bin/sh", "-c", "printf '%s|' \"$@\"; echo $$", "x", "a b", "c'd"]
		let run: ShellRun = try ShellRun(LinuxGuestExecution.wrappedCommand(command, groupFile: groupFile))
		#expect(run.exitCode == 0)
		let lines: [Substring] = run.standardOutput.split(separator: "\n")
		#expect(lines.first == "a b|c'd|\(run.processID)")
		let recorded: String = try String(contentsOfFile: groupFile, encoding: .utf8)
		#expect(recorded.trimmingCharacters(in: .whitespacesAndNewlines) == "\(run.processID)")
	}

	/// 取消標記已在（終止那一趟搶在群組檔寫入前到）：命令不跑、以 143 結束。
	@Test
	private func `wrapped command exits early when cancel marker exists`() throws {
		let groupFile: String = LinuxGuestExecution.groupFilePath(token: UUID().uuidString.lowercased())
		let marker: String = groupFile + ".cancel"
		defer {
			try? FileManager.default.removeItem(atPath: groupFile)
			try? FileManager.default.removeItem(atPath: marker)
		}
		#expect(FileManager.default.createFile(atPath: marker, contents: nil))
		let run: ShellRun = try ShellRun(LinuxGuestExecution.wrappedCommand(["/bin/echo", "ran"], groupFile: groupFile))
		#expect(run.exitCode == 143)
		#expect(run.standardOutput.isEmpty)
	}

	/// 終止腳本：先立取消標記；群組檔讀不到就不送訊號；送完刪群組檔。
	@Test
	private func `kill script guards missing group file`() {
		let script: String = LinuxGuestExecution.killGroupScript(groupFile: "/tmp/mayfly-exec-x.pgid")
		#expect(script.hasPrefix("touch '/tmp/mayfly-exec-x.pgid.cancel' 2>/dev/null; "))
		#expect(script.contains("pg=$(cat '/tmp/mayfly-exec-x.pgid' 2>/dev/null) || exit 0; "))
		#expect(script.contains(#"[ -n "$pg" ] || exit 0; "#))
		#expect(script.contains(#"kill -TERM -- "-$pg""#))
		#expect(script.contains(#"kill -KILL -- "-$pg""#))
		#expect(script.hasSuffix("rm -f '/tmp/mayfly-exec-x.pgid'; exit 0"))
	}

	/// 群組檔還不在時跑終止腳本：只立標記、正常結束、不送訊號。
	@Test
	private func `kill script without group file only leaves the marker`() throws {
		let groupFile: String = LinuxGuestExecution.groupFilePath(token: UUID().uuidString.lowercased())
		let marker: String = groupFile + ".cancel"
		defer { try? FileManager.default.removeItem(atPath: marker) }
		let run: ShellRun = try ShellRun(["/bin/sh", "-c", LinuxGuestExecution.killGroupScript(groupFile: groupFile)])
		#expect(run.exitCode == 0)
		#expect(FileManager.default.fileExists(atPath: marker))
	}
}

// MARK: - FakeExecProcess

/// 由測試決定何時結束的假行程：``finish(_:)`` 給結束碼、``fail(_:)`` 讓等待擲錯；終止流程以 SIGTERM 的碼結束。
private final class FakeExecProcess: @unchecked Sendable {

	internal var terminateCount: Int {
		state.withLock { $0.terminates }
	}

	internal var cleanupCount: Int {
		state.withLock { $0.cleanups }
	}

	internal func makeExecution() -> LinuxGuestExecution {
		LinuxGuestExecution(
			waitForExit: { [self] in try await waitForExit() },
			terminate: { [self] in
				state.withLock { $0.terminates += 1 }
				finish(SIGTERM)
			},
			cleanup: { [self] in
				state.withLock { $0.cleanups += 1 }
			}
		)
	}

	internal func finish(_ code: Int32) {
		resolve(.success(code))
	}

	internal func fail(_ error: any Error) {
		resolve(.failure(error))
	}

	private struct Fields {

		internal var result: Result<Int32, any Error>?

		internal var waiters: [CheckedContinuation<Int32, any Error>] = []

		internal var terminates: Int = 0

		internal var cleanups: Int = 0
	}

	private let state: Locked<Fields> = .init(Fields())

	private func resolve(_ result: Result<Int32, any Error>) {
		let waiting: [CheckedContinuation<Int32, any Error>] = state.withLock { value in
			guard value.result == nil else { return [] }
			value.result = result
			defer { value.waiters = [] }
			return value.waiters
		}
		for waiter in waiting {
			waiter.resume(with: result)
		}
	}

	private func waitForExit() async throws -> Int32 {
		try await withCheckedThrowingContinuation { continuation in
			let result: Result<Int32, any Error>? = state.withLock { value in
				if let result: Result<Int32, any Error> = value.result { return result }
				value.waiters.append(continuation)
				return nil
			}
			if let result {
				continuation.resume(with: result)
			}
		}
	}
}

// MARK: - ShellRun

/// 在本機跑一次 argv、收 stdout 與結束碼（驗外層 shell 的行為；容器內是同一套 POSIX `sh` 語意）。
private struct ShellRun {

	internal init(_ arguments: [String]) throws {
		let process: Process = .init()
		process.executableURL = URL(fileURLWithPath: arguments[0])
		process.arguments = Array(arguments.dropFirst())
		let pipe: Pipe = .init()
		process.standardOutput = pipe
		try process.run()
		let data: Data = pipe.fileHandleForReading.readDataToEndOfFile()
		process.waitUntilExit()
		self.processID = process.processIdentifier
		self.exitCode = process.terminationStatus
		self.standardOutput = String(decoding: data, as: UTF8.self)
	}

	internal let processID: Int32

	internal let exitCode: Int32

	internal let standardOutput: String
}
