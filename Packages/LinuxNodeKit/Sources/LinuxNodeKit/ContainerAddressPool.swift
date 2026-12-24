//
//  LinuxNodeKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import ContainerizationError
import ContainerizationExtras

/// 一個子網裡可配給容器的位址：配發、交還、記住誰拿了哪一個。
///
/// 可配範圍從 gateway 的下一個位址開始，網路位址、gateway、廣播位址都不在內。這個子網的 vmnet
/// DHCP 由 ``SharedVmnetNetwork`` 關掉，沒有第二個配發者；macOS guest 接的是系統的 NAT 網路、另一個
/// 子網，兩邊不會配到同一個位址。
///
/// 交還的位址排到隊尾、不立刻重用：剛收掉的 guest 若還有封包或 ARP 紀錄留在網路上，馬上把同一個
/// 位址發給下一台會讓兩台混在一起。
internal struct ContainerAddressPool: Sendable {

	// MARK: Internal

	/// - Parameters:
	///   - subnet: 可配的 IPv4 子網。
	///   - prefixV6: 可配的 IPv6 前綴；nil＝只配 IPv4。
	/// - Throws: 子網小到沒有位址可配時擲 ``LinuxNetworkFailure/subnetTooSmall(subnet:)``。
	internal init(subnet: CIDRv4, prefixV6: CIDRv6?) throws {
		let lower: UInt32 = subnet.lower.value
		let upper: UInt32 = subnet.upper.value
		guard upper - lower > Self.firstOffset else { throw LinuxNetworkFailure.subnetTooSmall(subnet: subnet.description) }
		let size: UInt32 = upper - lower - Self.firstOffset
		self.subnet = subnet
		self.prefixV6 = prefixV6
		addressesV4 = try UInt32.rotatingAllocator(lower: lower + Self.firstOffset, size: size)
		// IPv6 前綴遠比 IPv4 子網大，配同樣數量就夠；數字是主機部分、與 IPv4 那邊各配各的。
		addressesV6 = try prefixV6.map { _ in try UInt32.rotatingAllocator(lower: Self.firstOffset, size: size) }
	}

	/// 一個容器配到的位址。
	internal struct Allocation: Sendable, Equatable {

		/// IPv4 位址與前綴長度。
		internal let ipv4: CIDRv4

		/// IPv6 位址與前綴長度；網路沒有 IPv6 前綴時為 nil。
		internal let ipv6: CIDRv6?
	}

	/// 配一組位址給指定容器。
	/// - Parameter containerID: 容器 id。
	/// - Returns: 配到的位址。
	/// - Throws: 同一 id 已配過，或位址用盡。
	internal mutating func allocate(_ containerID: String) throws -> Allocation {
		guard issued[containerID] == nil else {
			throw ContainerizationError(.exists, message: "address for container \(containerID) already exists")
		}
		let hostV4: UInt32 = try addressesV4.allocate()
		do {
			let hostV6: UInt32? = try addressesV6?.allocate()
			let allocation: Allocation = try makeAllocation(hostV4: hostV4, hostV6: hostV6)
			issued[containerID] = Issued(hostV4: hostV4, hostV6: hostV6)
			return allocation
		} catch {
			// 兩個位址要嘛都配到、要嘛都不配。剛配到的一定交還得回去；要讓呼叫端看到的是原本的錯。
			try? addressesV4.release(hostV4)
			throw error
		}
	}

	/// 交還指定容器的位址；沒配過或已交還時不做事。
	/// - Parameter containerID: 容器 id。
	internal mutating func release(_ containerID: String) throws {
		guard let entry: Issued = issued.removeValue(forKey: containerID) else { return }
		try addressesV4.release(entry.hostV4)
		if let hostV6: UInt32 = entry.hostV6 {
			try addressesV6?.release(hostV6)
		}
	}

	// MARK: Private

	/// 已配出去的一筆，交還時照這兩個數字放回。
	private struct Issued {

		/// 完整的 IPv4 位址值。
		internal let hostV4: UInt32

		/// IPv6 位址的主機部分。
		internal let hostV6: UInt32?
	}

	/// 第一個可配位址離子網起點多遠：0 是網路位址、1 是 gateway。
	private static let firstOffset: UInt32 = 2

	/// 可配的 IPv4 子網。
	private let subnet: CIDRv4

	/// 可配的 IPv6 前綴；nil＝只配 IPv4。
	private let prefixV6: CIDRv6?

	/// IPv4 配發器；配出來的是完整位址值。
	private let addressesV4: any AddressAllocator<UInt32>

	/// IPv6 配發器；配出來的是主機部分，nil＝不配 IPv6。
	private let addressesV6: (any AddressAllocator<UInt32>)?

	/// 容器 id → 配給它的位址。
	private var issued: [String: Issued] = [:]

	/// 把配到的數字組成位址。
	/// - Parameters:
	///   - hostV4: 完整的 IPv4 位址值。
	///   - hostV6: IPv6 位址的主機部分。
	/// - Returns: 帶前綴長度的位址。
	private func makeAllocation(hostV4: UInt32, hostV6: UInt32?) throws -> Allocation {
		let ipv4: CIDRv4 = try .init(IPv4Address(hostV4), prefix: subnet.prefix)
		guard
			let prefixV6,
			let hostV6
		else { return Allocation(ipv4: ipv4, ipv6: nil) }
		let network: UInt128 = prefixV6.address.value & prefixV6.prefix.prefixMask128
		let ipv6: CIDRv6 = try .init(IPv6Address(network | UInt128(hostV6)), prefix: prefixV6.prefix)
		return Allocation(ipv4: ipv4, ipv6: ipv6)
	}
}
