//
//  LinuxNodeKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import ContainerizationExtras
import vmnet

/// Linux 共享網路備妥不了的原因。
///
/// 描述會原樣出現在 spawn 被拒的錯誤訊息與 daemon 紀錄裡，故每一種都寫成看得懂的一句話；vmnet
/// 回的狀態值附上數字與名稱，方便對照系統標頭。
internal enum LinuxNetworkFailure: Error, Equatable {

	/// 呼叫 vmnet 的哪一步。
	internal enum Step: String, Sendable {

		/// 建網路設定。
		case createConfiguration = "create the vmnet network configuration"

		/// 建網路。
		case createNetwork = "create the vmnet network"

		/// 起錨介面。
		case startAnchor = "start the anchor interface"
	}

	/// vmnet 以狀態值回報失敗。
	case vmnet(step: Step, status: vmnet_return_t)

	/// 起錨介面後，vmnet 一直沒有回報結果。
	case anchorTimedOut(limit: Duration)

	/// 錨介面起來了，host 上卻等不到這個子網的 bridge。
	case bridgeMissing(gateway: IPv4Address)

	/// 曾經就緒，之後 host 上的 bridge 不見了。
	case bridgeLost(gateway: IPv4Address)

	/// 子網太小，扣掉保留位址後沒有位址可配。
	case subnetTooSmall(subnet: String)

	/// 拿到的網路沒有錨可起。
	case anchorUnsupported

	/// vmnet 狀態值的名稱與意思。意思取自系統標頭，只有 `VMNET_SUCCESS` 那句是自己寫的
	/// （回報成功卻沒給東西）。
	/// - Parameter status: vmnet 回的狀態值。
	/// - Returns: `名稱: 意思`；系統日後新增、這裡還不認得的值只說不認得。
	private static func explanation(of status: vmnet_return_t) -> String {
		switch status {
		case .VMNET_SUCCESS:
			"VMNET_SUCCESS: the call reported success but returned nothing"
		case .VMNET_FAILURE:
			"VMNET_FAILURE: general failure"
		case .VMNET_MEM_FAILURE:
			"VMNET_MEM_FAILURE: out of memory"
		case .VMNET_INVALID_ARGUMENT:
			"VMNET_INVALID_ARGUMENT: invalid argument"
		case .VMNET_SETUP_INCOMPLETE:
			"VMNET_SETUP_INCOMPLETE: interface setup is not complete"
		case .VMNET_INVALID_ACCESS:
			"VMNET_INVALID_ACCESS: permission denied"
		case .VMNET_PACKET_TOO_BIG:
			"VMNET_PACKET_TOO_BIG: packet larger than the MTU"
		case .VMNET_BUFFER_EXHAUSTED:
			"VMNET_BUFFER_EXHAUSTED: kernel buffers exhausted"
		case .VMNET_TOO_MANY_PACKETS:
			"VMNET_TOO_MANY_PACKETS: too many packets"
		case .VMNET_SHARING_SERVICE_BUSY:
			"VMNET_SHARING_SERVICE_BUSY: a conflicting sharing service is in use"
		case .VMNET_NOT_AUTHORIZED:
			"VMNET_NOT_AUTHORIZED: this process is not authorized to use vmnet"
		@unknown default:
			"unknown status"
		}
	}
}

// MARK: - CustomStringConvertible

extension LinuxNetworkFailure: CustomStringConvertible {

	internal var description: String {
		switch self {
		case let .vmnet(step, status):
			"could not \(step.rawValue): vmnet status \(status.rawValue) (\(Self.explanation(of: status)))"
		case let .anchorTimedOut(limit):
			"vmnet did not report a result for the anchor interface within \(limit)"
		case let .bridgeMissing(gateway):
			"the anchor interface started, but no bridge with address \(gateway) appeared on the host"
		case let .bridgeLost(gateway):
			"the bridge with address \(gateway) disappeared from the host"
		case let .subnetTooSmall(subnet):
			"subnet \(subnet) has no address left for guests"
		case .anchorUnsupported:
			"the network has no anchor interface to start"
		}
	}
}
