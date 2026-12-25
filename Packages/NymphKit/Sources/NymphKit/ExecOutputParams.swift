//
//  NymphKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Foundation

// MARK: - ExecOutputParams

/// execOutput 參數。
///
/// 邊跑邊讀時，兩條串流各給一個位置：第一次給 0，之後給上一次回應中該串流的 ``ExecOutputRange/end``。
/// 帶位置時，還在跑的命令若剛好停在多 byte 字元中間，那幾個 bytes 留到下一次再回；命令結束後全部回傳。
public struct ExecOutputParams: Codable, Sendable, Equatable {

	/// 背景 exec 的 id（``ExecSubmitResult/execID``）。
	public let execID: String

	/// 每條串流只回最後這麼多 bytes；nil＝回目前保留的全部。
	public let tailBytes: Int?

	/// 標準輸出從哪個位置開始回（以 byte 計、從 0 起算，負值當 0）；nil＝從保留的開頭。
	///
	/// 與 ``tailBytes`` 同時給時，先取這個位置之後的部分，再只留最後那幾個 bytes。
	/// - Important: 不認得這個欄位的 daemon 會照沒給處理、回整段保留的輸出，而且
	///   ``ExecOutputResult/standardOutputRange`` 為 nil；接續讀取前先看它有沒有值。
	public let standardOutputOffset: Int?

	/// 標準錯誤從哪個位置開始回；規則同 ``standardOutputOffset``。
	public let standardErrorOffset: Int?

	/// 建立 execOutput 參數。
	/// - Parameters:
	///   - execID: 背景 exec 的 id。
	///   - tailBytes: 每條串流只回最後這麼多 bytes；nil＝全部。
	///   - standardOutputOffset: 標準輸出從哪個位置開始回；nil＝從保留的開頭。
	///   - standardErrorOffset: 標準錯誤從哪個位置開始回；nil＝從保留的開頭。
	public init(
		execID: String,
		tailBytes: Int? = nil,
		standardOutputOffset: Int? = nil,
		standardErrorOffset: Int? = nil
	) {
		self.execID = execID
		self.tailBytes = tailBytes
		self.standardOutputOffset = standardOutputOffset
		self.standardErrorOffset = standardErrorOffset
	}
}
