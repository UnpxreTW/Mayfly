//
//  mayfly
//
//  Copyright © 2026 Unpxre
//  Licensed under the Apache License 2.0. See LICENSE for details.
//
//  SPDX-License-Identifier: Apache-2.0

import ArgumentParser

/// `mayfly golden`：macOS golden 的本機管理。
///
/// - `seal <working-copy> <alias>`：把烤好、已關機的可拋複本封存成 golden（見 ``GoldenSealCommand``）。
///
/// standalone：不連 daemon。
internal struct GoldenCommand: ParsableCommand {

	/// 只掛子命令、自己不做事：沒給子命令時由 ArgumentParser 印說明。
	internal static let configuration: CommandConfiguration = .init(
		commandName: "golden",
		abstract: "Manage macOS golden bundles on this machine.",
		subcommands: [
			GoldenSealCommand.self
		]
	)
}
