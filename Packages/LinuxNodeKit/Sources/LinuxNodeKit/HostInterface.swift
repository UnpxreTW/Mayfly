//
//  LinuxNodeKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import ContainerizationExtras
import Darwin

/// host 上一個帶 IPv4 位址的網路介面。
internal struct HostInterface: Sendable, Equatable {

	/// 介面名稱（例：`bridge101`）。
	internal let name: String

	/// IPv4 位址。
	internal let ipv4Address: IPv4Address

	/// 是不是位址等於指定 gateway 的 bridge。
	/// - Parameter gateway: 子網的 gateway 位址。
	/// - Returns: 名稱是 bridge、位址也相符時為真。
	internal func isBridge(at gateway: IPv4Address) -> Bool {
		name.hasPrefix("bridge") && ipv4Address == gateway
	}

	/// 列出 host 目前所有啟用中、帶 IPv4 位址的介面。
	/// - Returns: 介面清單；系統列不出來時為 nil。
	internal static func current() -> [HostInterface]? {
		var head: UnsafeMutablePointer<ifaddrs>?
		guard getifaddrs(&head) == 0 else { return nil }
		defer { freeifaddrs(head) }
		var interfaces: [HostInterface] = []
		var next: UnsafeMutablePointer<ifaddrs>? = head
		while let entry: ifaddrs = next?.pointee {
			next = entry.ifa_next
			guard
				entry.ifa_flags & UInt32(IFF_UP) != 0,
				let address: UnsafeMutablePointer<sockaddr> = entry.ifa_addr,
				address.pointee.sa_family == UInt8(AF_INET)
			else { continue }
			let value: UInt32 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
				UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
			}
			interfaces.append(HostInterface(name: String(cString: entry.ifa_name), ipv4Address: IPv4Address(value)))
		}
		return interfaces
	}
}
