//
//  LinuxNodeKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import ContainerizationExtras
import Dispatch
import Foundation
import vmnet
import XPC

/// 不接任何 VM 的 vmnet 介面，只為了讓共享網路的 bridge 一直在。
///
/// **沒有它會怎樣**：最後一台 Linux guest 停掉後，這張網路的 bridge 從 host 上消失，之後開的 macOS
/// guest 可能拿到同一個 bridge 名稱；下一台 Linux guest 開機時，系統把那個 bridge 當成舊的刪掉重建，
/// 正在跑的 macOS guest 當場斷線（`Can't assign requested address`）。錨讓網路上永遠有一個介面，
/// bridge 就不會消失。
///
/// 介面收到的封包一律不讀：它不代表任何主機，也沒有 IP。
internal final class VmnetAnchor: LinuxNetworkAnchoring, @unchecked Sendable {

	// MARK: Internal

	/// - Parameters:
	///   - network: 要留住 bridge 的那張網路。
	///   - gateway: host 端 bridge 的 IPv4 位址。
	internal init(network: VmnetNetworkHandle, gateway: IPv4Address) {
		self.network = network
		self.gateway = gateway
	}

	internal let gateway: IPv4Address

	internal func start() async throws {
		let (statuses, reporter): Completion = AsyncStream.makeStream()
		// 不強持有自己：排隊等到放棄都沒輪到的，連同它的網路一起放掉，不留到系統恢復。
		Self.control.async { [weak self] in
			guard
				let self,
				self.begin()
			else {
				reporter.finish()
				return
			}
			let description: xpc_object_t = xpc_dictionary_create(nil, nil, 0)
			xpc_dictionary_set_bool(description, vmnet_allocate_mac_address_key, true)
			interface = vmnet_interface_start_with_network(network.reference, description, events) { status, _ in
				reporter.yield(status)
				reporter.finish()
			}
			guard interface == nil else { return }
			// 沒拿到介面時原因仍可能由回報送來；短等一下，等不到就只能說是一般失敗。
			events.asyncAfter(deadline: .now() + Self.refusalDelay) {
				reporter.yield(.VMNET_FAILURE)
				reporter.finish()
			}
		}
		let status: vmnet_return_t? = await Self.first(of: statuses, within: Self.startLimit)
		guard status != .VMNET_SUCCESS else { return }
		// 不論逾時還是失敗，vmnet 可能都已交出一個介面、並一直留著它直到被要求收掉。這裡不等它收完：
		// 逾時多半是系統的網路服務卡住，等下去就報不出失敗。
		if abandon() { requestStop {} }
		guard let status else { throw LinuxNetworkFailure.anchorTimedOut(limit: Self.startLimit) }
		throw LinuxNetworkFailure.vmnet(step: .startAnchor, status: status)
	}

	internal func stop() async {
		// 還沒真的呼叫過 vmnet 就沒有東西要收。
		guard lock.withLock({ hasBegun }) else { return }
		let (statuses, reporter): Completion = AsyncStream.makeStream()
		requestStop {
			reporter.yield(.VMNET_SUCCESS)
			reporter.finish()
		}
		_ = await Self.first(of: statuses, within: Self.stopLimit)
	}

	internal func isBridgeUp() -> Bool? {
		HostInterface.current()?.contains { $0.isBridge(at: gateway) }
	}

	// MARK: Private

	/// 等 vmnet 回報一次結果用的串流與它的送出端。
	private typealias Completion = (
		stream: AsyncStream<vmnet_return_t>,
		continuation: AsyncStream<vmnet_return_t>.Continuation
	)

	/// 等錨介面起來的上限。
	private static let startLimit: Duration = .seconds(15)

	/// 沒拿到介面時，等 vmnet 說明原因的時間。
	private static let refusalDelay: DispatchTimeInterval = .seconds(1)

	/// 等錨介面收掉的上限；到了就不再等，之後的步驟不依賴它。
	private static let stopLimit: Duration = .seconds(5)

	/// 錨所在的網路。vmnet 要到介面起成功之後才自己保住網路（系統標頭所載），在那之前由
	/// 本物件持有；正在執行的 ``control`` 工作又持有本物件，網路因此至少活到那個工作做完。
	private let network: VmnetNetworkHandle

	/// 呼叫 vmnet 起與收的佇列，整個行程共用一條。
	///
	/// 共用一條，系統的網路服務卡住時才不會每重試一次就多卡住一條執行緒。
	///
	/// 起與收的呼叫都可能停在原地不返回；放在自己的佇列上，只卡住這裡，不卡住等結果的那一方。
	private static let control: DispatchQueue = .init(label: "mayfly.linux-network-anchor.control")

	/// vmnet 回報結果用的佇列；與 ``control`` 分開，那邊卡住時仍收得到回報。
	private let events: DispatchQueue = .init(label: "mayfly.linux-network-anchor.events")

	/// 護住 ``hasBegun`` 與 ``isAbandoned``。
	private let lock: NSLock = .init()

	/// 已經向 vmnet 要過介面、還沒收掉。
	private var hasBegun: Bool = false

	/// 起錨的那一方已經不等了；還在排隊的就不必再起。
	private var isAbandoned: Bool = false

	/// 目前起著的錨介面；只在 ``control`` 上讀寫。
	private var interface: interface_ref?

	/// 輪到自己起介面時先登記。
	/// - Returns: 已經沒有人在等時為 false，不要再起。
	private func begin() -> Bool {
		lock.withLock {
			guard !isAbandoned else { return false }
			hasBegun = true
			return true
		}
	}

	/// 不再等起錨的結果。
	/// - Returns: 已經向 vmnet 要過介面、需要收掉時為 true。
	private func abandon() -> Bool {
		lock.withLock {
			isAbandoned = true
			return hasBegun
		}
	}

	/// 排入一次收介面；沒有介面時直接算完成。
	/// - Parameter completion: 收完時呼叫一次。
	private func requestStop(completion: @escaping @Sendable () -> Void) {
		Self.control.async { [self] in
			lock.withLock { hasBegun = false }
			guard let held: interface_ref = interface else {
				completion()
				return
			}
			interface = nil
			let accepted: vmnet_return_t = vmnet_stop_interface(held, events) { _ in completion() }
			// 沒被受理就不會有回報。
			if accepted != .VMNET_SUCCESS { completion() }
		}
	}

	/// 等串流送出第一個值，最多等指定的時間。
	/// - Parameters:
	///   - statuses: vmnet 回報結果的串流。
	///   - limit: 等待上限。
	/// - Returns: 回報的狀態值；時限內沒有回報為 nil。
	private static func first(of statuses: AsyncStream<vmnet_return_t>, within limit: Duration) async -> vmnet_return_t? {
		await withTaskGroup(of: vmnet_return_t?.self) { group in
			group.addTask {
				for await status: vmnet_return_t in statuses {
					return status
				}
				return nil
			}
			group.addTask {
				// 被取消代表另一邊已經有結果，擲出的取消錯誤沒有用處。
				try? await Task.sleep(for: limit)
				return nil
			}
			defer { group.cancelAll() }
			return await group.next() ?? nil
		}
	}
}
