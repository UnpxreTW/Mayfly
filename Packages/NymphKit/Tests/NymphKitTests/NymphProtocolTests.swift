//
//  NymphKitTests
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Foundation
import NymphKit
import Testing

// MARK: - NymphProtocolTests

private final class NymphProtocolTests {

	private func roundTrip(_ request: NymphRequest) throws -> NymphRequest {
		try JSONDecoder().decode(NymphRequest.self, from: JSONEncoder().encode(request))
	}

	private func roundTrip(_ response: NymphResponse) throws -> NymphResponse {
		try JSONDecoder().decode(NymphResponse.self, from: JSONEncoder().encode(response))
	}

	/// 每個請求變體 encode → decode 後與原值相等（wire 格式穩定）。
	@Test
	private func `requests round trip`() throws {
		let requests: [NymphRequest] = [
			.spawn(SpawnParams(
				golden: "base",
				os: .mac,
				cpus: 6,
				memoryGiB: 8,
				wait: false,
				readinessTimeoutSeconds: 90
			)),
			.spawn(SpawnParams(golden: "alpine", os: .linux)),
			.execute(ExecuteParams(id: "mfly-1", command: ["ls", "-la"], timeoutSeconds: 30, standardInput: "in", workingDirectory: "/w", environment: ["K": "V"])),
			.list(ListParams(all: true)),
			.status(StatusParams(id: "mfly-2")),
			.destroy(DestroyParams(id: "mfly-3", force: false)),
			.destroy(DestroyParams(id: "mfly-4", reason: "job-finished")),
			.executeDetached(ExecuteParams(id: "mfly-1", command: ["make"], timeoutSeconds: 600)),
			.execOutput(ExecOutputParams(execID: "exec-1", tailBytes: 4096)),
			.execOutput(ExecOutputParams(execID: "exec-1")),
			.execOutput(ExecOutputParams(execID: "exec-1", standardOutputOffset: 12, standardErrorOffset: 0)),
			.execCancel(ExecCancelParams(execID: "exec-1")),
		]
		for request in requests {
			#expect(try roundTrip(request) == request)
		}
	}

	/// 每個回應變體 encode → decode 後與原值相等（含 tool-error envelope）。
	@Test
	private func `responses round trip`() throws {
		let summary: SessionSummary = .init(id: "mfly-1", state: .ready, ip: "10.0.0.9", golden: "base", cpus: 4, memoryGiB: 4, uptimeSeconds: 12)
		let responses: [NymphResponse] = [
			.spawn(SpawnResult(id: "mfly-1", state: .booting, ip: nil)),
			.execute(ExecuteResult(standardOutput: "out\nline", standardError: "err", exit: 3)),
			.list(ListResult(sessions: [summary])),
			.status(StatusResult(summary: summary, stopReason: "forced")),
			.destroy(DestroyResult(id: "mfly-1")),
			.execSubmit(ExecSubmitResult(execID: "exec-1")),
			.execOutput(ExecOutputResult(
				state: .running,
				standardOutput: "out",
				standardError: "",
				standardOutputTruncated: true,
				standardErrorTruncated: false,
				lastOutputAt: Date(timeIntervalSince1970: 1000),
				exit: nil,
				endedAt: nil,
				standardOutputRange: ExecOutputRange(start: 7, end: 10),
				standardErrorRange: ExecOutputRange(start: 0, end: 0)
			)),
			.execCancel(ExecOutputResult(
				state: .cancelled,
				standardOutput: "",
				standardError: "err",
				standardOutputTruncated: false,
				standardErrorTruncated: false,
				lastOutputAt: nil,
				exit: nil,
				endedAt: Date(timeIntervalSince1970: 2000)
			)),
			.toolError(ToolError(code: "no_such_id", message: "no such session id: mfly-x")),
		]
		for response in responses {
			#expect(try roundTrip(response) == response)
		}
	}

	/// 舊版 client 的 execOutput 請求沒有位置欄位：照解、兩個位置都是 nil。
	@Test
	private func `exec output params without offsets decode`() throws {
		let json: String = #"{"execID":"exec-1","tailBytes":4096}"#
		let params: ExecOutputParams = try JSONDecoder().decode(ExecOutputParams.self, from: Data(json.utf8))
		#expect(params.execID == "exec-1")
		#expect(params.tailBytes == 4096)
		#expect(params.standardOutputOffset == nil)
		#expect(params.standardErrorOffset == nil)
	}

	/// 舊版 daemon 的 execOutput 回應沒有位置欄位：照解、兩段位置都是 nil。
	@Test
	private func `exec output result without ranges decodes`() throws {
		let json: String = #"{"state":"running","standardOutput":"out","standardError":"","#
			+ #""standardOutputTruncated":true,"standardErrorTruncated":false}"#
		let result: ExecOutputResult = try JSONDecoder().decode(ExecOutputResult.self, from: Data(json.utf8))
		#expect(result.standardOutput == "out")
		#expect(result.standardOutputTruncated)
		#expect(result.standardOutputRange == nil)
		#expect(result.standardErrorRange == nil)
	}

	/// execute 輸出含換行也安全（JSON 字串轉義 `\n`、payload 保持單行、換行分幀不破）。
	@Test
	private func `execute output with newlines survives round trip`() throws {
		let response: NymphResponse = .execute(ExecuteResult(standardOutput: "a\nb\nc\n", standardError: "", exit: 0))
		let encoded: Data = try JSONEncoder().encode(response)
		let encodedString: String = String(decoding: encoded, as: UTF8.self)
		#expect(!encodedString.contains("\n"))
		#expect(try roundTrip(response) == response)
	}

	/// NymphError → ToolError 的穩定 code 映射。
	@Test
	private func `tool error codes are stable`() {
		#expect(ToolError(.noSuchID("x")).code == "no_such_id")
		#expect(ToolError(.admissionDenied(limit: 8)).code == "admission_denied")
		#expect(ToolError(.goldenNotFound("g")).code == "golden_not_found")
		#expect(ToolError(.cloneFailed("d")).code == "clone_failed")
		#expect(ToolError(.notReady).code == "not_ready")
		#expect(ToolError(.ipUnavailable).code == "ip_unavailable")
		#expect(ToolError(.transportFailure("d")).code == "transport_failure")
		#expect(ToolError(.execTimedOut).code == "timed_out")
		#expect(ToolError(.execCancelled).code == "cancelled")
		#expect(ToolError(.execNotFound("e")).code == "exec_not_found")
		#expect(ToolError(.execNotRunning("e")).code == "exec_not_running")
		#expect(ToolError(.notAppleSilicon).code == "not_apple_silicon")
		#expect(ToolError(.engineUnavailable(.linux)).code == "engine_unavailable")
		#expect(ToolError(.networkNotReady("d")).code == "network_not_ready")
		#expect(ToolError(.internalFailure("d")).code == "internal_error")
	}

	/// 缺 `os` 鍵的 spawn 請求**解碼即失敗**——沒有預設引擎，未指明種類的請求不得靜默落到
	/// 某一顆引擎。手寫 JSON 是唯一能鎖住這件事的形式：encode → decode 的來回永遠會寫出
	/// `os`，缺欄路徑不會被走到。
	@Test
	private func `spawn request without os fails to decode`() {
		let line: String = #"{"spawn":{"_0":{"golden":"base","cpus":4,"memoryGiB":4,"wait":true,"readinessTimeoutSeconds":180}}}"#
		#expect(throws: (any Error).self) {
			try JSONDecoder().decode(NymphRequest.self, from: Data(line.utf8))
		}
	}

	/// 不帶 `reason` 鍵的 destroy 請求照樣解得出、理由為 nil——沒有這個欄位的呼叫端不受影響。
	/// 帶了就照解。編碼端與解碼端一起改動時來回測試抓不到相容性破壞，兩條路因此都用手寫 JSON 鎖住。
	@Test
	private func `destroy request reason is optional on the wire`() throws {
		let bare: String = #"{"destroy":{"_0":{"id":"mfly-3","force":true}}}"#
		let decodedBare: NymphRequest = try JSONDecoder().decode(NymphRequest.self, from: Data(bare.utf8))
		#expect(decodedBare == .destroy(DestroyParams(id: "mfly-3", force: true, reason: nil)))
		let explained: String = #"{"destroy":{"_0":{"id":"mfly-3","force":false,"reason":"boot-timeout"}}}"#
		let decodedExplained: NymphRequest = try JSONDecoder().decode(NymphRequest.self, from: Data(explained.utf8))
		#expect(decodedExplained == .destroy(DestroyParams(id: "mfly-3", force: false, reason: "boot-timeout")))
	}

	/// 明示的 `os` 照解；未知字面值解碼即失敗（不猜、不回退某一顆引擎）。
	@Test
	private func `spawn request os is decoded and unknown values fail`() throws {
		let linux: String = #"{"spawn":{"_0":{"golden":"alpine","os":"linux","cpus":4,"memoryGiB":4,"wait":true,"readinessTimeoutSeconds":180}}}"#
		let decoded: NymphRequest = try JSONDecoder().decode(NymphRequest.self, from: Data(linux.utf8))
		#expect(decoded == .spawn(SpawnParams(golden: "alpine", os: .linux)))
		let unknown: String = #"{"spawn":{"_0":{"golden":"base","os":"freebsd","cpus":4,"memoryGiB":4,"wait":true,"readinessTimeoutSeconds":180}}}"#
		#expect(throws: (any Error).self) {
			try JSONDecoder().decode(NymphRequest.self, from: Data(unknown.utf8))
		}
	}
}
