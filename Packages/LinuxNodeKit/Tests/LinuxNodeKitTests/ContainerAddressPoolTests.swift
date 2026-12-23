//
//  LinuxNodeKitTests
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import ContainerizationError
import ContainerizationExtras
@testable import LinuxNodeKit
import Testing

// MARK: - ContainerAddressPoolTests

private final class ContainerAddressPoolTests {

	/// 配滿整個子網：不重複，也不會發出網路位址、gateway 與廣播位址；再要就擲錯。
	@Test
	private func `hands out every usable address once and then fails`() throws {
		var pool: ContainerAddressPool = try .init(subnet: .init("192.168.64.0/29"), prefixV6: nil)
		let issued: [String] = try (0 ..< 5).map { try pool.allocate("guest-\($0)").ipv4.description }
		#expect(issued == (2 ... 6).map { "192.168.64.\($0)/29" })
		#expect(throws: AllocatorError.allocatorFull) { try pool.allocate("one-too-many") }
	}

	/// 用盡之後交還一個，就配得出來；沒配到的那次不佔位。
	@Test
	private func `reuses a released address after exhaustion`() throws {
		var pool: ContainerAddressPool = try .init(subnet: .init("192.168.64.0/30"), prefixV6: nil)
		_ = try pool.allocate("first")
		#expect(throws: AllocatorError.allocatorFull) { try pool.allocate("second") }
		try pool.release("first")
		#expect(try pool.allocate("second").ipv4.description == "192.168.64.2/30")
	}

	/// 剛交還的位址排到隊尾，不會馬上發給下一台。
	@Test
	private func `does not immediately reuse a released address`() throws {
		var pool: ContainerAddressPool = try .init(subnet: .init("192.168.64.0/24"), prefixV6: nil)
		let first: String = try pool.allocate("first").ipv4.description
		try pool.release("first")
		#expect(try pool.allocate("second").ipv4.description != first)
	}

	/// 同一 id 配兩次擲錯，原本的位址不受影響；重複交還不做事，也不會把位址放回兩次。
	@Test
	private func `rejects duplicates and ignores repeated release`() throws {
		var pool: ContainerAddressPool = try .init(subnet: .init("192.168.64.0/30"), prefixV6: nil)
		_ = try pool.allocate("guest")
		#expect(throws: ContainerizationError.self) { try pool.allocate("guest") }
		try pool.release("guest")
		try pool.release("guest")
		try pool.release("never-allocated")
		_ = try pool.allocate("next")
		#expect(throws: AllocatorError.allocatorFull) { try pool.allocate("overflow") }
	}

	/// 有 IPv6 前綴時各配一個，位址落在前綴內。
	@Test
	private func `allocates an ipv6 address inside the prefix`() throws {
		let prefix: CIDRv6 = try .init("fd00:1:2:3::/64")
		var pool: ContainerAddressPool = try .init(subnet: .init("192.168.64.0/24"), prefixV6: prefix)
		let first: CIDRv6 = try #require(try pool.allocate("first").ipv6)
		let second: CIDRv6 = try #require(try pool.allocate("second").ipv6)
		#expect(first != second)
		#expect(first.address == IPv6Address(prefix.lower.value + 2))
		#expect(prefix.contains(second.address))
	}

	/// 扣掉保留位址後沒有位址的子網，建立時就擲錯。
	@Test
	private func `rejects a subnet without usable addresses`() throws {
		let subnet: CIDRv4 = try .init("192.168.64.0/31")
		#expect(throws: LinuxNetworkFailure.subnetTooSmall(subnet: subnet.description)) {
			try ContainerAddressPool(subnet: subnet, prefixV6: nil)
		}
	}
}
