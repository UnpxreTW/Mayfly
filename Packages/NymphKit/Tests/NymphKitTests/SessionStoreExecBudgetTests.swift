//
//  NymphKitTests
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Foundation
import MachineKit
import NymphKit
import Testing

// MARK: - SessionStoreExecBudgetTests

/// 已結束紀錄的輸出總量上限（64 MiB）。每筆寫滿 2 MiB，32 筆剛好到上限。
private final class SessionStoreExecBudgetTests {

	/// 剛好到上限時全部留著；再結束一筆就超過，筆數沒到上限也淘汰最早結束的那筆。
	@Test
	private func `finished records beyond the output budget are evicted oldest first`() async throws {
		let session: BudgetSession = try await .start()
		var execIDs: [String] = []
		for _ in 0 ..< 32 {
			try await execIDs.append(session.finishFullExec())
		}
		#expect(try await session.state(of: execIDs[0]) == .cancelled)
		try await execIDs.append(session.finishFullExec())
		await #expect(throws: NymphError.execNotFound(execIDs[0])) {
			try await session.state(of: execIDs[0])
		}
		#expect(try await session.state(of: execIDs[1]) == .cancelled)
		#expect(try await session.state(of: execIDs[32]) == .cancelled)
	}

	/// 結束後才到的輸出也算進合計：第一筆結束時沒有輸出、之後才寫滿，再結束 32 筆就超過上限。
	@Test
	private func `output arriving after the end counts toward the budget`() async throws {
		let session: BudgetSession = try await .start()
		let late: BudgetExec = try await session.startExec()
		_ = try await session.store.execCancel(execID: late.execID)
		late.fillOutput()
		for _ in 0 ..< 31 {
			_ = try await session.finishFullExec()
		}
		#expect(try await session.state(of: late.execID) == .cancelled)
		_ = try await session.finishFullExec()
		await #expect(throws: NymphError.execNotFound(late.execID)) {
			try await session.state(of: late.execID)
		}
	}

	/// 看的是合計、不是單筆大小：只有 1 byte 輸出的那筆最早結束，其後 32 筆寫滿就把它擠掉。
	@Test
	private func `a small record is evicted when later output fills the budget`() async throws {
		let session: BudgetSession = try await .start()
		let small: BudgetExec = try await session.startExec()
		small.execution.standardOutput.append(Data("x".utf8))
		_ = try await session.store.execCancel(execID: small.execID)
		for _ in 0 ..< 31 {
			_ = try await session.finishFullExec()
		}
		#expect(try await session.state(of: small.execID) == .cancelled)
		_ = try await session.finishFullExec()
		await #expect(throws: NymphError.execNotFound(small.execID)) {
			try await session.state(of: small.execID)
		}
	}

	/// 傳輸失敗時另存的訊息也算進合計：兩條緩衝都空、訊息 2 MiB，再結束 32 筆就超過上限。
	@Test
	private func `a transport failure message counts toward the budget`() async throws {
		let session: BudgetSession = try await .start()
		let failed: BudgetExec = try await session.startExec()
		failed.execution.finish(.transportFailure(String(repeating: "x", count: 2 << 20)))
		try await session.waitUntilFailed(failed.execID)
		for _ in 0 ..< 31 {
			_ = try await session.finishFullExec()
		}
		#expect(try await session.state(of: failed.execID) == .failed)
		_ = try await session.finishFullExec()
		await #expect(throws: NymphError.execNotFound(failed.execID)) {
			try await session.state(of: failed.execID)
		}
	}

	/// 還在跑的命令不計入合計、也不被淘汰：它先寫滿輸出，其後結束 33 筆只淘汰最早結束的那筆。
	@Test
	private func `a running exec neither counts toward the budget nor gets evicted`() async throws {
		let session: BudgetSession = try await .start()
		let running: BudgetExec = try await session.startExec()
		running.fillOutput()
		var execIDs: [String] = []
		for _ in 0 ..< 33 {
			try await execIDs.append(session.finishFullExec())
		}
		#expect(try await session.state(of: running.execID) == .running)
		await #expect(throws: NymphError.execNotFound(execIDs[0])) {
			try await session.state(of: execIDs[0])
		}
		#expect(try await session.state(of: execIDs[1]) == .cancelled)
	}
}

// MARK: - BudgetSession

/// 一台開好的 session 與在上面跑背景 exec 的捷徑。
private struct BudgetSession {

	/// 開一台 session。
	fileprivate static func start() async throws -> BudgetSession {
		let engine: FakeGuestEngine = .init()
		let store: SessionStore = .init(engine: engine, makeHandle: sequentialHandles())
		let session: SpawnResult = try await store.spawn(
			golden: "base",
			cpus: 1,
			memoryGiB: 1,
			wait: false,
			readinessTimeout: .seconds(1)
		)
		return BudgetSession(store: store, engine: engine, sessionID: session.id)
	}

	fileprivate let store: SessionStore

	fileprivate let engine: FakeGuestEngine

	fileprivate let sessionID: String

	/// 起一條背景 exec，輸出由測試直接寫入。
	fileprivate func startExec() async throws -> BudgetExec {
		let submit: ExecSubmitResult = try await store.executeDetached(
			id: sessionID,
			command: ["sleep", "100"],
			timeout: nil,
			standardInput: nil,
			workingDirectory: nil,
			environment: [:]
		)
		let execution: FakeExecution = try #require(engine.lastControl?.executions.current.last)
		return BudgetExec(execID: submit.execID, execution: execution)
	}

	/// 起一條背景 exec、寫滿輸出後結束它，回它的 id。
	fileprivate func finishFullExec() async throws -> String {
		let exec: BudgetExec = try await startExec()
		exec.fillOutput()
		_ = try await store.execCancel(execID: exec.execID)
		return exec.execID
	}

	/// 等到背景 exec 記為失敗（終局由背景 task 記入，需讓出執行權等它）。
	fileprivate func waitUntilFailed(_ execID: String) async throws {
		for _ in 0 ..< 2000 {
			if try await state(of: execID) == .failed {
				return
			}
			try await Task.sleep(for: .milliseconds(1))
		}
		Issue.record("背景 exec 未在時限內記為失敗")
	}

	/// 查一條背景 exec 的狀態，不取輸出。
	fileprivate func state(of execID: String) async throws -> ExecState {
		try await store.execOutput(execID: execID, tailBytes: 0).state
	}
}

// MARK: - BudgetExec

/// 一條背景 exec。
private struct BudgetExec {

	fileprivate let execID: String

	fileprivate let execution: FakeExecution

	/// 把 stdout 與 stderr 各寫滿 1 MiB。
	fileprivate func fillOutput() {
		let chunk: Data = .init(repeating: UInt8(ascii: "x"), count: 1 << 20)
		execution.standardOutput.append(chunk)
		execution.standardError.append(chunk)
	}
}
