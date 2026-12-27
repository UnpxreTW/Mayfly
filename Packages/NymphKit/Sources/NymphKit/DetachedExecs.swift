//
//  NymphKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Foundation
import MachineKit

/// 背景 exec 登記簿：紀錄的登記、終局、淘汰與對外輸出的組裝。
///
/// 活在 ``SessionStore``（actor）內、不跨隔離；佔位席與事件紀錄仍由 store 負責。已結束的紀錄受兩道上限：
/// 最多 ``finishedLimit`` 筆、輸出合計最多 ``finishedBytesLimit``，任一道超過就先淘汰最早結束的；還在跑的
/// 不淘汰、也不計入。
internal struct DetachedExecs {

	// MARK: Internal

	/// 一筆背景 exec。
	internal struct Record {

		/// 這筆紀錄目前佔用的 bytes：兩條緩衝，加上傳輸失敗時另存的訊息（macOS guest 是緩衝裡留著的整段 stderr）。
		internal var retainedBytes: Int {
			var detailBytes: Int = 0
			if case let .transportFailure(detail) = outcome {
				detailBytes = detail.utf8.count
			}
			return standardOutput.snapshot().data.count + standardError.snapshot().data.count + detailBytes
		}

		/// 所屬 session。
		internal let sessionID: String

		/// 執行中的命令。
		internal let execution: any GuestExecution

		/// stdout 緩衝。
		internal let standardOutput: OutputTailBuffer

		/// stderr 緩衝。
		internal let standardError: OutputTailBuffer

		/// 量測脈絡（操作紀錄關閉時為 nil）；結束時發事件。
		internal let trace: SessionLogTrace?

		/// 終局；還在跑為 nil。
		internal var outcome: MacGuestExecOutcome?

		/// 結束時間。
		internal var endedAt: Date?
	}

	/// 已結束的紀錄最多保留幾筆。
	internal static let finishedLimit: Int = 256

	/// 已結束的紀錄合計最多保留多少 bytes 的輸出（各筆 ``Record/retainedBytes`` 相加）：64 MiB。
	///
	/// 每條串流的緩衝上限是 1 MiB，只限筆數時，光是緩衝就可能佔到 256 筆 × 2 MiB＝512 MiB。合計沒到這道
	/// 上限時，仍可留到 ``finishedLimit`` 筆。單筆只有幾 MiB，剛結束的那筆不會被自己擠掉。
	internal static let finishedBytesLimit: Int = 64 << 20

	/// 組對外輸出。
	/// - Parameters:
	///   - record: 紀錄。
	///   - tailBytes: 每條串流只取最後這麼多 bytes；nil＝全部。
	///   - standardOutputOffset: 標準輸出從哪個位置開始取；nil＝從保留的開頭。
	///   - standardErrorOffset: 標準錯誤從哪個位置開始取；nil＝從保留的開頭。
	/// - Returns: 輸出與狀態。
	internal static func output(
		of record: Record,
		tailBytes: Int?,
		standardOutputOffset: Int? = nil,
		standardErrorOffset: Int? = nil
	) -> ExecOutputResult {
		let standardOutput: OutputTailBuffer.Snapshot = record.standardOutput.snapshot()
		let standardError: OutputTailBuffer.Snapshot = record.standardError.snapshot()
		let ended: Bool = record.outcome != nil
		let outputExcerpt: Excerpt = excerpt(
			of: standardOutput,
			from: standardOutputOffset,
			tailBytes: tailBytes,
			ended: ended
		)
		let errorExcerpt: Excerpt = excerpt(of: standardError, from: standardErrorOffset, tailBytes: tailBytes, ended: ended)
		var exitCode: Int32?
		if case let .exited(code) = record.outcome {
			exitCode = code
		}
		return ExecOutputResult(
			state: state(of: record.outcome),
			standardOutput: outputExcerpt.text,
			standardError: errorExcerpt.text,
			standardOutputTruncated: outputExcerpt.truncated,
			standardErrorTruncated: errorExcerpt.truncated,
			lastOutputAt: [standardOutput.lastWriteAt, standardError.lastWriteAt].compactMap(\.self).max(),
			exit: exitCode,
			endedAt: record.endedAt,
			standardOutputRange: outputExcerpt.range,
			standardErrorRange: errorExcerpt.range
		)
	}

	/// 查一筆紀錄。
	/// - Parameter execID: 背景 exec 的 id。
	internal subscript(execID: String) -> Record? {
		records[execID]
	}

	/// 登記一筆新紀錄，配一個未撞號的 id（`exec-` + 8 hex）。
	/// - Parameter record: 剛啟動的命令。
	/// - Returns: 配給它的 id。
	internal mutating func insert(_ record: Record) -> String {
		var execID: String = DetachedExecs.randomID()
		while records[execID] != nil {
			execID = DetachedExecs.randomID()
		}
		records[execID] = record
		return execID
	}

	/// 記下終局並淘汰超量的舊紀錄。只有第一次有效。
	/// - Parameters:
	///   - execID: 背景 exec 的 id。
	///   - outcome: 終局。
	///   - endedAt: 結束時間。
	/// - Returns: 記下終局後的紀錄；已記過或查無為 nil。
	internal mutating func finish(_ execID: String, outcome: MacGuestExecOutcome, endedAt: Date) -> Record? {
		guard
			var record: Record = records[execID],
			record.outcome == nil
		else { return nil }
		record.outcome = outcome
		record.endedAt = endedAt
		records[execID] = record
		finishedOrder.append(execID)
		evictExcessFinished()
		return record
	}

	// MARK: Private

	/// 從一條串流取出的一段。
	private struct Excerpt {

		/// 解成文字的內容。
		internal let text: String

		/// 內容在整條串流中的位置。
		internal let range: ExecOutputRange

		/// 要求的起點到 ``range`` 開頭之間是否缺了一段。
		internal let truncated: Bool
	}

	/// 終局 → 對外狀態。
	/// - Parameter outcome: 終局；nil＝還在跑。
	/// - Returns: 對外狀態。
	private static func state(of outcome: MacGuestExecOutcome?) -> ExecState {
		switch outcome {
		case nil:
			.running
		case .exited:
			.exited
		case .timedOut:
			.timedOut
		case .cancelled:
			.cancelled
		case .transportFailure:
			.failed
		}
	}

	/// 從緩衝取出要回傳的一段並解成文字；因 `tailBytes` 切開時，切點往後挪到 UTF-8 字元邊界。
	/// - Parameters:
	///   - snapshot: 緩衝目前的內容。
	///   - offset: 從整條串流的哪個位置開始；nil＝從保留的開頭，負值當 0。
	///   - tailBytes: 最多取最後這麼多 bytes；nil＝全部。
	///   - ended: 命令是否已結束。還在跑又有給位置時，結尾沒收完的字元留到下一次。
	/// - Returns: 取出的那一段。
	private static func excerpt(
		of snapshot: OutputTailBuffer.Snapshot,
		from offset: Int?,
		tailBytes: Int?,
		ended: Bool
	) -> Excerpt {
		let bytes: [UInt8] = .init(snapshot.data)
		let requested: Int = max(0, offset ?? 0)
		let heldBack: Int = offset == nil || ended ? 0 : unfinishedSuffixLength(of: bytes)
		var lower: Int = min(max(0, requested - snapshot.droppedBytes), bytes.count)
		// 要求的位置之前的 bytes 不留到下一次：否則結尾會退到讀取端已讀過的地方，同一段又回一次。
		let upper: Int = max(lower, bytes.count - heldBack)
		if let tailBytes, upper - lower > max(0, tailBytes) {
			lower = upper - max(0, tailBytes)
			while lower < upper, bytes[lower] & 0b1100_0000 == 0b1000_0000 {
				lower += 1
			}
		}
		let range: ExecOutputRange = .init(start: snapshot.droppedBytes + lower, end: snapshot.droppedBytes + upper)
		return Excerpt(
			text: String(decoding: bytes[lower ..< upper], as: UTF8.self),
			range: range,
			truncated: range.start > requested
		)
	}

	/// 結尾那個還沒收完的 UTF-8 字元佔幾個 bytes（0–3）；結尾完整、或看不出是字元開頭時為 0。
	/// - Parameter bytes: 原始 bytes。
	/// - Returns: 沒收完的 bytes 數。
	private static func unfinishedSuffixLength(of bytes: [UInt8]) -> Int {
		for (index, byte) in bytes.suffix(3).reversed().enumerated() {
			let received: Int = index + 1
			switch byte {
			case 0x80 ... 0xBF:
				continue
			case 0xC2 ... 0xDF:
				return received < 2 ? received : 0
			case 0xE0 ... 0xEF:
				return received < 3 ? received : 0
			case 0xF0 ... 0xF4:
				return received < 4 ? received : 0
			default:
				return 0
			}
		}
		return 0
	}

	/// 隨機 id：`exec-` 加 8 個 hex 字元；撞號由 ``insert(_:)`` 重抽。
	private static func randomID() -> String {
		let bytes: [UInt8] = (0 ..< 4).map { _ in UInt8.random(in: .min ... .max) }
		return "exec-" + bytes
			.map { String(format: "%02x", $0) }
			.joined()
	}

	/// id → 紀錄。
	private var records: [String: Record] = [:]

	/// 已結束的 id，依結束先後。
	private var finishedOrder: [String] = []

	/// 從最晚結束的往回累計，筆數或輸出量超過上限的那筆與更早結束的都淘汰。
	///
	/// 輸出量每次重新讀緩衝、不沿用結束當下的值：命令結束後仍可能有晚到的輸出寫進緩衝。
	private mutating func evictExcessFinished() {
		var keptCount: Int = 0
		var bytes: Int = 0
		for execID in finishedOrder.reversed() {
			bytes += records[execID]?.retainedBytes ?? 0
			guard
				keptCount < DetachedExecs.finishedLimit,
				bytes <= DetachedExecs.finishedBytesLimit
			else { break }
			keptCount += 1
		}
		let evictedCount: Int = finishedOrder.count - keptCount
		for execID in finishedOrder.prefix(evictedCount) {
			records[execID] = nil
		}
		finishedOrder.removeFirst(evictedCount)
	}
}
