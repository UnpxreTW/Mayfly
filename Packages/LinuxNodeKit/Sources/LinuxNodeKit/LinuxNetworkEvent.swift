//
//  LinuxNodeKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

/// Linux 共享網路的狀態變化；daemon 每收到一則就寫一行紀錄。
public enum LinuxNetworkEvent: Sendable, Equatable {

	/// 第一次就緒，daemon 開始接 spawn。
	case ready(gateway: String)

	/// 一次嘗試失敗，之後會自動再試。
	case failed(reason: String, attempts: Int, retryIn: Duration)

	/// 就緒之後又失去；在跑的 guest 不動，新的 spawn 先不接。
	case lost(reason: String)

	/// 失去之後重新就緒，恢復接 spawn。
	case recovered(gateway: String)

	// MARK: Public

	/// 需要人注意的變化（失敗與失去）。
	public var isProblem: Bool {
		switch self {
		case .failed, .lost:
			true
		case .ready, .recovered:
			false
		}
	}
}

// MARK: - CustomStringConvertible

extension LinuxNetworkEvent: CustomStringConvertible {

	public var description: String {
		switch self {
		case let .ready(gateway):
			"linux network: ready (bridge \(gateway)), accepting spawns"
		case let .failed(reason, attempts, retryIn):
			"linux network: attempt \(attempts) failed: \(reason); retrying in \(retryIn)"
		case let .lost(reason):
			"linux network: no longer ready: \(reason); refusing new spawns until it recovers"
		case let .recovered(gateway):
			"linux network: recovered (bridge \(gateway)), accepting spawns again"
		}
	}
}
