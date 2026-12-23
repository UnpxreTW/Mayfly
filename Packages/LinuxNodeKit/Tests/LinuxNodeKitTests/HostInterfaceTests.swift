//
//  LinuxNodeKitTests
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import ContainerizationExtras
@testable import LinuxNodeKit
import Testing

// MARK: - HostInterfaceTests

private final class HostInterfaceTests {

	/// 真的列得出 host 的介面：loopback 一定在。
	@Test
	private func `lists the loopback interface`() throws {
		let interfaces: [HostInterface] = try #require(HostInterface.current())
		#expect(interfaces.contains(HostInterface(name: "lo0", ipv4Address: .init(0x7F00_0001))))
	}

	/// 名稱與位址都要對才算：別張網路的 bridge、位址相同但不是 bridge 的介面都不算。
	@Test
	private func `matches only a bridge at the gateway address`() {
		let gateway: IPv4Address = .init(0xC0A8_4001)
		#expect(HostInterface(name: "bridge101", ipv4Address: gateway).isBridge(at: gateway))
		#expect(!HostInterface(name: "bridge100", ipv4Address: .init(0xC0A8_4101)).isBridge(at: gateway))
		#expect(!HostInterface(name: "en0", ipv4Address: gateway).isBridge(at: gateway))
	}
}
