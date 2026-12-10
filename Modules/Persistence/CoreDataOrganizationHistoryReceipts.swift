// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension CoreDataRecipeOrganizationRepository {
  func appendHistoryReceipt(_ receipt: RecipeOrganizationHistoryReceipt, recovery: Bool,
                            context: NSManagedObjectContext) throws {
    let delivery = receipt.delivery
    let receiptID = recovery ? delivery.token.recoveryReceiptID : delivery.token.receiptID
    let action = OrganizationAction(id: receiptID, authoredAt: delivery.command.authoredAt,
      observed: [], payload: OrganizationHistoryReceiptPayload(version: 1, receipt: receipt))
    try historyReceiptStore(recovery: recovery).append(action, in: delivery.scope.kitchenID, context: context) {
      guard $0.checkpoints.isEmpty else { throw RecipeOrganizationHistoryError.invalidEvidence }
      _ = try OrganizationEvidence($0.actions)
    }
  }

  func historyReceiptStore(recovery: Bool = false) -> OrganizationStore<OrganizationHistoryReceiptPayload> {
    OrganizationStore(modelContainer: container,
      namespace: recovery ? "organization-history-recoveries-v1" : "organization-history-receipts-v1",
      recipeID: { _ in nil })
  }

  func historyReceipts(in kitchenID: Kitchen.ID, context: NSManagedObjectContext, recovery: Bool = false)
    throws -> [RecipeOrganizationHistoryReceipt] {
    let snapshot = try historyReceiptStore(recovery: recovery).load(in: kitchenID, context: context)
    guard snapshot.checkpoints.isEmpty else { throw RecipeOrganizationHistoryError.invalidEvidence }
    let evidence = try OrganizationEvidence(snapshot.actions)
    return try evidence.actions.map { action in
      let token = action.payload.receipt.delivery.token
      guard action.payload.version == 1, action.id == (recovery ? token.recoveryReceiptID : token.receiptID),
            action.payload.receipt.delivery.scope.kitchenID == kitchenID else {
        throw RecipeOrganizationHistoryError.invalidEvidence
      }
      return action.payload.receipt
    }
  }

  func validAuthorityAnchor(_ anchor: RecipeAuthorityHistoryChange, seen: inout Set<UUID>,
                            receipt: RecipeOrganizationHistoryReceipt, receipts: [RecipeOrganizationHistoryReceipt],
                            context: NSManagedObjectContext) throws -> Bool {
    guard seen.insert(anchor.anchorID).inserted else { return true }
    return try authorityHistoryIsEligible(anchor, scope: receipt.delivery.scope, token: receipt.delivery.token,
      receipts: receipts, context: context)
  }
}

struct OrganizationHistoryReceiptPayload: OrganizationPayload {
  let version: Int
  let receipt: RecipeOrganizationHistoryReceipt
  var compactableRegister: String? { nil }
}
