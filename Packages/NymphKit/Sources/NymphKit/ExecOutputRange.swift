//
//  NymphKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Foundation

// MARK: - ExecOutputRange

/// 一次取回的輸出在整條串流中的位置，以 byte 計、從 0 起算。
///
/// 要接著往後讀時，下一次的位置取 ``end``，不要拿回傳文字的長度去加：無法以 UTF-8 解碼的 byte 會換成
/// 替代字元，文字長度與原始 bytes 對不上。
public struct ExecOutputRange: Codable, Sendable, Equatable {

	/// 第一個 byte 的位置。大於要求的位置時，中間差的 bytes 沒有回傳。
	public let start: Int

	/// 最後一個 byte 的下一個位置。
	public let end: Int

	/// 建立一段輸出的位置。
	/// - Parameters:
	///   - start: 第一個 byte 的位置。
	///   - end: 最後一個 byte 的下一個位置。
	public init(start: Int, end: Int) {
		self.start = start
		self.end = end
	}
}
