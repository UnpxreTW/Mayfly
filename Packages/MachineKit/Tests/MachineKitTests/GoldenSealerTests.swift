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

// MARK: - GoldenSealerTests

private final class GoldenSealerTests {

	/// 封存後：落在 `<root>/<alias>.bundle`、`GoldenBundle.load` 收、`EphemeralBundle.load` 拒，
	/// 工作複本原位不在，metadata 清掉 ephemeral 與 clonedFrom、MAC 原樣。
	@Test
	private func `seal promotes working copy into golden root`() throws {
		let fixture: SealFixture = try .make()
		defer { fixture.remove() }
		let outcome: GoldenSealer.Outcome = try fixture.sealer().seal(
			fixture.workingCopy,
			alias: "xcode",
			goldenRoot: fixture.goldenRoot
		)
		let expected: URL = fixture.goldenRoot.appending(component: "xcode.bundle")
		#expect(outcome.golden.bundle == expected)
		#expect(outcome.leftover == nil)
		_ = try GoldenBundle.load(from: expected)
		#expect(throws: EphemeralBundleError.notEphemeral(expected)) {
			try EphemeralBundle.load(from: expected)
		}
		#expect(!FileManager.default.fileExists(atPath: fixture.workingCopy.bundle.path))
		let metadata: BundleMetadata = try SealFixture.metadata(in: expected)
		#expect(metadata.ephemeral == nil)
		#expect(metadata.clonedFrom == nil)
		#expect(metadata.macAddress == "02:00:00:00:00:99")
	}

	/// 來源紀錄：base＝clone 時的 golden 路徑、封存時間 ISO 8601、步驟檔與執行檔的 SHA256 對上字面值。
	@Test
	private func `seal writes provenance with base time and fingerprints`() throws {
		let fixture: SealFixture = try .make()
		defer { fixture.remove() }
		let install: URL = try fixture.write("install xcode\n", named: "install.sh")
		let verify: URL = try fixture.write("verify toolchain\n", named: "verify.sh")
		let tool: URL = try fixture.write("tool-binary", named: "mayfly-tool")
		let outcome: GoldenSealer.Outcome = try fixture.sealer().seal(
			fixture.workingCopy,
			alias: "xcode",
			goldenRoot: fixture.goldenRoot,
			recipes: [install, verify],
			toolExecutable: tool
		)
		let data: Data = try Data(contentsOf: MacGuestBundleLayout.provenance(in: outcome.golden.bundle))
		let provenance: GoldenProvenance = try GoldenProvenance.makeDecoder().decode(GoldenProvenance.self, from: data)
		#expect(provenance.base == fixture.base.path)
		#expect(provenance.sealedAt == SealFixture.sealTime)
		let json: String = try #require(String(bytes: data, encoding: .utf8))
		#expect(json.contains("\"2027-01-15T08:00:00Z\""))
		#expect(provenance.toolSHA256 == "03ebe1da0849c3d6298aec01995cf1486376af6fb09f8ff9498b7d7f73bc861d")
		#expect(provenance.recipes == [
			.init(name: "install.sh", contentSHA256: "573864a228b8248ec9c722f5048dd77e2d0b0d1cd56165dfad0c9fda42b642e0"),
			.init(name: "verify.sh", contentSHA256: "6da38d896587c563994d02e504b05f22dedafc00aa0ac8c76fb5c85ec1c29a6a")
		])
	}

	/// 別名已有 golden 且沒帶 replacing → `aliasExists`；工作複本與既有 golden 原樣。
	@Test
	private func `seal refuses existing alias without replacing`() throws {
		let fixture: SealFixture = try .make()
		defer { fixture.remove() }
		let existing: URL = try fixture.makeExistingGolden(named: "xcode.bundle", disk: "old-disk")
		#expect(throws: GoldenSealerError.aliasExists(existing)) {
			try fixture.sealer().seal(fixture.workingCopy, alias: "xcode", goldenRoot: fixture.goldenRoot)
		}
		try fixture.expectWorkingCopyUntouched()
		#expect(try Data(contentsOf: MacGuestBundleLayout.diskImage(in: existing)) == Data("old-disk".utf8))
	}

	/// 不帶 `.bundle` 尾綴的既有別名也算佔用（golden 別名的解析先試原名）。
	@Test
	private func `seal treats bare alias entry as taken`() throws {
		let fixture: SealFixture = try .make()
		defer { fixture.remove() }
		let existing: URL = try fixture.makeExistingGolden(named: "xcode", disk: "old-disk")
		#expect(throws: GoldenSealerError.aliasExists(existing)) {
			try fixture.sealer().seal(fixture.workingCopy, alias: "xcode", goldenRoot: fixture.goldenRoot)
		}
		try fixture.expectWorkingCopyUntouched()
	}

	/// replacing：新 golden 佔原位置、舊內容與改名用的隱藏位置都不留。
	@Test
	private func `seal with replacing swaps in new golden and deletes old`() throws {
		let fixture: SealFixture = try .make()
		defer { fixture.remove() }
		let existing: URL = try fixture.makeExistingGolden(named: "xcode.bundle", disk: "old-disk")
		let outcome: GoldenSealer.Outcome = try fixture.sealer().seal(
			fixture.workingCopy,
			alias: "xcode",
			goldenRoot: fixture.goldenRoot,
			replacing: true
		)
		#expect(outcome.golden.bundle == existing)
		#expect(outcome.leftover == nil)
		#expect(try Data(contentsOf: MacGuestBundleLayout.diskImage(in: existing)) == Data("disk-bytes".utf8))
		#expect(try FileManager.default.contentsOfDirectory(atPath: fixture.goldenRoot.path) == ["xcode.bundle"])
	}

	/// 沒標 ephemeral 的來源（例如 golden 本身）→ `notEphemeral`、golden root 不建任何東西。
	@Test
	private func `seal rejects source without ephemeral mark`() throws {
		let fixture: SealFixture = try .make()
		defer { fixture.remove() }
		#expect(throws: EphemeralBundleError.notEphemeral(fixture.base)) {
			try fixture.sealer().seal(EphemeralBundle(bundle: fixture.base), alias: "xcode", goldenRoot: fixture.goldenRoot)
		}
		#expect(!FileManager.default.fileExists(atPath: fixture.goldenRoot.path))
		#expect(try SealFixture.metadata(in: fixture.base).ephemeral == nil)
	}

	/// 改名之後寫 metadata 失敗 → 逆序撤回：工作複本回原位、仍可當可拋複本載入、沒有來源紀錄，
	/// golden root 內不留任何東西。
	@Test
	private func `failure after move restores working copy and leaves root empty`() throws {
		let fixture: SealFixture = try .make()
		defer { fixture.remove() }
		#expect(throws: InjectedFailure.self) {
			try fixture.sealer(failingMetadataWrite: true).seal(
				fixture.workingCopy,
				alias: "xcode",
				goldenRoot: fixture.goldenRoot
			)
		}
		try fixture.expectWorkingCopyUntouched()
		#expect(try FileManager.default.contentsOfDirectory(atPath: fixture.goldenRoot.path).isEmpty)
	}

	/// replacing 途中失敗 → 舊 golden 回原名且仍是 golden、工作複本回原位、root 內沒有隱藏殘留。
	@Test
	private func `failure while replacing restores old golden`() throws {
		let fixture: SealFixture = try .make()
		defer { fixture.remove() }
		let existing: URL = try fixture.makeExistingGolden(named: "xcode.bundle", disk: "old-disk")
		#expect(throws: InjectedFailure.self) {
			try fixture.sealer(failingMetadataWrite: true).seal(
				fixture.workingCopy,
				alias: "xcode",
				goldenRoot: fixture.goldenRoot,
				replacing: true
			)
		}
		try fixture.expectWorkingCopyUntouched()
		_ = try GoldenBundle.load(from: existing)
		#expect(try Data(contentsOf: MacGuestBundleLayout.diskImage(in: existing)) == Data("old-disk".utf8))
		#expect(try FileManager.default.contentsOfDirectory(atPath: fixture.goldenRoot.path) == ["xcode.bundle"])
	}

	/// 工作複本從上一顆 golden 繼承了來源紀錄時，失敗撤回要把它還原成原內容。
	@Test
	private func `failure restores inherited provenance`() throws {
		let fixture: SealFixture = try .make()
		defer { fixture.remove() }
		let provenanceURL: URL = MacGuestBundleLayout.provenance(in: fixture.workingCopy.bundle)
		try Data("inherited".utf8).write(to: provenanceURL)
		#expect(throws: InjectedFailure.self) {
			try fixture.sealer(failingMetadataWrite: true).seal(
				fixture.workingCopy,
				alias: "xcode",
				goldenRoot: fixture.goldenRoot
			)
		}
		#expect(try Data(contentsOf: provenanceURL) == Data("inherited".utf8))
	}

	/// 撤回時搬不回原位 → `rollbackIncomplete`，列出留在 golden root 內的位置；那份仍是可拋複本、
	/// 繼承的來源紀錄還原在那份上，佔住原位的別人的 `provenance.json` 不被改動。
	@Test
	private func `incomplete rollback reports stranded location`() throws {
		let fixture: SealFixture = try .make()
		defer { fixture.remove() }
		try Data("inherited".utf8).write(to: MacGuestBundleLayout.provenance(in: fixture.workingCopy.bundle))
		let destination: URL = fixture.goldenRoot.appending(component: "xcode.bundle")
		#expect(throws: GoldenSealerError.rollbackIncomplete(
			cause: String(describing: InjectedFailure()),
			stranded: [destination]
		)) {
			try fixture.sealer(failingMetadataWrite: true, blockingRollback: true).seal(
				fixture.workingCopy,
				alias: "xcode",
				goldenRoot: fixture.goldenRoot
			)
		}
		_ = try EphemeralBundle.load(from: destination)
		#expect(try Data(contentsOf: MacGuestBundleLayout.provenance(in: destination)) == Data("inherited".utf8))
		let occupant: URL = MacGuestBundleLayout.provenance(in: fixture.workingCopy.bundle)
		#expect(try Data(contentsOf: occupant) == Data("occupant".utf8))
	}

	/// 工作複本路徑是 symlink → `notADirectory`；改名只會搬走連結、實體留在 root 外。
	@Test
	private func `seal rejects symlinked working copy`() throws {
		let fixture: SealFixture = try .make()
		defer { fixture.remove() }
		let link: URL = fixture.root.appending(component: "link.bundle")
		try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.workingCopy.bundle)
		#expect(throws: GoldenSealerError.notADirectory(link)) {
			try fixture.sealer().seal(EphemeralBundle(bundle: link), alias: "xcode", goldenRoot: fixture.goldenRoot)
		}
		#expect(!FileManager.default.fileExists(atPath: fixture.goldenRoot.path))
		try fixture.expectWorkingCopyUntouched()
	}

	/// 工作複本正被持有（開著的 VM）→ `inUse`、不動任何檔。
	@Test
	private func `seal refuses working copy in use`() throws {
		let fixture: SealFixture = try .make()
		defer { fixture.remove() }
		let lock: MacGuestBundleLock = try .init(bundle: fixture.workingCopy.bundle)
		defer { lock.release() }
		#expect(throws: MacGuestBundleLockError.inUse(fixture.workingCopy.bundle)) {
			try fixture.sealer().seal(fixture.workingCopy, alias: "xcode", goldenRoot: fixture.goldenRoot)
		}
		#expect(!FileManager.default.fileExists(atPath: fixture.goldenRoot.path))
		try fixture.expectWorkingCopyUntouched()
	}

	/// 別名不能當 root 下的名稱：空、含 `/`、以 `.` 起首。
	@Test(arguments: ["", "a/b", ".hidden", ".."])
	private func `seal rejects invalid alias`(alias: String) throws {
		let fixture: SealFixture = try .make()
		defer { fixture.remove() }
		#expect(throws: GoldenSealerError.invalidAlias(alias)) {
			try fixture.sealer().seal(fixture.workingCopy, alias: alias, goldenRoot: fixture.goldenRoot)
		}
		try fixture.expectWorkingCopyUntouched()
	}

	/// 步驟檔讀不到 → `recipeUnreadable`，在動任何檔之前。
	@Test
	private func `seal rejects unreadable recipe before touching files`() throws {
		let fixture: SealFixture = try .make()
		defer { fixture.remove() }
		let missing: URL = fixture.root.appending(component: "missing.sh")
		#expect(throws: GoldenSealerError.recipeUnreadable(missing)) {
			try fixture.sealer().seal(
				fixture.workingCopy,
				alias: "xcode",
				goldenRoot: fixture.goldenRoot,
				recipes: [missing]
			)
		}
		#expect(!FileManager.default.fileExists(atPath: fixture.goldenRoot.path))
		try fixture.expectWorkingCopyUntouched()
	}
}

// MARK: - InjectedFailure

/// 注入的 metadata 寫入失敗。
private struct InjectedFailure: Error {}

// MARK: - SealFixture

/// 一組封存用的暫存檔：base golden、從它 clone 出的工作複本、golden root（一開始不存在）。
private struct SealFixture {

	// MARK: File Private

	/// 固定的封存時間（2027-01-15T08:00:00Z）。
	fileprivate static let sealTime: Date = .init(timeIntervalSince1970: 1_800_000_000)

	/// 建 base golden 並 clone 出工作複本。
	fileprivate static func make() throws -> SealFixture {
		let root: URL = FileManager.default.temporaryDirectory.appending(component: "GoldenSealerTests-\(UUID().uuidString)")
		let base: URL = root.appending(component: "base.bundle")
		try writeBundle(at: base, disk: "disk-bytes")
		let cloner: MacGuestCloner = .init(makeMACAddress: { "02:00:00:00:00:99" })
		let workingCopy: EphemeralBundle = try cloner.clone(
			GoldenBundle(bundle: base),
			to: root.appending(component: "work.bundle")
		)
		return .init(root: root, base: base, workingCopy: workingCopy)
	}

	/// 讀回 bundle 內 metadata.json。
	fileprivate static func metadata(in bundle: URL) throws -> BundleMetadata {
		try JSONDecoder().decode(BundleMetadata.self, from: Data(contentsOf: MacGuestBundleLayout.metadata(in: bundle)))
	}

	/// golden root。
	fileprivate var goldenRoot: URL {
		root.appending(component: "golden")
	}

	/// 暫存根目錄。
	fileprivate let root: URL

	/// base golden 的位置。
	fileprivate let base: URL

	/// 工作複本。
	fileprivate let workingCopy: EphemeralBundle

	/// 固定時間的 sealer；可注入 metadata 寫入失敗。
	///
	/// 每次寫 metadata 都斷言「工作複本已離開原位、寫的是 golden root 內的那份」：清標記必須在
	/// 改名之後，否則中途被殺會留下清了標記卻在 root 外的 bundle。
	/// - Parameters:
	///   - failingMetadataWrite: 寫 metadata 時擲錯。
	///   - blockingRollback: 擲錯前在工作複本原位放一個帶 `provenance.json`（內容 `occupant`）的目錄，
	///     讓撤回的改名撞上。
	fileprivate func sealer(failingMetadataWrite: Bool = false, blockingRollback: Bool = false) -> GoldenSealer {
		let goldenRoot: URL = goldenRoot
		let workingPath: URL = workingCopy.bundle
		return .init(
			now: { SealFixture.sealTime },
			writeMetadata: { data, url in
				#expect(url.path.hasPrefix(goldenRoot.path + "/"))
				#expect(!FileManager.default.fileExists(atPath: workingPath.path))
				if blockingRollback {
					try FileManager.default.createDirectory(at: workingPath, withIntermediateDirectories: false)
					try Data("occupant".utf8).write(to: MacGuestBundleLayout.provenance(in: workingPath))
				}
				if failingMetadataWrite {
					throw InjectedFailure()
				}
				try data.write(to: url, options: .atomic)
			}
		)
	}

	/// 在 golden root 內放一顆既有 golden。
	fileprivate func makeExistingGolden(named name: String, disk: String) throws -> URL {
		let bundle: URL = goldenRoot.appending(component: name)
		try Self.writeBundle(at: bundle, disk: disk)
		return bundle
	}

	/// 在暫存根目錄寫一個檔。
	fileprivate func write(_ content: String, named name: String) throws -> URL {
		let url: URL = root.appending(component: name)
		try Data(content.utf8).write(to: url)
		return url
	}

	/// 工作複本在原位、仍是可拋複本、沒有來源紀錄。
	fileprivate func expectWorkingCopyUntouched() throws {
		_ = try EphemeralBundle.load(from: workingCopy.bundle)
		#expect(try Self.metadata(in: workingCopy.bundle).clonedFrom == base.path)
		#expect(!FileManager.default.fileExists(atPath: MacGuestBundleLayout.provenance(in: workingCopy.bundle).path))
	}

	/// 清掉暫存根目錄（best-effort）。
	fileprivate func remove() {
		try? FileManager.default.removeItem(at: root)
	}

	// MARK: Private

	/// 寫一份五件套齊、未標 ephemeral 的 bundle。
	private static func writeBundle(at bundle: URL, disk: String) throws {
		try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
		try Data(disk.utf8).write(to: MacGuestBundleLayout.diskImage(in: bundle))
		try Data("aux".utf8).write(to: MacGuestBundleLayout.auxiliaryStorage(in: bundle))
		try Data("machine-identifier".utf8).write(to: MacGuestBundleLayout.machineIdentifier(in: bundle))
		try Data("hardware-model".utf8).write(to: MacGuestBundleLayout.hardwareModel(in: bundle))
		let metadata: BundleMetadata = .init(
			macAddress: "0a:1b:2c:3d:4e:5f",
			osBuildVersion: "25F80",
			osVersion: "26.5.1",
			restoreImageSHA256: "deadbeef"
		)
		try JSONEncoder().encode(metadata).write(to: MacGuestBundleLayout.metadata(in: bundle))
	}
}
