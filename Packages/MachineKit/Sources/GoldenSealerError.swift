//
//  MachineKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import Foundation

/// ``GoldenSealer`` 的失敗情形。工作複本的佈局、ephemeral 標記與使用中判定沿用
/// ``EphemeralBundleError`` 與 ``MacGuestBundleLockError``，不在這裡重列。
public enum GoldenSealerError: Error, Equatable {

	/// 別名不能當 golden root 下的一個名稱用（空、含 `/` 或以 `.` 起首）。
	case invalidAlias(String)

	/// 步驟檔讀不到。
	case recipeUnreadable(URL)

	/// 別名已有東西（附既有的位置）；要覆寫須明示 replacing，且既有的必須是 golden。
	case aliasExists(URL)

	/// 工作複本與 golden root 不在同一卷——封存靠同卷改名，不退化成完整複製。
	case crossVolume(source: URL, destination: URL)

	/// 改名以其他原因失敗，附原始 errno。
	case renameFailed(errno: Int32)

	/// 工作複本或要被取代的 golden 不是目錄本身（例如 symlink）。改名搬的是路徑本身，
	/// 搬 symlink 會讓實體留在 golden root 外。
	case notADirectory(URL)

	/// 失敗後的撤回沒做完：`cause` 是原本的失敗，`stranded` 是要手動處理的位置——沒能搬回原位的 bundle，
	/// 或來源紀錄沒能還原的 bundle。
	case rollbackIncomplete(cause: String, stranded: [URL])
}
