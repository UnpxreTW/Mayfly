//
//  LinuxNodeKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Containerization
import Foundation
import MachineKit
import NymphKit

#if arch(arm64)

// MARK: - LinuxGuestControl + 背景 exec

/// 背景命令：啟動、登記、取消。
extension LinuxGuestControl {

	// MARK: Internal

	// 參數形由 `GuestControl.startExec` 協定規定，宣告行的 function_parameter_count 以單行停用處理。
	/// 啟動命令、不等它結束：輸出逐段寫進給定的緩衝，回可等待、可取消的執行，並登記在 ``running``。
	///
	/// 命令外層包一段 `/bin/sh`，把群組首領的行程編號寫進容器內的群組檔（見
	/// ``LinuxGuestExecution/wrappedCommand(_:groupFile:)``）；逾時與取消都對這個群組送訊號，命令自己
	/// 再開的子行程一併收得到。
	/// - Parameters:
	///   - command: argv。
	///   - standardInput: 餵給 stdin 的文字。
	///   - workingDirectory: 工作目錄；nil＝`/`。
	///   - environment: 額外環境變數。
	///   - standardOutput: stdout 的落點。
	///   - standardError: stderr 的落點。
	/// - Returns: 執行中的命令。
	/// - Throws: ``NymphError/notReady``，或啟動行程時的錯誤（經 ``LinuxGuestErrorMapping`` 轉換）。
	internal func startExec( // swiftlint:disable:this function_parameter_count
		_ command: [String],
		standardInput: String?,
		workingDirectory: String?,
		environment: [String: String],
		standardOutput: OutputTailBuffer,
		standardError: OutputTailBuffer
	) async throws -> any GuestExecution {
		if withLock({ lifecycleState }) == .booting {
			await promoteIfReady()
		}
		guard withLock({ lifecycleState }) == .ready else { throw NymphError.notReady }
		let groupFile: String = LinuxGuestExecution.groupFilePath(token: UUID().uuidString.lowercased())
		let invocation: Invocation = .init(
			command: LinuxGuestExecution.wrappedCommand(command, groupFile: groupFile),
			standardInput: standardInput.map { Data($0.utf8) },
			workingDirectory: workingDirectory,
			environment: environment
		)
		let process: LinuxProcess
		do {
			process = try await makeProcess(
				invocation,
				standardOutput: OutputForwardingWriter { standardOutput.append($0) },
				standardError: OutputForwardingWriter { standardError.append($0) }
			)
		} catch {
			throw LinuxGuestErrorMapping.map(error)
		}
		do {
			try await process.start()
		} catch {
			// 起不來的行程也要收，否則它與撥好的連線留在容器上、直到容器停止。
			try? await process.delete()
			throw LinuxGuestErrorMapping.map(error)
		}
		let execution: LinuxGuestExecution = .init(
			waitForExit: {
				try await process.wait().exitCode
			},
			terminate: { [self] in
				// 群組那一趟失敗（容器已停等）不擋收尾：接著對群組首領補 SIGKILL。兩步都經 guest 內的
				// agent，guest 有回應時等待一定結束；guest 卡住時要等 destroy／drain 停機才解除。
				await runTermination(groupFile: groupFile)
				// 首領已結束或容器已停時送訊號會擲錯，此時等待本來就會結束。
				try? await process.kill(.kill)
			},
			cleanup: {
				// 收尾失敗（容器已停等）只是少收一筆紀錄，不影響終局。
				try? await process.delete()
			}
		)
		running.track(execution)
		return execution
	}

	/// 每條取消各開一個 task、不等：終止流程含 2 秒寬限，呼叫端（destroy／drain）不該被這段卡住。
	internal func cancelRunningCommands() async {
		for execution in running.current() {
			Task {
				await execution.cancel()
			}
		}
	}

	// MARK: Private

	/// 終止那一趟的等待上限（秒）：腳本本身含 2 秒寬限。
	private static let terminationTimeoutSeconds: Int64 = 15

	/// 終止那一趟：在容器內跑群組終止腳本，跑完收掉這個行程；任何一步失敗都吞下。
	/// - Parameter groupFile: 群組檔路徑。
	private func runTermination(groupFile: String) async {
		let invocation: Invocation = .init(
			command: ["/bin/sh", "-c", LinuxGuestExecution.killGroupScript(groupFile: groupFile)],
			timeoutSeconds: LinuxGuestControl.terminationTimeoutSeconds
		)
		let process: LinuxProcess
		do {
			process = try await makeProcess(
				invocation,
				standardOutput: BufferedOutputWriter(),
				standardError: BufferedOutputWriter()
			)
		} catch {
			return
		}
		// 終止是盡力而為：起不來、等逾時、收不掉都不擋呼叫端，後面還有對首領的 SIGKILL。
		if (try? await process.start()) != nil {
			_ = try? await process.wait(timeoutInSeconds: invocation.timeoutSeconds)
		}
		try? await process.delete()
	}
}

#endif
