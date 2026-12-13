//
//  MachineKit
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import CryptoKit
import Foundation

/// 把烤好的可拋複本封存成 golden：分階段烤製的最後一步（前面是 `clone`、`run`、呼叫端自己 ssh）。
///
/// **型別紀律的例外**：``GoldenBundle/load(from:)`` 拒收標了 ephemeral 的 bundle，因為開過機的
/// 複本不得回鍋當 golden。烤製正是要「開過機、改過、再當 golden」，這裡是 MachineKit 內唯一一條
/// 從 ``EphemeralBundle`` 鑄出 ``GoldenBundle`` 的途徑；`load` 的拒收邏輯不因此放寬。
///
/// **順序與失敗**：先驗完所有前提（別名、步驟檔、路徑是目錄本身、使用中、既有別名、同卷）才動到任何
/// bundle（golden root 不存在時先建立）。之後依序 ① 寫來源紀錄進工作複本 → ② replacing 時把舊 golden
/// 改名到 root 內的隱藏名 → ③ 工作複本同卷改名進 golden root → ④ 清掉 ephemeral 標記 → ⑤ 刪掉舊 golden。
/// ②〜④ 任一步失敗就逆序撤回，工作複本回原位、仍可 `destroy`，舊 golden 回原名；撤回本身失敗時擲
/// ``GoldenSealerError/rollbackIncomplete(cause:stranded:)``、列出留在原地要手動處理的位置。中途行程被殺時，
/// 留下的若不是可 `destroy` 的複本，就是留在 golden root 內的完整 golden，不會有清了標記卻落在 root 外的
/// bundle。
///
/// **不判的事**：guest 有沒有乾淨關機（`run` 不留停止原因）由呼叫端負責。
public struct GoldenSealer: Sendable {

	// MARK: Public

	/// 封存的結果。
	public struct Outcome: Sendable {

		/// 新 golden。
		public let golden: GoldenBundle

		/// replacing 換下、但沒能刪掉的舊 golden 位置；正常為 `nil`。
		public let leftover: URL?
	}

	/// 封存 `workingCopy` 成 `<goldenRoot>/<alias>.bundle`（別名已有時沿用既有的那個位置）。
	/// - Parameters:
	///   - workingCopy: 烤好、已關機的可拋複本。
	///   - alias: golden 別名。
	///   - goldenRoot: golden root；不存在時建立。
	///   - recipes: 烤製用的步驟檔，指紋寫進來源紀錄。
	///   - toolExecutable: 執行封存的執行檔，指紋寫進來源紀錄；讀不到時該欄留空。
	///   - replacing: 別名已有 golden 時覆寫。
	/// - Returns: 新 golden，與（少見的）沒刪掉的舊 golden 位置。
	/// - Throws: ``GoldenSealerError``、``EphemeralBundleError``、``MacGuestBundleLockError``、
	///   ``GoldenBundleError``（replacing 的對象不是 golden），或寫檔錯誤。
	public func seal(
		_ workingCopy: EphemeralBundle,
		alias: String,
		goldenRoot: URL,
		recipes: [URL] = [],
		toolExecutable: URL? = nil,
		replacing: Bool = false
	) throws -> Outcome {
		guard
			!alias.isEmpty,
			!alias.contains("/"),
			!alias.hasPrefix(".")
		else {
			throw GoldenSealerError.invalidAlias(alias)
		}
		let fingerprints: [GoldenProvenance.Recipe] = try recipes.map(Self.fingerprint(of:))
		try Self.requireDirectory(workingCopy.bundle)
		let lock: MacGuestBundleLock = try .init(bundle: workingCopy.bundle)
		defer { lock.release() }
		_ = try EphemeralBundle.load(from: workingCopy.bundle)
		let metadata: BundleMetadata = try JSONDecoder().decode(
			BundleMetadata.self,
			from: Data(contentsOf: MacGuestBundleLayout.metadata(in: workingCopy.bundle))
		)
		let existing: URL? = try Self.replaceableEntry(for: alias, in: goldenRoot, replacing: replacing)
		let destination: URL = existing ?? goldenRoot.appending(component: alias + ".bundle")
		try Self.prepareRoot(goldenRoot, for: workingCopy.bundle, destination: destination)
		let provenance: GoldenProvenance = .init(
			base: metadata.clonedFrom,
			sealedAt: now(),
			toolSHA256: Self.hexSHA256(ofFileAt: toolExecutable),
			recipes: fingerprints
		)
		let replaced: Displaced? = existing.map {
			Displaced(existing: $0, aside: goldenRoot.appending(component: ".\(alias).replaced-\(UUID().uuidString)"))
		}
		try promote(workingCopy.bundle, to: destination, displacing: replaced, metadata: metadata, provenance: provenance)
		var leftover: URL?
		if let replaced {
			do {
				try FileManager.default.removeItem(at: replaced.aside)
			} catch {
				leftover = replaced.aside
			}
		}
		return Outcome(golden: GoldenBundle(bundle: destination), leftover: leftover)
	}

	/// - Parameters:
	///   - now: 來源紀錄的封存時間；測試注入固定值。
	///   - writeMetadata: 寫 `metadata.json` 的方式；測試注入失敗以驗撤回。預設原子寫入。
	public init(
		now: @escaping @Sendable () -> Date = { Date() },
		writeMetadata: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
	) {
		self.now = now
		self.writeMetadata = writeMetadata
	}

	// MARK: Private

	/// replacing 時被換下的舊 golden：原位置與暫放的隱藏名。
	private struct Displaced {

		/// 舊 golden 的原位置。
		fileprivate let existing: URL

		/// golden root 內暫放用的隱藏名。
		fileprivate let aside: URL
	}

	/// 一步撤回：做不成時東西留在 `stranded`。
	private typealias UndoStep = (stranded: URL, action: () throws -> Void)

	/// 小寫 hex 的 SHA256。
	/// - Parameter data: 內容。
	/// - Returns: 64 字元的小寫 hex。
	private static func hexSHA256(of data: Data) -> String {
		SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
	}

	/// 檔案的 SHA256；沒給或讀不到（例如執行檔已被替換）時為 `nil`：工具指紋只供稽核，不因此擋下封存。
	/// - Parameter url: 檔案。
	/// - Returns: 64 字元的小寫 hex，或 `nil`。
	private static func hexSHA256(ofFileAt url: URL?) -> String? {
		guard let url else { return nil }
		do {
			return try hexSHA256(of: Data(contentsOf: url))
		} catch {
			return nil
		}
	}

	/// 路徑本身（不跟隨 symlink）必須是目錄：改名搬的是路徑本身，symlink 會讓實體留在原地。
	/// - Parameter url: 要檢查的路徑。
	/// - Throws: ``GoldenSealerError/notADirectory(_:)``，或讀不到屬性的錯誤。
	private static func requireDirectory(_ url: URL) throws {
		let attributes: [FileAttributeKey: Any] = try FileManager.default.attributesOfItem(atPath: url.path)
		guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw GoldenSealerError.notADirectory(url) }
	}

	/// 路徑所在的卷（`st_dev`）；不跟隨最後一段 symlink，呼叫端要比目標時先自行解析。
	/// - Parameter url: 路徑。
	/// - Returns: 卷號。
	/// - Throws: 讀不到屬性的錯誤。
	private static func volume(of url: URL) throws -> Int? {
		try FileManager.default.attributesOfItem(atPath: url.path)[.systemNumber] as? Int
	}

	/// 讀步驟檔、算指紋。
	/// - Parameter recipe: 步驟檔。
	/// - Returns: 檔名與 SHA256。
	/// - Throws: ``GoldenSealerError/recipeUnreadable(_:)``。
	private static func fingerprint(of recipe: URL) throws -> GoldenProvenance.Recipe {
		let data: Data
		do {
			data = try Data(contentsOf: recipe)
		} catch {
			throw GoldenSealerError.recipeUnreadable(recipe)
		}
		return .init(name: recipe.lastPathComponent, contentSHA256: hexSHA256(of: data))
	}

	/// 別名在 root 內已佔用的位置，依 golden 別名的解析順序：先 `<alias>`、再 `<alias>.bundle`。
	/// 已佔用時必須帶 replacing，且佔用者必須是 golden 目錄本身。
	/// - Parameters:
	///   - alias: 別名。
	///   - goldenRoot: golden root。
	///   - replacing: 是否允許取代。
	/// - Returns: 要被取代的既有 golden；別名沒被佔用時為 `nil`。
	/// - Throws: ``GoldenSealerError``、``GoldenBundleError``。
	private static func replaceableEntry(for alias: String, in goldenRoot: URL, replacing: Bool) throws -> URL? {
		let candidates: [URL] = [goldenRoot.appending(component: alias), goldenRoot.appending(component: alias + ".bundle")]
		guard let existing: URL = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
			return nil
		}
		guard replacing else { throw GoldenSealerError.aliasExists(existing) }
		try requireDirectory(existing)
		_ = try GoldenBundle.load(from: existing)
		return existing
	}

	/// 建 golden root（不存在時）並確認它與工作複本同卷——封存靠同卷改名。
	/// - Parameters:
	///   - goldenRoot: golden root；比對卷時跟隨 symlink。
	///   - source: 工作複本。
	///   - destination: 封存後的位置，只用於錯誤訊息。
	/// - Throws: ``GoldenSealerError/crossVolume(source:destination:)``，或建目錄、讀屬性的錯誤。
	private static func prepareRoot(_ goldenRoot: URL, for source: URL, destination: URL) throws {
		try FileManager.default.createDirectory(at: goldenRoot, withIntermediateDirectories: true)
		guard try volume(of: source) == volume(of: goldenRoot.resolvingSymlinksInPath()) else {
			throw GoldenSealerError.crossVolume(source: source, destination: destination)
		}
	}

	/// 同卷改名、目的地不得已存在（`renamex_np` 的 `RENAME_EXCL`，檢查與改名之間沒有空窗）。
	/// - Parameters:
	///   - source: 來源。
	///   - destination: 目的地。
	/// - Throws: ``GoldenSealerError``。
	private static func move(_ source: URL, to destination: URL) throws {
		guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) != 0 else { return }
		let code: Int32 = errno
		switch code {
		case EEXIST:
			throw GoldenSealerError.aliasExists(destination)
		case EXDEV:
			throw GoldenSealerError.crossVolume(source: source, destination: destination)
		default:
			throw GoldenSealerError.renameFailed(errno: code)
		}
	}

	/// 逆序撤回已做的步驟，再把來源紀錄還原成封存前的樣子。
	/// - Parameters:
	///   - undo: 已做步驟的撤回，依做的順序。
	///   - inherited: 封存前工作複本的來源紀錄內容；原本沒有為 `nil`。
	///   - source: 工作複本的原位置。
	///   - destination: 工作複本改名後的位置。
	///   - cause: 原本的失敗。
	/// - Returns: 要擲出的錯誤：全數撤回時為 `cause`，否則為 ``GoldenSealerError/rollbackIncomplete(cause:stranded:)``。
	private static func rollBack(
		_ undo: [UndoStep],
		restoring inherited: Data?,
		source: URL,
		destination: URL,
		cause: any Error
	) -> any Error {
		var stranded: [URL] = []
		for step in undo.reversed() {
			do {
				try step.action()
			} catch {
				stranded.append(step.stranded)
			}
		}
		// 工作複本搬不回原位時，原路徑可能已被別人佔用：來源紀錄改在留下的那份上還原、不碰原路徑。
		let home: URL = stranded.contains(destination) ? destination : source
		do {
			try restore(inherited, at: MacGuestBundleLayout.provenance(in: home))
		} catch {
			if !stranded.contains(home) {
				stranded.append(home)
			}
		}
		guard stranded.isEmpty else {
			return GoldenSealerError.rollbackIncomplete(cause: String(describing: cause), stranded: stranded)
		}
		return cause
	}

	/// 把來源紀錄還原成封存前的樣子：原本有就寫回、原本沒有就刪掉。
	/// - Parameters:
	///   - inherited: 封存前的內容。
	///   - url: 來源紀錄的位置。
	/// - Throws: 寫檔或刪檔的錯誤。
	private static func restore(_ inherited: Data?, at url: URL) throws {
		if let inherited {
			try inherited.write(to: url, options: .atomic)
		} else {
			try FileManager.default.removeItem(at: url)
		}
	}

	/// 來源紀錄的封存時間來源。
	private let now: @Sendable () -> Date

	/// 寫 `metadata.json` 的方式。
	private let writeMetadata: @Sendable (Data, URL) throws -> Void

	/// 寫來源紀錄、（replacing 時）把舊 golden 移到隱藏名、改名進 golden root、清掉 ephemeral 標記；
	/// 任一步失敗就逆序撤回（見 ``rollBack(_:restoring:source:destination:cause:)``）。
	/// - Parameters:
	///   - source: 工作複本。
	///   - destination: 封存後的位置。
	///   - replaced: 要被換下的舊 golden；不取代時為 `nil`。
	///   - metadata: 工作複本的 metadata。
	///   - provenance: 要寫入的來源紀錄。
	/// - Throws: 撤回後的錯誤。
	private func promote(
		_ source: URL,
		to destination: URL,
		displacing replaced: Displaced?,
		metadata: BundleMetadata,
		provenance: GoldenProvenance
	) throws {
		let provenanceURL: URL = MacGuestBundleLayout.provenance(in: source)
		let inherited: Data? = FileManager.default.fileExists(atPath: provenanceURL.path)
			? try Data(contentsOf: provenanceURL)
			: nil
		try GoldenProvenance.makeEncoder().encode(provenance).write(to: provenanceURL, options: .atomic)
		var undo: [UndoStep] = []
		do {
			if let replaced {
				try Self.move(replaced.existing, to: replaced.aside)
				undo.append((replaced.aside, { try Self.move(replaced.aside, to: replaced.existing) }))
			}
			try Self.move(source, to: destination)
			undo.append((destination, { try Self.move(destination, to: source) }))
			var sealed: BundleMetadata = metadata
			sealed.ephemeral = nil
			sealed.clonedFrom = nil
			try writeMetadata(JSONEncoder().encode(sealed), MacGuestBundleLayout.metadata(in: destination))
		} catch {
			throw Self.rollBack(undo, restoring: inherited, source: source, destination: destination, cause: error)
		}
	}
}
