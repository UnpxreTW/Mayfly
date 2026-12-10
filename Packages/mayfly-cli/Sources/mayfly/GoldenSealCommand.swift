//
//  mayfly
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import ArgumentParser
import Foundation
import MachineKit
import NymphKit

/// `mayfly golden seal <working-copy> <alias>`：分階段烤製的最後一步，把可拋複本封存成 golden。
///
/// 烤製的前幾步沿用既有指令：`mayfly clone <base> <working-copy>` 準備、`mayfly run <working-copy>`
/// 開機、呼叫端自己 ssh 做事並在 guest 內關機；不要了就 `mayfly destroy <working-copy>`。
/// 編排在 ``GoldenSealer``，這層只做 argv 與輸出。成功時 stdout 印一行新 golden 的路徑。
internal struct GoldenSealCommand: ParsableCommand {

	internal static let configuration: CommandConfiguration = .init(
		commandName: "seal",
		abstract: "Seal a baked disposable copy into a golden bundle under the golden root.",
		discussion: """
			The working copy must be made by `mayfly clone`, and the guest must already be shut down: \
			seal cannot tell whether the guest stopped cleanly. Seal refuses a working copy that a \
			`mayfly run` or the nymph daemon is still running (versions that hold the bundle lock). \
			It writes provenance.json (base, seal time, tool and recipe SHA256) into the bundle, \
			moves it to <golden root>/<alias>.bundle (or the existing alias location when replacing) \
			on the same volume, and clears the disposable \
			mark. On failure the working copy stays where it was and can still be destroyed. \
			The nymph daemon resolves golden aliases on each spawn, so a running daemon picks up \
			the new alias without a restart.
			"""
	)

	/// 烤好的可拋複本。
	@Argument(help: "Path to the baked disposable copy (made by `mayfly clone`).")
	internal var workingCopy: String

	/// 新 golden 的別名。
	@Argument(help: "Golden alias to create under the golden root.")
	internal var alias: String

	/// 烤製用的步驟檔，可重複給。
	@Option(
		name: .customLong("recipe"),
		help: "Recipe file used for the bake; its SHA256 goes into provenance.json. Repeatable."
	)
	internal var recipes: [String] = []

	/// 別名已有 golden 時覆寫。
	@Flag(help: "Replace the golden if the alias already exists; the previous bundle is deleted.")
	internal var replace: Bool = false

	/// 紀錄門檻（`--log-level`；未給時看 `LOG_LEVEL`）。
	@OptionGroup
	internal var logging: LoggingOptions

	/// 進入點：見型別說明。
	internal func run() throws {
		guard let goldenRoot: URL = GoldenResolver.fromEnvironment().goldenRoot else {
			throw ValidationError("no golden root is configured; set MAYFLY_GOLDEN_ROOT.")
		}
		let workingCopyBundle: EphemeralBundle = try .load(from: URL(fileURLWithPath: workingCopy))
		let outcome: GoldenSealer.Outcome = try GoldenSealer().seal(
			workingCopyBundle,
			alias: alias,
			goldenRoot: goldenRoot,
			recipes: recipes.map { URL(fileURLWithPath: $0) },
			toolExecutable: Bundle.main.executableURL,
			replacing: replace
		)
		if let leftover: URL = outcome.leftover {
			CommandOutput.logger.log(level: .warning, "could not delete the replaced golden at \(leftover.path)")
		}
		CommandOutput.write(outcome.golden.bundle.path)
	}
}
