//
//  LinuxNodeKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Foundation
import MachineKit
import NymphKit

// MARK: - LinuxGuestExecution

/// Linux 容器內以背景方式啟動的命令：等待（可設上限）或取消。
///
/// 逾時與取消走同一條終止流程（由建構時給的 `terminate` 實作）：對容器內的行程群組送訊號，
/// 最後對群組首領補 SIGKILL，讓等待一定收得到尾。終止流程只跑一次——逾時與取消同時發生時，
/// 先到的那個決定終局。
///
/// 行程結束由建構時起的內部 task 觀察，不靠呼叫端有沒有在等：命令一結束就不再接受取消，
/// 也不會蓋掉真正的結束碼。本型別不碰容器 API，終止與收尾的實際動作都由呼叫端注入。
internal final class LinuxGuestExecution: GuestExecution, @unchecked Sendable {

	// MARK: Lifecycle

	/// - Parameters:
	///   - waitForExit: 等行程結束、回結束碼；擲錯＝執行通道失敗。
	///   - terminate: 終止流程（送訊號）；失敗由實作自行吞下。
	///   - cleanup: 行程結束後的收尾（釋放容器內的行程資源）；失敗由實作自行吞下。
	internal init(
		waitForExit: @escaping @Sendable () async throws -> Int32,
		terminate: @escaping @Sendable () async -> Void,
		cleanup: @escaping @Sendable () async -> Void
	) {
		let state: State = .init()
		self.terminateGroup = terminate
		self.state = state
		exitTask = Task {
			let result: Result<Int32, any Error>
			do {
				result = .success(try await waitForExit())
			} catch {
				result = .failure(error)
			}
			let timer: Task<Void, Never>? = state.withLock { value in
				value.finished = true
				return value.timer
			}
			timer?.cancel()
			await cleanup()
			return result
		}
	}

	// MARK: Internal

	/// 等命令結束，回終局。
	///
	/// - Parameter timeout: 等待上限；nil＝不設限。到時走終止流程、回 `.timedOut`。計時器只在第一次
	///   帶上限的呼叫時起、整個執行只有一個；之後的上限一律不理。
	/// - Returns: 終局。可重複呼叫，結束後立即回同一個值。
	internal func wait(timeout: Duration?) async -> MacGuestExecOutcome {
		if let timeout {
			armTimer(timeout)
		}
		let result: Result<Int32, any Error> = await exitTask.value
		switch state.withLock({ $0.reason }) {
		case .timedOut:
			return .timedOut
		case .cancelled:
			return .cancelled
		case nil:
			switch result {
			case let .success(exitCode):
				return .exited(exitCode)
			case let .failure(error):
				return .transportFailure(LinuxGuestExecution.describe(error))
			}
		}
	}

	/// 取消：走終止流程。命令已結束（或已在終止中）則不做事。
	internal func cancel() async {
		await terminate(as: .cancelled)
	}

	/// 群組檔在容器內的路徑。
	/// - Parameter token: 這次執行的唯一標記。
	/// - Returns: 群組檔路徑。
	internal static func groupFilePath(token: String) -> String {
		"/tmp/mayfly-exec-\(token).pgid"
	}

	/// 包在命令外層的 argv：`/bin/sh` 先把自己的行程編號寫進群組檔，再看一次取消標記，最後以 `exec`
	/// 換成原命令（行程編號不變）。
	///
	/// 容器內的 exec 行程由 vminitd 以 `setsid()` 開新 session，這個 shell 因此是整棵行程樹的群組首領；
	/// 群組檔寫不進去也照跑命令（只是終止時收不到子行程）。命令的 argv 以位置參數交給 `exec "$@"`、
	/// 不經字串拼接。
	/// - Parameters:
	///   - command: 原命令 argv。
	///   - groupFile: 群組檔路徑。
	/// - Returns: 實際交給容器執行的 argv。
	internal static func wrappedCommand(_ command: [String], groupFile: String) -> [String] {
		let file: String = shellQuote(groupFile)
		let marker: String = shellQuote(groupFile + ".cancel")
		let script: String = "{ echo $$ > \(file); } 2>/dev/null; [ -e \(marker) ] && exit 143; exec \"$@\""
		return ["/bin/sh", "-c", script, "sh"] + command
	}

	/// 終止那一趟的腳本：先立取消標記，再對群組送 SIGTERM、寬限 2 秒後補 SIGKILL，刪群組檔。
	/// 群組檔還不在或還是空的（命令還沒寫入）時不送訊號，由命令那端看到標記自行結束；標記不刪，晚到的
	/// 命令照樣看得到。
	/// - Parameter groupFile: 群組檔路徑。
	/// - Returns: 給 `/bin/sh -c` 的腳本。
	internal static func killGroupScript(groupFile: String) -> String {
		let file: String = shellQuote(groupFile)
		let marker: String = shellQuote(groupFile + ".cancel")
		return "touch \(marker) 2>/dev/null; pg=$(cat \(file) 2>/dev/null) || exit 0; [ -n \"$pg\" ] || exit 0; "
			+ "kill -TERM -- \"-$pg\" 2>/dev/null; sleep 2; kill -KILL -- \"-$pg\" 2>/dev/null; "
			+ "rm -f \(file); exit 0"
	}

	// MARK: Private

	/// 終止流程是由誰觸發的。
	private enum Reason {

		/// 等待逾時。
		case timedOut

		/// 呼叫端取消。
		case cancelled
	}

	/// 鎖護住的可變狀態。
	private struct Fields {

		/// 終止流程的觸發者；nil＝沒走過終止流程。
		internal var reason: Reason?

		/// 命令已結束（內部 task 已拿到結果）。
		internal var finished: Bool = false

		/// 逾時計時器；nil＝還沒起。
		internal var timer: Task<Void, Never>?
	}

	/// ``Fields`` 的上鎖封套（建構時就要交給內部 task，故獨立成物件）。
	private final class State: @unchecked Sendable {

		/// 上鎖後對欄位做一次讀寫。
		/// - Parameter body: 讀寫欄位的區塊。
		/// - Returns: 區塊的回傳值。
		internal func withLock<Result>(_ body: (inout Fields) -> Result) -> Result {
			lock.lock()
			defer { lock.unlock() }
			return body(&fields)
		}

		/// 護住 ``fields``。
		private let lock: NSLock = .init()

		/// 鎖護住的欄位。
		private var fields: Fields = .init()
	}

	/// 終止流程。
	private let terminateGroup: @Sendable () async -> Void

	/// 可變狀態。
	private let state: State

	/// 觀察行程結束的內部 task，值為結束碼或等待時的錯誤。
	private let exitTask: Task<Result<Int32, any Error>, Never>

	/// 單引號跳脫：整段包進單引號，內含的單引號改成 `'\''`。
	/// - Parameter value: 原字串。
	/// - Returns: 可直接放進 shell 命令的字串。
	private static func shellQuote(_ value: String) -> String {
		"'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
	}

	/// 等待失敗時帶回的訊息：經 ``LinuxGuestErrorMapping`` 轉換後帶訊息的錯誤取其訊息，其餘取原錯誤的描述。
	/// - Parameter error: 等待時擲出的錯誤。
	/// - Returns: 訊息。
	private static func describe(_ error: any Error) -> String {
		switch LinuxGuestErrorMapping.map(error) {
		case let .transportFailure(detail), let .internalFailure(detail):
			return detail
		default:
			return String(describing: error)
		}
	}

	/// 起逾時計時器；已起過或命令已結束則不做事。
	/// - Parameter timeout: 等待上限。
	private func armTimer(_ timeout: Duration) {
		state.withLock { value in
			guard
				value.timer == nil,
				!value.finished
			else { return }
			value.timer = Task { [weak self] in
				do {
					try await Task.sleep(for: timeout)
				} catch {
					return
				}
				await self?.terminate(as: .timedOut)
			}
		}
	}

	/// 走一次終止流程；已走過或命令已結束則不做事。
	/// - Parameter trigger: 觸發者。
	private func terminate(as trigger: Reason) async {
		let first: Bool = state.withLock { value in
			guard
				value.reason == nil,
				!value.finished
			else { return false }
			value.reason = trigger
			return true
		}
		guard first else { return }
		await terminateGroup()
	}
}
