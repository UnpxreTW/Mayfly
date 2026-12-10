//
//  MachineKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Foundation

/// guest bundle 的稽核 / 重建資訊，落地成 bundle 內的 `metadata.json`。
///
/// 固定 MAC 存這裡而非獨立檔：``MacGuestSpec/macAddress`` 是 `String?`、屬執行
/// 參數面，但對 CREATE 出來的 guest 它是烤進身份的固定值，需與 disk / aux 一起
/// 持久化才能跨重開機保住同一 DHCP lease。OS 版本與 ipsw sha256 純供稽核與
/// 「來源是否變動」判定、開機不需要。
///
/// **演進規則**：日後加欄位一律用 Optional 或給 decode 預設，否則舊 bundle 的
/// `metadata.json` 會在新版 decode 失敗（未知欄位則向後相容、會被忽略）。
public struct BundleMetadata: Codable, Sendable {

	/// 固定 locally-administered unicast MAC（第一個 byte 低 nibble 為 2/6/a/e）。
	/// 跨重開機保 DHCP lease、屬 guest 身份的一部分。
	public var macAddress: String

	/// 安裝來源的 OS build version（如 `VZMacOSRestoreImage.buildVersion`）。
	public var osBuildVersion: String

	/// 安裝來源的 OS 版本字串。
	public var osVersion: String

	/// 安裝所用 `.ipsw` 的 SHA256，供稽核與偵測來源變動。
	public var restoreImageSHA256: String

	/// 這份 bundle 是否為可拋複本（``MacGuestCloner`` clone 時標 `true`）。跨行程重開
	/// 的識別依據：``EphemeralBundle/load(from:)`` 驗此欄才鑄造、``GoldenBundle/load(from:)``
	/// 拒收帶標者——destroy 刪不到 golden 的型別閘門性質因此跨行程保留。Optional
	/// 依演進規則：舊 bundle 無此欄、decode 得 `nil`（＝非複本）。
	public var ephemeral: Bool?

	/// 可拋複本是從哪個 golden clone 出來的（clone 當下 golden bundle 的路徑）。``GoldenSealer``
	/// 封存時抄進來源紀錄的 base、並在升格後的 golden 上清掉。Optional 依演進規則：舊複本無此欄。
	public var clonedFrom: String?

	public init(
		macAddress: String,
		osBuildVersion: String,
		osVersion: String,
		restoreImageSHA256: String,
		ephemeral: Bool? = nil,
		clonedFrom: String? = nil
	) {
		self.macAddress = macAddress
		self.osBuildVersion = osBuildVersion
		self.osVersion = osVersion
		self.restoreImageSHA256 = restoreImageSHA256
		self.ephemeral = ephemeral
		self.clonedFrom = clonedFrom
	}
}
