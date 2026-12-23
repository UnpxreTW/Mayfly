//
//  LinuxNodeKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Containerization
import ContainerizationExtras
import Darwin
import vmnet

/// 容器用的 vmnet 共享網路：自己持有網路本體、自己配位址。
///
/// **為何不用 Containerization 的 `VmnetNetwork`**：它不交出底下的 `vmnet_network_ref`，而錨介面
/// （``VmnetAnchor``）要接在同一張網路上才留得住 bridge；它建立失敗時也只擲一句文字，沒有可判讀的
/// 狀態值。介面本身仍用它的 `VmnetNetwork.Interface`，容器端的行為不變。
internal struct SharedVmnetNetwork: ContainerInterfaceAllocating {

	// MARK: Internal

	/// 開網路，並依 vmnet 給的子網備妥位址池。
	/// - Throws: vmnet 建不起網路，或子網沒有位址可配。
	internal init() throws {
		handle = try .init()
		let subnet: CIDRv4 = try Self.subnet(of: handle)
		let prefixV6: CIDRv6? = Self.prefixV6(of: handle)
		gatewayV4 = subnet.gateway
		gatewayV6 = prefixV6?.gateway
		pool = try .init(subnet: subnet, prefixV6: prefixV6)
	}

	/// 網路本體；錨介面接在同一張上。
	internal let handle: VmnetNetworkHandle

	/// host 端 bridge 的 IPv4 位址，也是容器的預設路由。
	internal let gatewayV4: IPv4Address

	internal mutating func makeInterface(_ containerID: String, mtu: UInt32) throws -> (any Containerization.Interface)? {
		let allocation: ContainerAddressPool.Allocation = try pool.allocate(containerID)
		return VmnetNetwork.Interface(
			reference: handle.reference,
			ipv4Address: allocation.ipv4,
			ipv4Gateway: gatewayV4,
			ipv6Address: allocation.ipv6,
			ipv6Gateway: gatewayV6,
			mtu: mtu
		)
	}

	internal mutating func discardInterface(_ containerID: String) throws {
		try pool.release(containerID)
	}

	// MARK: Private

	/// host 端 bridge 的 IPv6 位址；網路沒有 IPv6 前綴時為 nil。
	private let gatewayV6: IPv6Address?

	/// 可配給容器的位址。
	private var pool: ContainerAddressPool

	/// 讀 vmnet 給這張網路的 IPv4 子網。
	/// - Parameter handle: 網路。
	/// - Returns: 子網。
	private static func subnet(of handle: VmnetNetworkHandle) throws -> CIDRv4 {
		var address: in_addr = .init()
		var mask: in_addr = .init()
		vmnet_network_get_ipv4_subnet(handle.reference, &address, &mask)
		let maskValue: UInt32 = .init(bigEndian: mask.s_addr)
		let lower: UInt32 = .init(bigEndian: address.s_addr) & maskValue
		return try CIDRv4(lower: IPv4Address(lower), upper: IPv4Address(lower | ~maskValue))
	}

	/// 讀 vmnet 給這張網路的 IPv6 前綴。
	/// - Parameter handle: 網路。
	/// - Returns: 前綴；沒有或解不出時為 nil，容器只有 IPv4。
	private static func prefixV6(of handle: VmnetNetworkHandle) -> CIDRv6? {
		var address: in6_addr = .init()
		var length: UInt8 = 0
		vmnet_network_get_ipv6_prefix(handle.reference, &address, &length)
		guard
			length > 0,
			let prefix: Prefix = .ipv6(length)
		else { return nil }
		let bytes: [UInt8] = withUnsafeBytes(of: address) { Array($0) }
		// 解不出前綴就當作沒有 IPv6：對外連線走 IPv4，不值得為它讓整張網路建不起來。
		return try? CIDRv6(IPv6Address(bytes), prefix: prefix)
	}
}
