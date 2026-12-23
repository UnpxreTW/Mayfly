//
//  LinuxNodeKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import ContainerizationExtras

/// 讓一張 Linux 共享網路的 bridge 一直留在 host 上的錨。
///
/// 抽成協定是為了讓 ``LinuxNetworkSupervisor`` 的就緒與重試能以假物件測；正式實作是 ``VmnetAnchor``。
internal protocol LinuxNetworkAnchoring: Sendable {

	/// host 端 bridge 的 IPv4 位址，用來認出 bridge、也寫進錯誤訊息。
	var gateway: IPv4Address { get }

	/// 起錨介面，回報成功才返回。
	/// - Throws: ``LinuxNetworkFailure``。
	func start() async throws

	/// 收掉錨介面；沒起過時不做事。
	func stop() async

	/// host 上現在有沒有這張網路的 bridge。
	/// - Returns: 讀不到 host 的介面清單時為 nil——那不代表 bridge 不在。
	func isBridgeUp() -> Bool?
}
