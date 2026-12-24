//
//  LinuxNodeKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Containerization
import Foundation
import NymphKit

/// 整個引擎共用的一顆容器網路；同一時間只有一顆供新容器使用，壞了才換新的。
///
/// **為何需要這層、而不是把來源網路直接交給 `ContainerManager`**：有兩件事在協定面
/// 接不到。其一是 MTU——`ContainerManager` 只呼叫 `Network` 協定的 `createInterface(_:)`，
/// 沒有 MTU 參數，不包一層就完全套不上（見 ``defaultMTU``）。其二是位址對照表——
/// `ContainerManager` 是 struct、以**值**持有它的 `network`，而 ``LinuxGuestEngine`` 每次
/// provision 各建一顆 manager；對照表若隨值複製，每顆 manager 只記得自己配過的那幾筆，
/// ``LinuxGuestControl`` 讀到的會是一張空表、`currentIP()` 恆為 `nil`。本型別是 class：
/// manager 複製的是參照，對照表於是真的跨 manager、
/// 跨 provision 共用。
///
/// 兩個容器不會配到同一個位址，也靠這裡：來源網路（``SharedVmnetNetwork``）是 struct，整支
/// daemon 只有本型別持有的這一份，配發與交還都在鎖內。
///
/// 用鎖護 class（非 actor）：`Network` 的要求是同步方法，actor isolated 方法無法滿足；
/// 鎖只護住對照表本身的同步存取、不跨 `await` 持鎖（比照 ``LinuxGuestControl`` 的既有作法）。
public final class LinuxContainerNetwork: Network, @unchecked Sendable {

	// MARK: Public

	/// 配發介面的失敗面。
	public enum AllocationError: Error {

		/// 來源網路既沒回傳介面、也沒擲錯。上游 `createInterface` 的簽名雖是 Optional，
		/// 正式實作（``SharedVmnetNetwork``）在配額用盡與 id 重複時都是**擲錯**、不回 `nil`；真收到
		/// `nil` 代表換上了語義不同的實作，此時必須擲錯而不是照傳——`nil` 一路上去會被
		/// `ContainerManager` 的 `if let` 靜默跳過，容器帶著 `networking: true` 開起來卻沒有
		/// 介面、沒有 DNS、也沒有任何錯誤。
		case interfaceUnavailable(containerID: String)
	}

	/// 容器介面 MTU。
	///
	/// **防的是什麼**：大封包在路徑上被靜默丟棄——交握與小回應一切正常，一抓大檔或大回應
	/// 就整條連線停住不動、最後逾時。症狀看起來像對端掛掉，最難歸因的一種網路故障。
	/// **為什麼是這個值**：路徑上某一段的 MTU 比來源小時，本該回來的 ICMP
	/// fragmentation-needed 常被中途的防火牆擋掉，來源永遠等不到「請縮小」的通知，於是一直
	/// 重送同樣過不去的大封包（PMTU 黑洞）。1400 落在常見隧道／VPN 封裝後的可用上限之內，
	/// 不必依賴那則 ICMP 能回得來。
	/// **代價**：每個封包少約 7% 酬載，同樣的資料量要多送幾個封包、吞吐略降——換掉的是
	/// 「只有大封包會壞」這種難以歸因的斷線。
	/// **佐證**：上游 `examples/sandboxy` 同樣把 vmnet 介面 MTU 由 1500 降到 1400，給的理由
	/// 也是避開會擋掉 ICMP fragmentation-needed 的網路上的 PMTU 黑洞。
	public static let defaultMTU: UInt32 = 1400

	/// 開一顆 vmnet 共享網路。
	///
	/// 每呼叫一次就是一張獨立的網路——各自的 `vmnet_network_ref`、各自的子網、各自一份位址
	/// 配發表——同一時間只該有一顆。故刻意做成顯式呼叫、不藏進 ``LinuxGuestEngine``
	/// 的 init：否則每建一顆引擎就會悄悄多開一張網路，容器散落在互不相通的子網裡，而那是個
	/// 要到兩個容器彼此連不到才會發現的錯。
	///
	/// - Important: 呼叫端是 ``LinuxNetworkProvider``——它替整個行程持有目前那一顆，壞了才換。要接網路的人
	///   拿 provider，不自己呼叫本方法。
	/// - Parameter mtu: 介面 MTU，預設 ``defaultMTU``。
	/// - Returns: 可交給 ``LinuxNetworkProvider`` 快取的共用網路。
	public static func vmnet(mtu: UInt32 = LinuxContainerNetwork.defaultMTU) throws -> LinuxContainerNetwork {
		let network: SharedVmnetNetwork = try .init()
		let anchor: VmnetAnchor = .init(network: network.handle, gateway: network.gatewayV4)
		return .init(allocator: network, anchor: anchor, mtu: mtu)
	}

	public func createInterface(_ containerID: String) throws -> (any Interface)? {
		try withLock {
			guard let interface: any Interface = try allocator.makeInterface(containerID, mtu: mtu) else {
				throw AllocationError.interfaceUnavailable(containerID: containerID)
			}
			addresses[containerID] = interface.ipv4Address.address.description
			return interface
		}
	}

	public func releaseInterface(_ containerID: String) throws {
		try withLock {
			// 先落掉紀錄再交還配額：交還若擲錯，留著一筆早已無效的位址只會讓上層回報
			// 一個不存在的 IP——寧可查無。
			addresses[containerID] = nil
			try allocator.discardInterface(containerID)
		}
	}

	// MARK: Internal

	/// - Parameters:
	///   - allocator: 實際配發位址的網路，正式路徑上是 ``SharedVmnetNetwork``、測試注入假物件。
	///   - anchor: 讓這張網路的 bridge 一直在的錨；nil＝這張網路沒有錨可起。
	///   - mtu: 介面 MTU。
	internal init(
		allocator: any ContainerInterfaceAllocating,
		anchor: (any LinuxNetworkAnchoring)? = nil,
		mtu: UInt32 = LinuxContainerNetwork.defaultMTU
	) {
		self.allocator = allocator
		self.anchor = anchor
		self.mtu = mtu
	}

	/// 讓這張網路的 bridge 一直在的錨；由 ``LinuxNetworkSupervisor`` 起與收。
	internal let anchor: (any LinuxNetworkAnchoring)?

	/// 這張網路現在讓不讓 guest 開機。
	internal enum GuestAdmission: Sendable {

		/// 沒有 ``LinuxNetworkSupervisor`` 看著（燒映像）：錨沒有起、開機前本來就沒有 bridge，一律可開。
		case unsupervised

		/// 有人看著，但還沒就緒、正在重起錨，或已被換掉：不可開。
		case closed

		/// 有人看著且已就緒：bridge 還在就可開。
		case open
	}

	/// 確認現在可以在這張網路上開 guest；guest 開機前呼叫。
	///
	/// 錨不在的時候開機會讓 bridge 重新建立，可能把正在跑的 macOS guest 打斷。spawn 進來時已經擋過一次，
	/// 但下載映像可能要好幾分鐘，期間錨可能失效、網路可能被換掉，故開機前再看一次。bridge 也當場看：等
	/// 定時查看發現時，guest 可能已經把它建回來了。
	/// - Throws: ``NymphError/networkNotReady(_:)``。
	internal func checkAcceptsGuests() throws {
		let isAccepting: Bool = switch withLock({ admission }) {
		case .unsupervised:
			true
		case .closed:
			false
		case .open:
			anchor?.isBridgeUp() != false
		}
		guard isAccepting else {
			throw NymphError.networkNotReady("the shared network stopped being ready while this guest was being prepared")
		}
	}

	/// 設定這張網路現在讓不讓 guest 開機；不影響已經在跑的容器。
	/// - Parameter admission: 新的狀態。
	internal func setGuestAdmission(_ admission: GuestAdmission) {
		withLock { self.admission = admission }
	}

	/// 確認這張網路真的配得出位址：配一個、立刻交還。
	/// - Throws: 來源網路配發或交還時擲出的錯誤。
	internal func checkAllocation() throws {
		let probe: String = "allocation-check"
		_ = try createInterface(probe)
		try releaseInterface(probe)
	}

	/// 查指定容器目前配到的 IPv4 位址（點分十進位、不含前綴長度）。
	///
	/// 位址在配發介面的當下記下，不向 guest 內部查詢——因此 boot 尚未完成時即可回報。
	/// - Parameter containerID: 容器 id。
	/// - Returns: 已配發的位址；未配發或已交還時回 `nil`。
	func ipv4Address(for containerID: String) -> String? {
		withLock { addresses[containerID] }
	}

	// MARK: Private

	private let lock: NSLock = .init()

	private var allocator: any ContainerInterfaceAllocating

	private let mtu: UInt32

	/// 容器 id → 已配發的 IPv4 位址（點分十進位）。
	private var addresses: [String: String] = [:]

	/// 現在讓不讓 guest 開機。
	private var admission: GuestAdmission = .unsupervised

	private func withLock<Result>(_ body: () throws -> Result) rethrows -> Result {
		lock.lock()
		defer { lock.unlock() }
		return try body()
	}
}
