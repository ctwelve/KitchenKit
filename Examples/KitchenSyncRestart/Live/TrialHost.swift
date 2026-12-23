// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CloudKit
import Foundation
import KitchenKit

import Darwin

@main @MainActor struct TrialHost {
  static func main() async {
    do {
      let args = CommandLine.arguments
      guard Bundle.main.bundleIdentifier == "net.ctwelve.dev.KitchenMemory",
            args.count >= 4, args[1] == "development-355", let id = UUID(uuidString: args[2]) else {
        throw Failure(reason: "Explicit Development trial required")
      }
      let phase = args[3]
      if phase == "owner" && args.count == 4 {
        // Compare privately outside the app. Never publish this per-run value.
        print("OwnerProof " + (try await LiveTrial.resolve(id)))
        return
      }
      guard args.count == 5, args[4].count == 64, args[4].allSatisfy(\.isHexDigit) else {
        throw Failure(reason: "Expected matching per-run owner proof")
      }
      let root = FileManager.default.temporaryDirectory.appending(path: "Personal355-" + id.uuidString)
      let container = CKContainer(identifier: LiveTrial.identifier)
      let trial = LiveTrial(id: id, owner: .init(rawValue: args[4]), root: root,
                            db: container.privateCloudDatabase)
      try await trial.run(phase)
      print("Passed " + phase)
    } catch {
      let reason = (error as? Failure)?.reason ?? String(describing: type(of: error))
      print("Trial failed · \(reason) · code \((error as NSError).code)")
      exit(1)
    }
  }
}
