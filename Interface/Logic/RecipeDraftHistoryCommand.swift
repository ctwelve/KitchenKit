// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

// Keep the direction label consistent with the editor's other `move(_:by:)` operations.
// swiftlint:disable identifier_name

/// One deliberate structured edit in the current draft. Native typing is not a command.
public enum RecipeDraftHistoryCommand: Codable, Sendable {
  case removeIngredient(RecipeIngredient.ID)
  case addIngredient(IngredientSection.ID)
  case moveIngredient(RecipeIngredient.ID, by: Int)
  case addIngredientSection
  case removeIngredientSection(IngredientSection.ID)
  case moveIngredientSection(IngredientSection.ID, by: Int)

  /// Resolves the proposal and prior interpretation that the cook reviewed.
  case resolveInterpretation(IngredientTextReconciliation.Conflict, prior: RecipeIngredient, accepting: Bool)
  case setAlternatives(IngredientAlternative.ID, options: [RecipeIngredient.ID], preferred: RecipeIngredient.ID?)

  /// Keep retry fingerprints identical even when the process hash seed changes.
  public static func alternatives(_ group: IngredientAlternative.ID, options: Set<RecipeIngredient.ID>,
                                  preferred: RecipeIngredient.ID?) -> Self {
    .setAlternatives(group, options: options.sorted { $0.rawValue.uuidString < $1.rawValue.uuidString },
                     preferred: preferred)
  }
  case ingredientPrecision(RecipeIngredient.ID, RecipeDraftIngredientChoice)

  case addInstructionSection
  case removeInstructionSection(InstructionSection.ID)
  case moveInstructionSection(InstructionSection.ID, by: Int)
  /// Nil chooses the last section or creates an untitled section and first step together.
  case addInstructionStep(InstructionSection.ID?)
  case removeInstructionStep(InstructionStep.ID)
  case moveInstructionStep(InstructionStep.ID, by: Int)
  case setInstructionTemperature(InstructionStep.ID, from: RecipeTemperature?, to: RecipeTemperature?)

  case addEquipment
  case removeEquipment(EquipmentItem.ID)
  case moveEquipment(EquipmentItem.ID, by: Int)
  case setEquipmentOptional(EquipmentItem.ID, Bool)
  case changeEquipmentQuantity(EquipmentItem.ID, RecipeDraftQuantityChoice)

  case setYieldScaling(Bool)
  case changeYieldQuantity(RecipeDraftQuantityChoice)

  /// Reviews the existing source statement without changing its authorship.
  case reaffirmClaim(RecipeClaim, context: RecipeClaimReviewContext)
  /// Replaces wording with an explicitly cook-authored statement and optional basis.
  case correctClaim(RecipeClaim, context: RecipeClaimReviewContext, wording: String, basis: String?, author: String?)
  case removeClaim(RecipeClaim)

  case addComponent(RecipeComponentLink)
  case editComponent(from: RecipeComponentLink, to: RecipeComponentLink)
  case removeComponent(RecipeComponentLink.ID)

  var action: RecipeDraftHistoryAction {
    switch self {
    case .removeIngredient: .removeIngredient
    case .addIngredient: .addIngredient
    case .moveIngredient: .moveIngredient
    case .addIngredientSection: .addIngredientSection
    case .removeIngredientSection: .removeIngredientSection
    case .moveIngredientSection: .moveIngredientSection
    case .resolveInterpretation(_, _, let accepting): accepting ? .acceptInterpretation : .keepDetails
    case .setAlternatives: .alternatives
    case .ingredientPrecision(_, let choice): choice.action
    case .addInstructionSection: .addInstructionSection
    case .removeInstructionSection: .removeInstructionSection
    case .moveInstructionSection: .moveInstructionSection
    case .addInstructionStep: .addInstructionStep
    case .removeInstructionStep: .removeInstructionStep
    case .moveInstructionStep: .moveInstructionStep
    case .setInstructionTemperature: .instructionTemperature
    case .addEquipment: .addEquipment
    case .removeEquipment: .removeEquipment
    case .moveEquipment: .moveEquipment
    case .setEquipmentOptional: .equipmentOptional
    case .changeEquipmentQuantity: .equipmentQuantity
    case .setYieldScaling: .yieldScaling
    case .changeYieldQuantity: .yieldQuantity
    case .reaffirmClaim: .reaffirmClaim
    case .correctClaim: .correctClaim
    case .removeClaim: .removeClaim
    case .addComponent: .addComponent
    case .editComponent: .editComponent
    case .removeComponent: .removeComponent
    }
  }
}

/// Discrete quantity controls, separate from native numeral or wording input.
public enum RecipeDraftQuantityChoice: Codable, Sendable {
  case kind(QuantityExpression.Kind)
  case adjust(bound: Bound, by: Int)

  public enum Bound: String, Codable, Sendable {
    case lower
    case upper
  }
}

/// Discrete ingredient controls. Package quantity is distinct from the row's quantity.
public enum RecipeDraftIngredientChoice: Codable, Sendable {
  case presentation(RecipeIngredient.PresentationMode)
  case optional(Bool)
  case scaling(RecipeIngredient.ScalingBehavior)
  case quantity(RecipeDraftQuantityChoice)
  case packageQuantity(RecipeDraftQuantityChoice)
  case addPackage
  case removePackage

  var action: RecipeDraftHistoryAction {
    switch self {
    case .presentation: .ingredientPresentation
    case .optional: .ingredientOptional
    case .scaling: .ingredientScaling
    case .quantity: .ingredientQuantity
    case .packageQuantity: .packageQuantity
    case .addPackage: .addPackage
    case .removePackage: .removePackage
    }
  }
}

/// Stable action vocabulary for the initiating window's localized history.
public enum RecipeDraftHistoryAction: String, Codable, Sendable {
  case removeIngredient = "remove-ingredient"
  case addIngredient = "add-ingredient"
  case moveIngredient = "move-ingredient"
  case addIngredientSection = "add-ingredient-section"
  case removeIngredientSection = "remove-ingredient-section"
  case moveIngredientSection = "move-ingredient-section"
  case acceptInterpretation = "accept-interpretation"
  case keepDetails = "keep-details"
  case ingredientPresentation = "ingredient-presentation"
  case ingredientOptional = "ingredient-optional"
  case ingredientScaling = "ingredient-scaling"
  case ingredientQuantity = "ingredient-quantity"
  case packageQuantity = "package-quantity"
  case addPackage = "add-package"
  case removePackage = "remove-package"
  case addInstructionSection = "add-instruction-section"
  case removeInstructionSection = "remove-instruction-section"
  case moveInstructionSection = "move-instruction-section"
  case addInstructionStep = "add-instruction-step"
  case removeInstructionStep = "remove-instruction-step"
  case moveInstructionStep = "move-instruction-step"
  case alternatives
  case instructionTemperature = "instruction-temperature"
  case addEquipment = "add-equipment"
  case removeEquipment = "remove-equipment"
  case moveEquipment = "move-equipment"
  case equipmentOptional = "equipment-optional"
  case equipmentQuantity = "equipment-quantity"
  case yieldScaling = "yield-scaling"
  case yieldQuantity = "yield-quantity"
  case reaffirmClaim = "reaffirm-claim"
  case correctClaim = "correct-claim"
  case removeClaim = "remove-claim"
  case addComponent = "add-component"
  case editComponent = "edit-component"
  case removeComponent = "remove-component"
  case addHeroPhoto = "add-hero-photo"
  case replaceHeroPhoto = "replace-hero-photo"
  case removeHeroPhoto = "remove-hero-photo"
  case addGalleryPhotos = "add-gallery-photos"
  case removeGalleryPhoto = "remove-gallery-photo"
  case moveGalleryPhoto = "move-gallery-photo"
}

/// Presentation metadata shared between draft delivery and the native scene adapter.
public struct RecipeDraftHistoryPresentation: Codable, Sendable {
  public static let family = "kitchenmemory.recipe-draft.action"
  public let draftID: UUID
  public let action: RecipeDraftHistoryAction
  let commandID: UUID
}

// swiftlint:enable identifier_name
