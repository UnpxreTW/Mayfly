//
//  LinuxNodeKitTests
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import LinuxNodeKit
import NymphKit
import Testing

// MARK: - LinuxNetworkSupervisorTests

private final class LinuxNetworkSupervisorTests {

	/// 四個條件都成立才就緒：之前一律回絕，之後放行，紀錄只有一行就緒。
	@Test
	private func `refuses until the network is ready and then accepts`() async {
		let harness: SupervisorHarness = .init()
		let before: String? = await harness.supervisor.refusalReason()
		#expect(before?.contains("first attempt in progress") == true)
		await harness.run()
		#expect(await harness.supervisor.refusalReason() == nil)
		#expect(harness.events.current == [.ready(gateway: "192.168.64.1")])
		#expect(harness.sleeps.current == [harness.policy.monitorInterval])
	}

	/// 第一次失敗、第二次成功：中間那段回絕要帶原因、次數、下次時間；重試用的是新的網路。
	@Test
	private func `recovers from a failed first attempt by itself`() async throws {
		let failure: LinuxNetworkFailure = .vmnet(step: .startAnchor, status: .VMNET_SHARING_SERVICE_BUSY)
		let harness: SupervisorHarness = .init(anchor: .init(startFailures: [failure]))
		await harness.run(steps: [{}])
		let refusal: String = try #require(harness.refusals.current.first ?? nil)
		#expect(refusal.contains("vmnet status 1009"))
		#expect(refusal.contains("VMNET_SHARING_SERVICE_BUSY: a conflicting sharing service is in use"))
		#expect(refusal.contains("1 failed attempt(s)"))
		#expect(refusal.contains("next retry at 2001-09-09T01:46:42Z"))
		#expect(await harness.supervisor.refusalReason() == nil)
		#expect(harness.networksBuilt.current == 2)
		#expect(harness.events.current == [
			.failed(reason: failure.description, attempts: 1, retryIn: .seconds(2)),
			.ready(gateway: "192.168.64.1"),
		])
	}

	/// 一直失敗：先密後疏地試、不放棄，回絕訊息的次數跟著走。
	@Test
	private func `keeps retrying with short then long intervals`() async throws {
		let failures: [LinuxNetworkFailure?] = .init(
			repeating: .vmnet(step: .startAnchor, status: .VMNET_NOT_AUTHORIZED),
			count: 8
		)
		let harness: SupervisorHarness = .init(anchor: .init(startFailures: failures))
		await harness.run(steps: .init(repeating: {}, count: 6))
		#expect(harness.sleeps.current == .init(repeating: .seconds(2), count: 5) + [.seconds(60), .seconds(60)])
		let refusal: String = try #require(await harness.supervisor.refusalReason())
		#expect(refusal.contains("7 failed attempt(s), next retry at 2001-09-09T01:47:40Z"))
		#expect(refusal.contains("1010"))
	}

	/// 網路本身建不起來也走同一套重試。
	@Test
	private func `retries when the network cannot be created`() async throws {
		let failure: LinuxNetworkFailure = .vmnet(step: .createNetwork, status: .VMNET_FAILURE)
		let harness: SupervisorHarness = .init(createFailures: [failure])
		await harness.run(steps: [{}])
		let refusal: String = try #require(harness.refusals.current.first ?? nil)
		#expect(refusal.contains("could not create the vmnet network: vmnet status 1001"))
		#expect(await harness.supervisor.refusalReason() == nil)
	}

	/// 錨回報成功但 host 上沒有 bridge：不算就緒，錨要收掉。
	@Test
	private func `is not ready while the bridge is missing`() async throws {
		let harness: SupervisorHarness = .init(anchor: .init(bridgeFollowsStart: false))
		await harness.run(steps: .init(repeating: {}, count: harness.policy.bridgePollLimit))
		let refusal: String = try #require(await harness.supervisor.refusalReason())
		#expect(refusal.contains("no bridge with address 192.168.64.1 appeared"))
		#expect(harness.anchor.state.current.calls == ["stop", "start", "stop"])
	}

	/// 位址配不出來：不算就緒。
	@Test
	private func `is not ready while no address can be allocated`() async {
		let harness: SupervisorHarness = .init(addresses: [])
		await harness.run()
		#expect(await harness.supervisor.refusalReason() != nil)
		#expect(!harness.events.current.isEmpty && !harness.events.current.contains { !$0.isProblem })
	}

	/// 確認配發用的位址要還回去：只有一個位址的網路，就緒後 guest 仍配得到。
	@Test
	private func `returns the address used for the check`() async throws {
		let harness: SupervisorHarness = .init(addresses: ["192.168.64.2/24"])
		await harness.run()
		let network: LinuxContainerNetwork = try #require(try harness.provider.network())
		#expect(try network.createInterface("guest") != nil)
	}

	/// 就緒後 bridge 不見：回絕並說明原因，在原來的網路上重起錨，好了自動恢復。
	@Test
	private func `refuses after losing the bridge and recovers on the same network`() async {
		let harness: SupervisorHarness = .init()
		let anchor: FakeNetworkAnchor = harness.anchor
		let supervisor: LinuxNetworkSupervisor = harness.supervisor
		let whileStarting: Locked<[String?]> = .init([])
		anchor.state.withLock {
			$0.onStart = {
				let refusal: String? = await supervisor.refusalReason()
				whileStarting.withLock { $0.append(refusal) }
			}
		}
		await harness.run(steps: [
			{ anchor.state.withLock { $0.bridgeUp = false } },
			{
				anchor.state.withLock {
					$0.bridgeUp = false
					$0.startFailures = [.anchorTimedOut(limit: .seconds(15))]
				}
			},
			{},
		])
		let lost: String = LinuxNetworkFailure.bridgeLost(gateway: anchor.gateway).description
		let failed: String = LinuxNetworkFailure.anchorTimedOut(limit: .seconds(15)).description
		#expect(harness.events.current == [
			.ready(gateway: "192.168.64.1"),
			.lost(reason: lost),
			.recovered(gateway: "192.168.64.1"),
			.lost(reason: lost),
			.failed(reason: failed, attempts: 1, retryIn: .seconds(2)),
			.recovered(gateway: "192.168.64.1"),
		])
		#expect(lost == "the bridge with address 192.168.64.1 disappeared from the host")
		#expect(failed == "vmnet did not report a result for the anchor interface within 15.0 seconds")
		// 就地重起錨的途中也回絕，並說得出是 bridge 不見。
		#expect(whileStarting.current.count == 4)
		#expect((whileStarting.current[1] ?? "").contains(lost))
		// 第一次失去就地恢復、沿用同一張網路；第二次重起錨失敗，才換一張。
		#expect(harness.networksBuilt.current == 2)
		#expect((harness.refusals.current[2] ?? "").contains(failed))
		#expect(await harness.supervisor.refusalReason() == nil)
	}

	/// 就緒後 bridge 剛消失、還沒輪到定時查看：spawn 當場就回絕。
	@Test
	private func `refuses as soon as the bridge is gone`() async {
		let harness: SupervisorHarness = .init()
		await harness.run()
		#expect(await harness.supervisor.refusalReason() == nil)
		harness.anchor.state.withLock { $0.bridgeUp = false }
		#expect(await harness.supervisor.refusalReason()?.contains("disappeared from the host") == true)
	}

	/// 讀不到 host 的介面清單不等於 bridge 不在：照常接，也不去動健康的錨。
	@Test
	private func `keeps serving when host interfaces cannot be read`() async {
		let harness: SupervisorHarness = .init()
		let anchor: FakeNetworkAnchor = harness.anchor
		await harness.run(steps: [{ anchor.state.withLock { $0.bridgeUp = nil } }])
		#expect(await harness.supervisor.refusalReason() == nil)
		#expect(harness.events.current == [.ready(gateway: "192.168.64.1")])
		#expect(anchor.state.current.calls == ["stop", "start"])
	}

	/// 系統卡住、建網路的呼叫一直不返回：詢問仍當場得到回絕，不會跟著卡住。
	@Test
	private func `still answers while creating the network is stuck`() async {
		let (entered, reporter): (AsyncStream<Void>, AsyncStream<Void>.Continuation) = AsyncStream.makeStream()
		let release: DispatchSemaphore = .init(value: 0)
		let waited: Locked<DispatchTimeoutResult?> = .init(nil)
		// 上限只為了讓壞掉的實作以斷言失敗收場，而不是卡死整個測試。
		let harness: SupervisorHarness = .init(beforeCreate: {
			reporter.yield()
			let result: DispatchTimeoutResult = release.wait(timeout: .now() + 5)
			waited.withLock { $0 = result }
		})
		let running: Task<Void, Never> = .init { await harness.supervisor.run() }
		var iterator: AsyncStream<Void>.Iterator = entered.makeAsyncIterator()
		_ = await iterator.next()
		let refusal: String? = await harness.supervisor.refusalReason()
		#expect(refusal?.contains("first attempt in progress") == true)
		release.signal()
		await running.value
		// 沒有等到逾時，代表詢問在建網路返回之前就答完了。
		#expect(waited.current == .success)
		#expect(await harness.supervisor.refusalReason() == nil)
	}

	/// 錨重起期間，已經過了 spawn 那一關的 guest 不能在這張網路上開機；重起好才可以。
	@Test
	private func `guests cannot boot while the anchor is being restarted`() async throws {
		let harness: SupervisorHarness = .init()
		let anchor: FakeNetworkAnchor = harness.anchor
		await harness.run()
		let network: LinuxContainerNetwork = try #require(try harness.provider.network())
		#expect(throws: Never.self) { try network.checkAcceptsGuests() }
		let refusedWhileStarting: Locked<Bool> = .init(false)
		anchor.state.withLock {
			$0.bridgeUp = false
			$0.onStart = {
				// 讓 bridge 看起來在：回絕只能來自「還在重起」，不是來自看不到 bridge。
				anchor.state.withLock { $0.bridgeUp = true }
				let refused: Bool = (try? network.checkAcceptsGuests()) == nil
				refusedWhileStarting.withLock { $0 = refused }
			}
		}
		await harness.run(steps: [{}])
		#expect(refusedWhileStarting.current)
		#expect(throws: Never.self) { try network.checkAcceptsGuests() }
	}

	/// bridge 剛消失、還沒輪到定時查看：準備好的 guest 也不能開機把 bridge 建回來。
	@Test
	private func `guests cannot boot once the bridge is gone`() async throws {
		let harness: SupervisorHarness = .init()
		await harness.run()
		let network: LinuxContainerNetwork = try #require(try harness.provider.network())
		harness.anchor.state.withLock { $0.bridgeUp = false }
		#expect(throws: NymphError.self) { try network.checkAcceptsGuests() }
	}

	/// 有人看著時，別處先建出來的網路在確認就緒之前不讓 guest 開機。
	@Test
	private func `a network built outside the supervisor is closed until ready`() async throws {
		let harness: SupervisorHarness = .init()
		harness.anchor.state.withLock { $0.bridgeUp = true }
		let network: LinuxContainerNetwork = try #require(try harness.provider.network())
		#expect(throws: NymphError.self) { try network.checkAcceptsGuests() }
		await harness.run()
		#expect(throws: Never.self) { try network.checkAcceptsGuests() }
	}

	/// 不接網路：沒有東西要等，一開始就能開，也不碰網路。
	@Test
	private func `is ready at once when linux guests have no network`() async {
		let harness: SupervisorHarness = .init(mode: .disabled)
		#expect(await harness.supervisor.refusalReason() == nil)
		await harness.run()
		#expect(await harness.supervisor.refusalReason() == nil)
		#expect(harness.networksBuilt.current == 0)
		#expect(harness.events.current.isEmpty)
	}
}

// MARK: - SupervisorHarness

/// 把 supervisor 接上假網路、假錨與假的等待，讓整個迴圈照固定次序跑完。
///
/// 每次等待記下間隔與當下的回絕原因，再跑測試給的那一步；步驟用完就擲取消、讓迴圈停下。
private final class SupervisorHarness {

	/// - Parameters:
	///   - mode: 網路模式。
	///   - anchor: 每張網路共用的假錨。
	///   - addresses: 每張網路可配的位址。
	///   - createFailures: 依序讓前幾次建網路失敗。
	///   - beforeCreate: 每次建網路時先做的事，可以停住不返回。
	internal init(
		mode: LinuxNetworkMode = .vmnet,
		anchor: FakeNetworkAnchor = .init(),
		addresses: [String] = ["192.168.64.2/24", "192.168.64.3/24"],
		createFailures: [LinuxNetworkFailure] = [],
		beforeCreate: @escaping @Sendable () -> Void = {}
	) {
		let networksBuilt: Locked<Int> = .init(0)
		let pendingFailures: Locked<[LinuxNetworkFailure]> = .init(createFailures)
		let events: Locked<[LinuxNetworkEvent]> = .init([])
		let onSleep: Locked<@Sendable (Duration) async throws -> Void> = .init { _ in throw CancellationError() }
		self.networksBuilt = networksBuilt
		self.events = events
		self.onSleep = onSleep
		self.anchor = anchor
		provider = .init(factory: {
			beforeCreate()
			if let failure: LinuxNetworkFailure = pendingFailures.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
				throw failure
			}
			networksBuilt.withLock { $0 += 1 }
			return LinuxContainerNetwork(allocator: FakeInterfaceAllocator(addresses: addresses), anchor: anchor)
		})
		supervisor = .init(
			provider: provider,
			mode: mode,
			policy: policy,
			now: { Date(timeIntervalSince1970: 1_000_000_000) },
			sleep: { try await onSleep.current($0) },
			report: { event in events.withLock { $0.append(event) } }
		)
	}

	internal let policy: LinuxNetworkRetryPolicy = .init()

	internal let anchor: FakeNetworkAnchor

	internal let provider: LinuxNetworkProvider

	internal let supervisor: LinuxNetworkSupervisor

	/// 建過幾張網路。
	internal let networksBuilt: Locked<Int>

	internal let events: Locked<[LinuxNetworkEvent]>

	/// 每次等待的間隔。
	internal let sleeps: Locked<[Duration]> = .init([])

	/// 每次等待當下的回絕原因。
	internal let refusals: Locked<[String?]> = .init([])

	/// 跑 supervisor，直到步驟用完。
	/// - Parameter steps: 第 n 次等待時要做的事。
	internal func run(steps: [@Sendable () -> Void] = []) async {
		let remaining: Locked<[@Sendable () -> Void]> = .init(steps)
		let sleeps: Locked<[Duration]> = sleeps
		let refusals: Locked<[String?]> = refusals
		let supervisor: LinuxNetworkSupervisor = supervisor
		onSleep.withLock {
			$0 = { duration in
				sleeps.withLock { $0.append(duration) }
				let refusal: String? = await supervisor.refusalReason()
				refusals.withLock { $0.append(refusal) }
				let step: (@Sendable () -> Void)? = remaining.withLock { $0.isEmpty ? nil : $0.removeFirst() }
				guard let step else { throw CancellationError() }
				step()
			}
		}
		await supervisor.run()
	}

	/// 等待時要做的事；由 ``run(steps:)`` 換上。
	private let onSleep: Locked<@Sendable (Duration) async throws -> Void>
}
