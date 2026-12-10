//
//  MachineKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Foundation

/// guest bundle 的使用中標記：對 bundle 目錄取 `flock(2)` 排他鎖、持有期間即「有人在用」。
///
/// ``MacGuestSession/start()`` 開機前取得、guest 停止時放掉；``GoldenSealer`` 封存前試取、
/// 取不到就拒絕——開著的 VM 還在寫的 bundle 不得搬進 golden root。鎖綁在目錄這個 vnode 上、
/// 不綁路徑：持有中的 bundle 被改名，鎖跟著走；行程結束（含崩潰）時核心自動放掉、不留殘檔。
///
/// **界線**：這是 advisory lock，只約束同樣會來取它的行程。不取鎖的舊版執行檔或其他工具
/// 開著的 bundle 偵測不到。
///
/// 純 Foundation、無 arch gate：同一行程內兩次 `open` 各自取鎖也會互斥，可紙上測。
public final class MacGuestBundleLock {

	// MARK: Public

	/// 放掉鎖（冪等）。
	public func release() {
		guard descriptor >= 0 else { return }
		close(descriptor)
		descriptor = -1
	}

	// MARK: Lifecycle

	/// 對 `bundle` 目錄取排他鎖；已被持有時立即失敗、不等待。
	/// - Parameter bundle: guest bundle 目錄。
	/// - Throws: ``MacGuestBundleLockError``。
	public init(bundle: URL) throws {
		let descriptor: Int32 = open(bundle.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
		guard descriptor >= 0 else { throw MacGuestBundleLockError.openFailed(bundle, errno: errno) }
		guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
			let code: Int32 = errno
			close(descriptor)
			if code == EWOULDBLOCK {
				throw MacGuestBundleLockError.inUse(bundle)
			}
			throw MacGuestBundleLockError.lockFailed(bundle, errno: code)
		}
		self.descriptor = descriptor
	}

	deinit {
		release()
	}

	// MARK: Private

	/// 持有鎖的目錄 fd；放掉後為 -1。
	private var descriptor: Int32
}
