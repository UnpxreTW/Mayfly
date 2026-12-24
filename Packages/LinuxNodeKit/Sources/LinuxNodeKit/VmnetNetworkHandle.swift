//
//  LinuxNodeKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import vmnet

/// 持有一張 vmnet 網路，放手時釋回。
///
/// vmnet 把子網保留給這張網路直到它被釋回，而 Swift 不替這種 C 指標管生命週期：重試時丟掉舊網路
/// 若不釋回，每失敗一次就多占一個子網。
internal final class VmnetNetworkHandle: @unchecked Sendable {

	// MARK: Internal

	/// 開一張共享（NAT）網路，並關掉它的 DHCP——位址由 ``ContainerAddressPool`` 配。
	/// - Throws: ``LinuxNetworkFailure/vmnet(step:status:)``，帶 vmnet 回的狀態值。
	internal init() throws {
		var status: vmnet_return_t = .VMNET_FAILURE
		guard let configuration: vmnet_network_configuration_ref = vmnet_network_configuration_create(
			.VMNET_SHARED_MODE,
			&status
		) else {
			throw LinuxNetworkFailure.vmnet(step: .createConfiguration, status: status)
		}
		defer { Self.release(configuration) }
		vmnet_network_configuration_disable_dhcp(configuration)
		guard let network: vmnet_network_ref = vmnet_network_create(configuration, &status) else {
			throw LinuxNetworkFailure.vmnet(step: .createNetwork, status: status)
		}
		reference = network
	}

	/// 釋回網路；還接在上面的介面各自持有一份，不受影響。
	deinit {
		Self.release(reference)
	}

	/// vmnet 網路本體；只在本物件活著的期間有效。
	internal let reference: vmnet_network_ref

	// MARK: Private

	/// 釋回一個由 vmnet 交出來、要求呼叫端以 `CFRelease` 釋回的物件。
	/// - Parameter pointer: 物件指標。
	private static func release(_ pointer: OpaquePointer) {
		Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(pointer)).release()
	}
}
