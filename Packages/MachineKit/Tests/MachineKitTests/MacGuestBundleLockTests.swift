//
//  MachineKitTests
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

@testable import MachineKit
import Foundation
import Testing

private final class MacGuestBundleLockTests {

	/// 已被持有時第二把鎖立即失敗（同行程兩次 open 也互斥）；放掉後可再取。
	@Test
	private func `second lock fails while held and succeeds after release`() throws {
		let directory: URL = try makeDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let first: MacGuestBundleLock = try .init(bundle: directory)
		#expect(throws: MacGuestBundleLockError.inUse(directory)) {
			try MacGuestBundleLock(bundle: directory)
		}
		first.release()
		let second: MacGuestBundleLock = try .init(bundle: directory)
		second.release()
	}

	/// 鎖跟著目錄走：持有中的目錄被改名，新路徑上也取不到。
	@Test
	private func `lock follows renamed directory`() throws {
		let directory: URL = try makeDirectory()
		let renamed: URL = directory.deletingLastPathComponent().appending(component: "\(UUID().uuidString)-renamed")
		defer { try? FileManager.default.removeItem(at: renamed) }
		let lock: MacGuestBundleLock = try .init(bundle: directory)
		defer { lock.release() }
		try FileManager.default.moveItem(at: directory, to: renamed)
		#expect(throws: MacGuestBundleLockError.inUse(renamed)) {
			try MacGuestBundleLock(bundle: renamed)
		}
	}

	/// 鎖物件釋放時自動放掉鎖。
	@Test
	private func `lock is released on deinit`() throws {
		let directory: URL = try makeDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		do {
			_ = try MacGuestBundleLock(bundle: directory)
		}
		let again: MacGuestBundleLock = try .init(bundle: directory)
		again.release()
	}

	/// 不存在的路徑 → `openFailed`（ENOENT）。
	@Test
	private func `missing directory throws open failed`() {
		let missing: URL = FileManager.default.temporaryDirectory.appending(component: "missing-\(UUID().uuidString)")
		#expect(throws: MacGuestBundleLockError.openFailed(missing, errno: ENOENT)) {
			try MacGuestBundleLock(bundle: missing)
		}
	}

	/// 測試專用暫存目錄。
	private func makeDirectory() throws -> URL {
		let directory: URL = FileManager.default
			.temporaryDirectory
			.appending(component: "MacGuestBundleLockTests-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		return directory
	}
}
