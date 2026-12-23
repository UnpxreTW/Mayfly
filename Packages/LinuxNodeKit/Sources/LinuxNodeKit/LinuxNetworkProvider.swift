//
//  LinuxNodeKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Foundation

/// 共用容器網路的持有者：第一次要用時建，之後都回同一顆，直到它被丟掉才重建。
///
/// **誰來觸發**：daemon 啟動後由 ``LinuxNetworkSupervisor`` 立刻取用，把網路與錨備妥才接 spawn；
/// 引擎之後拿到的就是那一顆。建不起來時 daemon 照樣起來，只是 macOS 與 Linux 的 spawn 都先回絕，
/// 直到重試成功——沒有錨的 Linux 網路會打斷正在跑的 macOS guest，寧可晚一點接。
///
/// **`mayfly linux bake` 不起錨**：它是另一個行程、自己開一張網路，第一次開容器時才建。燒製依序開兩台
/// 容器，中間那段空檔它的 bridge 會消失；這時若有 macOS guest 開機並拿到同一個 bridge 名稱，第二台
/// 容器開機就可能把它打斷。燒製本來就要先停掉 daemon（見 ``LinuxImageBaker``）；
/// 不經 daemon 開的 macOS guest 也要避開這段時間。
///
/// **為何要快取**：``LinuxContainerNetwork/vmnet(mtu:)`` 每呼叫一次就是一張獨立的網路
/// （各自的子網與位址表），同一時間只該有一顆——理由見該型別的說明。
///
/// **失敗不快取**：工廠擲錯時不記任何狀態，下一次取用會重試一次。網路建不起來多半是
/// 環境條件（權限授予、配額釋出）造成的，這類條件會在 daemon 存活期間變好；把第一次的
/// 失敗記起來，等於要求操作者重啟 daemon 才能復原。
///
/// 用鎖護 class（非 actor）：呼叫端 ``LinuxGuestEngine`` 在同步段取用，鎖只護住
/// 「檢查快取 → 建立 → 寫回」這段、不跨 `await` 持鎖（比照 ``LinuxContainerNetwork``
/// 的既有作法）。
public final class LinuxNetworkProvider: @unchecked Sendable {

	// MARK: Public

	/// 依模式建一個 provider。
	/// - Parameter mode: 網路模式；``LinuxNetworkMode/disabled`` 恆回 `nil`（不接網路）。
	public convenience init(mode: LinuxNetworkMode) {
		switch mode {
		case .vmnet:
			self.init(factory: { try LinuxContainerNetwork.vmnet() })

		case .disabled:
			self.init(factory: { nil })
		}
	}

	// MARK: Internal

	/// 以指定的工廠建一個 provider——正式路徑走上面的 ``init(mode:)``，本形供測試注入假工廠。
	/// - Parameter factory: 真正建網路的動作，正式路徑上是 vmnet。
	internal init(factory: @escaping @Sendable () throws -> LinuxContainerNetwork?) {
		self.factory = factory
	}

	/// 取共用網路：首次呼叫建立並記住，之後回同一顆。
	/// - Returns: 共用網路；模式為不接網路時回 `nil`。
	/// - Throws: 工廠擲出的錯誤，原樣往上傳（每次呼叫都會重試）。
	internal func network() throws -> LinuxContainerNetwork? {
		lock.lock()
		defer { lock.unlock() }
		if let cached: LinuxContainerNetwork = cached {
			return cached
		}
		let created: LinuxContainerNetwork? = try factory()
		if isSupervised {
			created?.setGuestAdmission(.closed)
		}
		cached = created
		return created
	}

	/// 之後建的網路都要等 ``LinuxNetworkSupervisor`` 確認就緒，才讓 guest 開機。
	///
	/// 引擎也會來取網路：快取剛被 ``discard(_:)`` 清掉時，由引擎建出來的那一顆同樣沒有錨，不能一建好就用。
	internal func requireSupervision() {
		lock.lock()
		defer { lock.unlock() }
		isSupervised = true
	}

	/// 丟掉一顆不能用的網路，下一次取用重新建。
	///
	/// 已經在跑的容器各自持有它，照樣能用到自己收掉為止；還沒開機的不再開（見
	/// ``LinuxContainerNetwork/checkAcceptsGuests()``）。
	/// - Parameter network: 要丟掉的那一顆；快取的已經換成別顆時不做事。
	internal func discard(_ network: LinuxContainerNetwork) {
		network.setGuestAdmission(.closed)
		lock.lock()
		defer { lock.unlock() }
		if cached === network {
			cached = nil
		}
	}

	// MARK: Private

	/// 建出來的網路要不要等人確認就緒。
	private var isSupervised: Bool = false

	/// 護住 `cached`：provider 是 class、可能同時被多個 session 的 provision 取用。
	private let lock: NSLock = .init()

	/// 真正建網路的那一步；回 `nil` 代表這個 provider 不接網路。
	private let factory: @Sendable () throws -> LinuxContainerNetwork?

	/// 已建好的那一顆；`nil` 代表還沒建、或這個 provider 本來就不接網路。
	private var cached: LinuxContainerNetwork?
}
