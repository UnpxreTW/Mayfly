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

// MARK: - SessionStoreExecOffsetTests

private final class SessionStoreExecOffsetTests {

	/// 邊跑邊從上次的結尾接著讀：多 byte 字元被切成兩次寫入也不缺、不重複、沒有替代字元。
	@Test
	private func `reads continue from the previous end`() async throws {
		let running: RunningExec = try await startExec()
		running.execution.standardOutput.append(Data("ab".utf8) + Data([0xE4, 0xB8]))
		let first: ExecOutputResult = try await running.read(standardOutputOffset: 0)
		#expect(first.standardOutput == "ab")
		#expect(first.standardOutputRange == ExecOutputRange(start: 0, end: 2))
		running.execution.standardOutput.append(Data([0xAD]) + Data("c".utf8))
		let second: ExecOutputResult = try await running.read(standardOutputOffset: 2)
		#expect(second.standardOutput == "中c")
		#expect(second.standardOutputRange == ExecOutputRange(start: 2, end: 6))
		#expect(!second.standardOutputTruncated)
		let third: ExecOutputResult = try await running.read(standardOutputOffset: 6)
		#expect(third.standardOutput.isEmpty)
		#expect(third.standardOutputRange == ExecOutputRange(start: 6, end: 6))
		#expect(!third.standardOutputTruncated)
	}

	/// 結尾沒收完的字元依開頭 byte 判斷缺幾個：2、3、4 byte 字元缺最後一個時都留著，收完就回。
	@Test(arguments: ["é", "中", "🙂"])
	private func `an unfinished character is held back`(character: String) async throws {
		let running: RunningExec = try await startExec()
		let bytes: Data = .init(character.utf8)
		running.execution.standardOutput.append(bytes.dropLast())
		let held: ExecOutputResult = try await running.read(standardOutputOffset: 0)
		#expect(held.standardOutput.isEmpty)
		#expect(held.standardOutputRange == ExecOutputRange(start: 0, end: 0))
		running.execution.standardOutput.append(bytes.suffix(1))
		let whole: ExecOutputResult = try await running.read(standardOutputOffset: 0)
		#expect(whole.standardOutput == character)
		#expect(whole.standardOutputRange == ExecOutputRange(start: 0, end: bytes.count))
	}

	/// 先不給位置讀、剛好停在字元中間，再從那次的結尾接著讀：結尾不倒退、bytes 不重複。
	@Test
	private func `the end never moves before the position`() async throws {
		let running: RunningExec = try await startExec()
		running.execution.standardOutput.append(Data("a".utf8) + Data([0xE4, 0xB8]))
		let first: ExecOutputResult = try await running.read()
		#expect(first.standardOutputRange == ExecOutputRange(start: 0, end: 3))
		let second: ExecOutputResult = try await running.read(standardOutputOffset: 3)
		#expect(second.standardOutput.isEmpty)
		#expect(second.standardOutputRange == ExecOutputRange(start: 3, end: 3))
		running.execution.standardOutput.append(Data([0xAD]))
		let third: ExecOutputResult = try await running.read(standardOutputOffset: 3)
		#expect(third.standardOutputRange == ExecOutputRange(start: 3, end: 4))
	}

	/// 命令結束後不再留：沒收完的 bytes 以替代字元回傳，結尾等於收到的總 bytes。
	@Test
	private func `an unfinished character is returned once the exec ends`() async throws {
		let running: RunningExec = try await startExec()
		running.execution.standardOutput.append(Data("a".utf8) + Data([0xE4, 0xB8]))
		_ = try await running.store.execCancel(execID: running.execID)
		let final: ExecOutputResult = try await running.read(standardOutputOffset: 1)
		#expect(final.state == .cancelled)
		#expect(final.standardOutput == "\u{FFFD}")
		#expect(final.standardOutputRange == ExecOutputRange(start: 1, end: 3))
	}

	/// 位置算的是原始 bytes：解不開的 byte 換成替代字元後文字變長，位置不受影響。
	@Test
	private func `positions count raw bytes`() async throws {
		let running: RunningExec = try await startExec()
		running.execution.standardOutput.append(Data([0xFF, 0xFE]) + Data("a".utf8))
		let output: ExecOutputResult = try await running.read(standardOutputOffset: 0)
		#expect(output.standardOutput == "\u{FFFD}\u{FFFD}a")
		#expect(output.standardOutputRange == ExecOutputRange(start: 0, end: 3))
	}

	/// 要求的位置已被緩衝丟掉：從還留著的開頭回、標為缺了一段，缺的量＝回傳的起點減要求的位置。
	@Test
	private func `a dropped start is reported`() async throws {
		let running: RunningExec = try await startExec()
		let capacity: Int = OutputTailBuffer.defaultCapacity
		running.execution.standardOutput.append(Data("0123456789".utf8))
		running.execution.standardOutput.append(Data(repeating: UInt8(ascii: "x"), count: capacity))
		let output: ExecOutputResult = try await running.read(standardOutputOffset: 4)
		#expect(output.standardOutputTruncated)
		#expect(output.standardOutputRange == ExecOutputRange(start: 10, end: capacity + 10))
		#expect(output.standardOutput.utf8.count == capacity)
		let kept: ExecOutputResult = try await running.read(standardOutputOffset: capacity + 7)
		#expect(!kept.standardOutputTruncated)
		#expect(kept.standardOutput == "xxx")
	}

	/// 兩條串流的位置各自獨立；只給一條時，另一條照沒給處理。
	@Test
	private func `streams keep separate positions`() async throws {
		let running: RunningExec = try await startExec()
		running.execution.standardOutput.append(Data("output".utf8))
		running.execution.standardError.append(Data("error".utf8))
		let both: ExecOutputResult = try await running.read(standardOutputOffset: 4, standardErrorOffset: 1)
		#expect(both.standardOutput == "ut")
		#expect(both.standardError == "rror")
		#expect(both.standardErrorRange == ExecOutputRange(start: 1, end: 5))
		let errorOnly: ExecOutputResult = try await running.read(standardErrorOffset: 5)
		#expect(errorOnly.standardOutput == "output")
		#expect(errorOnly.standardError.isEmpty)
	}

	/// 位置超過已收到的量：回空、結尾是目前收到的量；負值當 0。
	@Test
	private func `positions outside the stream are clamped`() async throws {
		let running: RunningExec = try await startExec()
		running.execution.standardOutput.append(Data("abc".utf8))
		let beyond: ExecOutputResult = try await running.read(standardOutputOffset: .max)
		#expect(beyond.standardOutput.isEmpty)
		#expect(beyond.standardOutputRange == ExecOutputRange(start: 3, end: 3))
		#expect(!beyond.standardOutputTruncated)
		let negative: ExecOutputResult = try await running.read(standardOutputOffset: .min)
		#expect(negative.standardOutput == "abc")
		#expect(!negative.standardOutputTruncated)
	}

	/// 與 tailBytes 同時給：先取位置之後的部分，再只留最後那段；位置之後不足那麼多時不算缺。
	@Test
	private func `tail bytes applies after the position`() async throws {
		let running: RunningExec = try await startExec()
		running.execution.standardOutput.append(Data("abcdef".utf8))
		let cut: ExecOutputResult = try await running.read(tailBytes: 2, standardOutputOffset: 1)
		#expect(cut.standardOutput == "ef")
		#expect(cut.standardOutputTruncated)
		#expect(cut.standardOutputRange == ExecOutputRange(start: 4, end: 6))
		let enough: ExecOutputResult = try await running.read(tailBytes: 4, standardOutputOffset: 3)
		#expect(enough.standardOutput == "def")
		#expect(!enough.standardOutputTruncated)
	}

	/// 與 tailBytes 同時給、結尾又有沒收完的字元：最後那段從留住的 bytes 之前往回算。
	@Test
	private func `tail bytes excludes the unfinished character`() async throws {
		let running: RunningExec = try await startExec()
		running.execution.standardOutput.append(Data("abc".utf8) + Data([0xE4, 0xB8]))
		let output: ExecOutputResult = try await running.read(tailBytes: 2, standardOutputOffset: 0)
		#expect(output.standardOutput == "bc")
		#expect(output.standardOutputRange == ExecOutputRange(start: 1, end: 3))
	}

	/// 不給位置：還在跑時結尾沒收完的字元照樣回（替代字元），位置涵蓋保留的全部。
	@Test
	private func `reads without a position return everything`() async throws {
		let running: RunningExec = try await startExec()
		running.execution.standardOutput.append(Data("a".utf8) + Data([0xE4, 0xB8]))
		let output: ExecOutputResult = try await running.read()
		#expect(output.standardOutput == "a\u{FFFD}")
		#expect(output.standardOutputRange == ExecOutputRange(start: 0, end: 3))
		#expect(!output.standardOutputTruncated)
	}

	/// socket 面：請求裡的兩個位置各自送到對應的串流。
	@Test
	private func `handle passes both positions`() async throws {
		let running: RunningExec = try await startExec()
		running.execution.standardOutput.append(Data("output".utf8))
		running.execution.standardError.append(Data("error".utf8))
		let response: NymphResponse = await running.store.handle(.execOutput(ExecOutputParams(
			execID: running.execID,
			standardOutputOffset: 3,
			standardErrorOffset: 4
		)))
		guard case let .execOutput(output) = response else {
			Issue.record("預期 execOutput、得 \(response)")
			return
		}
		#expect(output.standardOutput == "put")
		#expect(output.standardError == "r")
	}

	// MARK: Private

	/// 開一台 session 並起一條背景 exec，輸出由測試直接寫入。
	private func startExec() async throws -> RunningExec {
		let engine: FakeGuestEngine = .init()
		let store: SessionStore = .init(engine: engine, makeHandle: sequentialHandles())
		let session: SpawnResult = try await store.spawn(
			golden: "base",
			cpus: 1,
			memoryGiB: 1,
			wait: false,
			readinessTimeout: .seconds(1)
		)
		let submit: ExecSubmitResult = try await store.executeDetached(
			id: session.id,
			command: ["sleep", "100"],
			timeout: nil,
			standardInput: nil,
			workingDirectory: nil,
			environment: [:]
		)
		let execution: FakeExecution = try #require(engine.lastControl?.executions.current.first)
		return RunningExec(store: store, execID: submit.execID, execution: execution)
	}
}

// MARK: - 測試輔助

/// 一條跑著的背景 exec 與讀它輸出的捷徑。
private struct RunningExec {

	fileprivate let store: SessionStore

	fileprivate let execID: String

	fileprivate let execution: FakeExecution

	/// 取一次輸出。
	fileprivate func read(
		tailBytes: Int? = nil,
		standardOutputOffset: Int? = nil,
		standardErrorOffset: Int? = nil
	) async throws -> ExecOutputResult {
		try await store.execOutput(
			execID: execID,
			tailBytes: tailBytes,
			standardOutputOffset: standardOutputOffset,
			standardErrorOffset: standardErrorOffset
		)
	}
}
