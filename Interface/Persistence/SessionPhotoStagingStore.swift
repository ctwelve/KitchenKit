// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Recoverable, device-local picker work. A batch does not become Session evidence until accepted.
public struct StagedSessionPhotoBatch: Codable, Equatable, Identifiable, Sendable {
  public enum Phase: String, Codable, Sendable { case review, approved, detached }

  public let id: UUID
  public let sessionID: CookingSession.ID
  public let authoredAt: Date
  public let failedSelections: Int
  public var photos: [SessionPhoto]
  public internal(set) var phase: Phase
  public internal(set) var transfer: StagedSessionPhotoTransfer?

  public var intention: SessionFactIntention {
    SessionFactIntention(id: .init(rawValue: id), sessionID: sessionID, authoredAt: authoredAt)
  }
}

/// The exact destination and attachment batch reserved before creating a Continuation.
public struct StagedSessionPhotoTransfer: Codable, Equatable, Sendable {
  let sourceBatchID: UUID
  let destinationBatchID: UUID
  public let destinationSessionID: CookingSession.ID
  public let startedAt: Date
}

/// The ordered batch manifest and exact JPEGs survive launch and explicit retry.
/// Removing a batch only removes its private staging copies, never accepted assets.
@MainActor
public final class SessionPhotoStagingStore {
  private struct Document: Codable {
    let version: Int
    let batches: [StagedSessionPhotoBatch]
  }

  private let directory: URL
  private var manifest: URL { directory.appendingPathComponent("PhotoBatches.json") }

  public init(directory: URL) { self.directory = directory }

  public func load() throws -> [StagedSessionPhotoBatch] {
    let content: Data
    do { content = try Data(contentsOf: manifest) } catch let error as CocoaError
      where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) { return [] }
    let document = try JSONDecoder().decode(Document.self, from: content)
    let batches = document.batches
    let photoIDs = batches.flatMap(\.photos).map(\.id)
    guard document.version == 1, Set(batches.map(\.id)).count == batches.count,
          Set(photoIDs).count == photoIDs.count,
          batches.allSatisfy({ !$0.photos.isEmpty && $0.failedSelections >= 0 }) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return batches
  }

  public func stage(_ inputs: [SessionPhotoInput], sessionID: CookingSession.ID, failedSelections: Int,
                    at authoredAt: Date) throws -> StagedSessionPhotoBatch {
    let batches = try load()
    let retained = Set(batches.flatMap(\.photos).map(\.id))
    let incoming = Set(inputs.map(\.photo.id))
    guard !inputs.isEmpty, failedSelections >= 0, incoming.count == inputs.count,
          retained.isDisjoint(with: incoming) else {
      throw CookingSessionLogicError.invalidIntention
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for input in inputs {
      guard SessionDigest.sha256(input.jpeg) == input.photo.digest,
            PrivatePhotoProcessing.isUsableJPEG(input.jpeg) else { throw CookingSessionLogicError.invalidIntention }
      try input.jpeg.write(to: bytesURL(input.photo.id), options: .atomic)
    }
    let batch = StagedSessionPhotoBatch(id: UUID(), sessionID: sessionID, authoredAt: authoredAt,
      failedSelections: failedSelections, photos: inputs.map(\.photo), phase: .review)
    try persist(batches + [batch])
    return batch
  }

  /// Caption and target remain mutable only before consenting to delivery.
  public func edit(_ batchID: UUID, photoID: SessionPhoto.ID, caption: String?, target: SessionProgressTarget?) throws {
    var batches = try load()
    guard let batch = batches.firstIndex(where: { $0.id == batchID && $0.phase == .review && $0.transfer == nil }),
          let index = batches[batch].photos.firstIndex(where: { $0.id == photoID }) else {
      throw CookingSessionLogicError.invalidIntention
    }
    batches[batch].photos[index].caption = caption
    batches[batch].photos[index].target = target
    try persist(batches)
  }

  public func approve(_ batchID: UUID) throws {
    try transition(batchID, from: .review, to: .approved)
  }

  public func detach(_ batchID: UUID) throws {
    try transition(batchID, from: .approved, to: .detached)
  }

  public func inputs(for batch: StagedSessionPhotoBatch) throws -> [SessionPhotoInput] {
    try batch.photos.map { photo in
      try SessionPhotoInput(id: photo.id, jpeg: bytes(for: photo), caption: photo.caption, target: photo.target,
        sourceSessionID: photo.sourceSessionID)
    }
  }

  public func bytes(for photo: SessionPhoto) throws -> Data {
    let bytes = try Data(contentsOf: bytesURL(photo.id))
    guard SessionDigest.sha256(bytes) == photo.digest else { throw CocoaError(.fileReadCorruptFile) }
    return bytes
  }

  public func reserveTransfer(_ batchID: UUID, from sourceSessionID: CookingSession.ID,
                              at time: Date) throws -> StagedSessionPhotoTransfer {
    var batches = try load()
    guard let index = batches.firstIndex(where: {
      $0.id == batchID && $0.sessionID == sourceSessionID && $0.phase != .approved
    }) else { throw CookingSessionLogicError.invalidIntention }
    if let transfer = batches[index].transfer { return transfer }
    let transfer = StagedSessionPhotoTransfer(sourceBatchID: batchID, destinationBatchID: UUID(),
      destinationSessionID: .init(), startedAt: time)
    batches[index].transfer = transfer
    try persist(batches)
    return transfer
  }

  /// Applies the staging effect idempotently after acceptance of the reserved Continuation.
  public func completeTransfer(_ transfer: StagedSessionPhotoTransfer, into session: CookingSessionProjection) throws {
    var batches = try load()
    guard session.id == transfer.destinationSessionID, session.startedAt == transfer.startedAt else {
      throw CookingSessionLogicError.invalidIntention
    }
    if batches.contains(where: { $0.id == transfer.destinationBatchID && $0.sessionID == session.id }) { return }
    guard let index = batches.firstIndex(where: { $0.id == transfer.sourceBatchID && $0.transfer == transfer }) else {
      throw CookingSessionLogicError.invalidIntention
    }
    batches[index] = try transferredBatch(batches[index], into: session, id: transfer.destinationBatchID,
      at: transfer.startedAt)
    try persist(batches)
  }

  /// Moves unaccepted work only, with a fresh publication identity and exact target mapping.
  public func transfer(_ batchID: UUID, into session: CookingSessionProjection, at now: Date) throws {
    var batches = try load()
    guard let index = batches.firstIndex(where: { $0.id == batchID && $0.transfer == nil }) else {
      throw CookingSessionLogicError.invalidIntention
    }
    batches[index] = try transferredBatch(batches[index], into: session, id: UUID(), at: now)
    try persist(batches)
  }

  private func transferredBatch(_ source: StagedSessionPhotoBatch, into session: CookingSessionProjection,
                                id: UUID, at time: Date) throws -> StagedSessionPhotoBatch {
    guard source.phase != .approved, session.disposition == .ordinary, session.lifecycle == .active,
          session.sourceSessionID == source.sessionID,
          let mappings = session.snapshot.continuationBaseline?.targetMappings else {
      throw CookingSessionLogicError.invalidIntention
    }
    let photos = try source.photos.map { photo in
      let target = try photo.target.map { target in
        guard let mapped = mappings.first(where: { $0.sourceTarget == target })?.target else {
          throw CookingSessionLogicError.invalidIntention
        }
        return mapped
      }
      return SessionPhoto(id: photo.id, digest: photo.digest, caption: photo.caption, target: target,
        sourceSessionID: source.sessionID)
    }
    return StagedSessionPhotoBatch(id: id, sessionID: session.id, authoredAt: time,
      failedSelections: source.failedSelections, photos: photos, phase: .review)
  }

  public func remove(_ batchID: UUID) throws {
    let batches = try load()
    guard let batch = batches.first(where: { $0.id == batchID }) else { return }
    try persist(batches.filter { $0.id != batchID })
    for photo in batch.photos { try? FileManager.default.removeItem(at: bytesURL(photo.id)) }
  }

  public func reset() throws {
    do { try FileManager.default.removeItem(at: directory) } catch let error as CocoaError
      where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) { return }
  }

  private func transition(_ id: UUID, from: StagedSessionPhotoBatch.Phase,
                          to destination: StagedSessionPhotoBatch.Phase) throws {
    var batches = try load()
    guard let index = batches.firstIndex(where: { $0.id == id && $0.phase == from && $0.transfer == nil }) else {
      throw CookingSessionLogicError.invalidIntention
    }
    batches[index].phase = destination
    try persist(batches)
  }

  private func persist(_ batches: [StagedSessionPhotoBatch]) throws {
    try JSONEncoder().encode(Document(version: 1, batches: batches)).write(to: manifest, options: .atomic)
  }

  private func bytesURL(_ id: SessionPhoto.ID) -> URL {
    directory.appendingPathComponent(id.rawValue.uuidString).appendingPathExtension("jpg")
  }
}
