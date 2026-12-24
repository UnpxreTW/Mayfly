//
//  LinuxNodeKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

/// Linux 共享網路備妥失敗後多久再試、就緒後多久看一次。
///
/// 先密後疏：開機當下的失敗多半幾秒內就會好，連試幾次能早點開始服務；一直不好的多半要人處理，
/// 之後固定用較長的間隔試，不洗版紀錄也不放棄。
internal struct LinuxNetworkRetryPolicy: Sendable {

	/// 前幾次失敗用短間隔。
	internal var quickRetryCount: Int = 5

	/// 短間隔。
	internal var quickRetryInterval: Duration = .seconds(2)

	/// 短間隔用完之後的固定間隔。
	internal var steadyRetryInterval: Duration = .seconds(60)

	/// 就緒後多久看一次 bridge 還在不在。
	internal var monitorInterval: Duration = .seconds(5)

	/// 錨起來之後，多久看一次 bridge 出現了沒。
	internal var bridgePollInterval: Duration = .milliseconds(250)

	/// 等 bridge 出現最多看幾次。
	internal var bridgePollLimit: Int = 40

	/// 第幾次失敗之後該等多久。
	/// - Parameter failures: 到目前為止連續失敗的次數。
	/// - Returns: 下一次重試前的間隔。
	internal func delay(afterFailures failures: Int) -> Duration {
		failures <= quickRetryCount ? quickRetryInterval : steadyRetryInterval
	}
}
