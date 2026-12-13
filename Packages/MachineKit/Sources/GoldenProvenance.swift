//
//  MachineKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Foundation

/// golden 的來源紀錄，落地成 bundle 內的 `provenance.json`（``MacGuestBundleLayout/provenanceName``）。
///
/// ``GoldenSealer`` 封存時寫入：這顆 golden 從哪顆 clone 出來、何時封存、用哪支執行檔封存、
/// 烤製時用了哪些步驟檔。只供稽核與重烤對照，開機與 clone 都不讀它。
///
/// **演進規則**同 ``BundleMetadata``：日後加欄位一律用 Optional 或給 decode 預設。
public struct GoldenProvenance: Codable, Sendable, Equatable {

	/// 一個步驟檔的指紋。
	public struct Recipe: Codable, Sendable, Equatable {

		/// 檔名（不含目錄）。
		public var name: String

		/// 檔案內容的 SHA256（小寫 hex）。
		public var contentSHA256: String

		/// - Parameters:
		///   - name: 檔名（不含目錄）。
		///   - contentSHA256: 檔案內容的 SHA256（小寫 hex）。
		public init(name: String, contentSHA256: String) {
			self.name = name
			self.contentSHA256 = contentSHA256
		}
	}

	/// 讀寫 `provenance.json` 用的編碼器：日期 ISO 8601、鍵排序、縮排——給人讀、也給 diff 看。
	public static func makeEncoder() -> JSONEncoder {
		let encoder: JSONEncoder = .init()
		encoder.dateEncodingStrategy = .iso8601
		encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
		return encoder
	}

	/// 與 ``makeEncoder()`` 成對的解碼器。
	public static func makeDecoder() -> JSONDecoder {
		let decoder: JSONDecoder = .init()
		decoder.dateDecodingStrategy = .iso8601
		return decoder
	}

	/// base golden 的路徑（工作複本 clone 當下記下的 ``BundleMetadata/clonedFrom``）；
	/// 工作複本沒記（舊版 clone 出來的）時為 `nil`。
	public var base: String?

	/// 封存時間。
	public var sealedAt: Date

	/// 執行封存的那支執行檔的 SHA256（小寫 hex）；讀不到執行檔時為 `nil`。
	public var toolSHA256: String?

	/// 烤製用的步驟檔，依呼叫端給的順序。
	public var recipes: [Recipe]

	/// - Parameters:
	///   - base: base golden 的路徑。
	///   - sealedAt: 封存時間。
	///   - toolSHA256: 執行封存的執行檔的 SHA256。
	///   - recipes: 烤製用的步驟檔。
	public init(base: String?, sealedAt: Date, toolSHA256: String?, recipes: [Recipe]) {
		self.base = base
		self.sealedAt = sealedAt
		self.toolSHA256 = toolSHA256
		self.recipes = recipes
	}
}
