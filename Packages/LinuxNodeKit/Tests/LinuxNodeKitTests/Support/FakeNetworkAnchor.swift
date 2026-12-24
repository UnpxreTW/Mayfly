//
//  LinuxNodeKitTests
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import ContainerizationExtras
@testable import LinuxNodeKit

/// 假錨：照預備好的結果回報起動成敗，bridge 在不在由測試決定。
internal final class FakeNetworkAnchor: LinuxNetworkAnchoring {

	/// - Parameters:
	///   - gateway: bridge 的位址。
	///   - startFailures: 依序給每次起動的結果；nil＝成功，用完之後都成功。
	///   - bridgeFollowsStart: 起動成功時 bridge 是否跟著出現。
	internal init(
		gateway: IPv4Address = .init(0xC0A8_4001),
		startFailures: [LinuxNetworkFailure?] = [],
		bridgeFollowsStart: Bool = true
	) {
		self.gateway = gateway
		self.bridgeFollowsStart = bridgeFollowsStart
		state = .init(State(startFailures: startFailures))
	}

	internal struct State {

		internal var startFailures: [LinuxNetworkFailure?]

		/// bridge 在不在；nil＝讀不到。
		internal var bridgeUp: Bool? = false

		/// 每次起動前先做的事。
		internal var onStart: (@Sendable () async -> Void)?

		/// 起與收的呼叫序。
		internal var calls: [String] = []
	}

	internal let gateway: IPv4Address

	internal let state: Locked<State>

	internal func start() async throws {
		await state.current.onStart?()
		try state.withLock { state in
			state.calls.append("start")
			let failure: LinuxNetworkFailure? = state.startFailures.isEmpty ? nil : state.startFailures.removeFirst()
			if let failure { throw failure }
			state.bridgeUp = bridgeFollowsStart
		}
	}

	internal func stop() async {
		state.withLock { $0.calls.append("stop") }
	}

	internal func isBridgeUp() -> Bool? {
		state.current.bridgeUp
	}

	private let bridgeFollowsStart: Bool
}
