//
//  MachineKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Foundation

/// ``MacGuestBundleLock`` 的失敗情形。
public enum MacGuestBundleLockError: Error, Equatable {

	/// 另一個行程（或同行程的另一把鎖）正持有這個 bundle——它開著、或正被封存。
	case inUse(URL)

	/// bundle 目錄打不開（不存在或不是目錄），附原始 errno。
	case openFailed(URL, errno: Int32)

	/// `flock(2)` 以「已被持有」以外的原因失敗，附原始 errno。
	case lockFailed(URL, errno: Int32)
}
