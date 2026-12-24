//
//  LinuxNodeKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Dispatch
import Foundation

/// 把 Linux 共享網路備妥、看著它，並回答「現在能不能開新 guest」。
///
/// **為何兩種 guest 都要等**：Linux 網路的 bridge 不在時，macOS guest 會拿走它的名稱，之後第一台
/// Linux guest 開機就把那台 macOS guest 的網路拆掉（見 ``VmnetAnchor``）。只有 bridge 先在、之後一直在，
/// 兩種 guest 才互不影響，所以就緒之前 macOS 與 Linux 的 spawn 都不接。
///
/// **就緒**要四件事都成立：網路建成、錨介面回報成功、host 上看得到這個子網的 bridge、位址配得出來。
///
/// **失去就緒**靠定時看 bridge：vmnet 介面的事件只有「有封包可讀」一種，沒有中斷或 bridge 消失的通知。
/// 期間在跑的 guest 一律不動，只是不接新的；先在原來的網路上重起錨，不成才換一張新的網路。
///
/// 任何失敗都會自動再試，不需要重啟 daemon。
public actor LinuxNetworkSupervisor {

	// MARK: Public

	/// - Parameters:
	///   - provider: 共享網路的持有者，與 Linux 引擎用同一個。
	///   - mode: 網路模式；不接網路時沒有東西要備妥，恆為就緒。
	///   - report: 狀態變化的去處。
	public init(
		provider: LinuxNetworkProvider,
		mode: LinuxNetworkMode,
		report: @escaping @Sendable (LinuxNetworkEvent) -> Void
	) {
		self.init(
			provider: provider,
			mode: mode,
			policy: .init(),
			now: { Date() },
			sleep: { try await Task.sleep(for: $0) },
			report: report
		)
	}

	/// 備妥網路並一直看著它，直到所在的 Task 被取消。
	public func run() async {
		// 唯一會擲出來的是等待被取消，那就是要停下的意思。
		try? await superviseUntilCancelled()
	}

	/// 現在為什麼不能開新 guest。
	/// - Returns: 給呼叫端看的原因，失敗過的另帶已試次數、等待重試時再帶下次重試時間；可以開時為 nil。
	public func refusalReason() -> String? {
		let prefix: String = "the shared network for guests is not ready"
		switch phase {
		case .notNeeded:
			return nil
		case let .ready(anchor):
			// 定時查看有間隔，故每次都當場再看一眼。放行之後 bridge 才消失的，這裡擋不到。
			guard anchor.isBridgeUp() == false else { return nil }
			return "\(prefix): \(LinuxNetworkFailure.bridgeLost(gateway: anchor.gateway)); recovering"
		case .preparing:
			guard let lastFailure else { return "\(prefix): still starting, first attempt in progress" }
			return "\(prefix): \(lastFailure); \(failures) failed attempt(s), retrying now"
		case let .waiting(nextAttempt):
			let time: String = nextAttempt.formatted(.iso8601)
			return "\(prefix): \(lastFailure ?? "unknown"); \(failures) failed attempt(s), next retry at \(time)"
		}
	}

	// MARK: Internal

	/// 間隔與時間都由外面給的形，供測試注入。
	/// - Parameters:
	///   - provider: 共享網路的持有者。
	///   - mode: 網路模式。
	///   - policy: 重試與查看的間隔。
	///   - now: 取現在時刻，用來算下次重試的時間。
	///   - sleep: 等一段時間；擲錯代表不必再跑。
	///   - report: 狀態變化的去處。
	internal init(
		provider: LinuxNetworkProvider,
		mode: LinuxNetworkMode,
		policy: LinuxNetworkRetryPolicy,
		now: @escaping @Sendable () -> Date,
		sleep: @escaping @Sendable (Duration) async throws -> Void,
		report: @escaping @Sendable (LinuxNetworkEvent) -> Void
	) {
		self.provider = provider
		self.policy = policy
		self.now = now
		self.sleep = sleep
		self.report = report
		phase = mode == .disabled ? .notNeeded : .preparing
		provider.requireSupervision()
	}

	// MARK: Private

	/// 目前走到哪一步。
	private enum Phase {

		/// 不接網路，沒有東西要等。
		case notNeeded

		/// 正在試。
		case preparing

		/// 上一次沒成，等到這個時刻再試。
		case waiting(nextAttempt: Date)

		/// 就緒，並看著這個錨的 bridge。
		case ready(anchor: any LinuxNetworkAnchoring)
	}

	/// 共享網路的持有者。
	private let provider: LinuxNetworkProvider

	/// 重試與查看的間隔。
	private let policy: LinuxNetworkRetryPolicy

	/// 取現在時刻。
	private let now: @Sendable () -> Date

	/// 等一段時間。
	private let sleep: @Sendable (Duration) async throws -> Void

	/// 狀態變化的去處。
	private let report: @Sendable (LinuxNetworkEvent) -> Void

	/// 建網路用的佇列。
	private let creation: DispatchQueue = .init(label: "mayfly.linux-network-creation")

	/// 目前走到哪一步；spawn 接不接照它判。
	private var phase: Phase

	/// 這一輪連續失敗的次數；就緒時歸零。
	private var failures: Int = 0

	/// 最近一次沒就緒的原因；就緒時清掉。
	private var lastFailure: String?

	/// 曾經就緒過：再次就緒要報「恢復」。
	private var hasBeenReady: Bool = false

	/// 主迴圈：沒就緒就試，就緒了就定時看 bridge。
	/// - Throws: 等待被取消。
	private func superviseUntilCancelled() async throws {
		while true {
			switch phase {
			case .notNeeded:
				return
			case .preparing:
				try await attempt()
			case .waiting:
				try await sleep(policy.delay(afterFailures: failures))
				phase = .preparing
			case let .ready(anchor):
				try await sleep(policy.monitorInterval)
				guard anchor.isBridgeUp() == false else { continue }
				let reason: String = LinuxNetworkFailure.bridgeLost(gateway: anchor.gateway).description
				lastFailure = reason
				phase = .preparing
				report(.lost(reason: reason))
			}
		}
	}

	/// 試一次，並把結果記進狀態與紀錄。
	/// - Throws: 等待被取消；備妥失敗不擲，記下來等下一次。
	private func attempt() async throws {
		var network: LinuxContainerNetwork?
		do {
			network = try await makeNetwork()
			// 錨重起完成之前，已過了 spawn 那一關、還在下載映像的 guest 也不能在這張網路上開機。
			network?.setGuestAdmission(.closed)
			let anchor: any LinuxNetworkAnchoring = try await prepare(network)
			network?.setGuestAdmission(.open)
			phase = .ready(anchor: anchor)
			failures = 0
			lastFailure = nil
			let gateway: String = anchor.gateway.description
			report(hasBeenReady ? .recovered(gateway: gateway) : .ready(gateway: gateway))
			hasBeenReady = true
		} catch let error as CancellationError {
			throw error
		} catch {
			// 這張網路不再重用：下一次從頭建，壞在網路本身時才有機會好。還接在上面的 guest 各自持有它，
			// 不受影響。
			if let network {
				provider.discard(network)
				await network.anchor?.stop()
			}
			failures += 1
			let reason: String = .init(describing: error)
			lastFailure = reason
			let delay: Duration = policy.delay(afterFailures: failures)
			phase = .waiting(nextAttempt: now().addingTimeInterval(delay / .seconds(1)))
			report(.failed(reason: reason, attempts: failures, retryIn: delay))
		}
	}

	/// 取網路，還沒有就建。
	///
	/// 建網路會同步等系統的網路服務回應，故移到自己的佇列上：它卡住時本 actor 仍答得出為何不能 spawn。
	/// - Returns: provider 目前那張網路。
	private func makeNetwork() async throws -> LinuxContainerNetwork? {
		try await withCheckedThrowingContinuation { continuation in
			creation.async { [provider] in
				continuation.resume(with: Result { try provider.network() })
			}
		}
	}

	/// 在一張網路上逐項確認就緒的條件。
	/// - Parameter network: 已建成的網路。
	/// - Returns: 起好的錨。
	/// - Throws: 第一個不成立的條件。
	private func prepare(_ network: LinuxContainerNetwork?) async throws -> any LinuxNetworkAnchoring {
		guard
			let network,
			let anchor: any LinuxNetworkAnchoring = network.anchor
		else { throw LinuxNetworkFailure.anchorUnsupported }
		// 失去之後重來的情況：舊的錨已經留不住 bridge，收掉再起。第一次來時還沒有錨，這一步不做事。
		await anchor.stop()
		try await anchor.start()
		try await waitForBridge(of: anchor)
		try network.checkAllocation()
		return anchor
	}

	/// 等 bridge 在 host 上出現。
	/// - Parameter anchor: 剛起好的錨。
	/// - Throws: 看了上限次數仍沒有時擲 ``LinuxNetworkFailure/bridgeMissing(gateway:)``。
	private func waitForBridge(of anchor: any LinuxNetworkAnchoring) async throws {
		for _ in 0 ..< policy.bridgePollLimit {
			if anchor.isBridgeUp() == true { return }
			try await sleep(policy.bridgePollInterval)
		}
		guard anchor.isBridgeUp() == true else { throw LinuxNetworkFailure.bridgeMissing(gateway: anchor.gateway) }
	}
}
