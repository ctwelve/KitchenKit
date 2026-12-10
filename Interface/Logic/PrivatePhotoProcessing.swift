// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Shared preparation for explicitly selected private still images.
public enum PrivatePhotoProcessing {
  public static let maximumInputBytes = 20 * 1_024 * 1_024
  public static let maximumPixelSize = 2_400

  /// Encodes only decoded pixels, never source filename, location, or other metadata.
  public static func normalizedJPEG(_ data: Data) throws -> Data {
    guard !data.isEmpty, data.count <= maximumInputBytes,
          let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
          ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
    return try PrivatePhotoJPEGEncoder.encode(image)
  }

  static func isUsableJPEG(_ data: Data) -> Bool {
    guard !data.isEmpty, data.count <= maximumInputBytes,
          let source = CGImageSourceCreateWithData(data as CFData, nil),
          CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
    return max(image.width, image.height) <= maximumPixelSize
  }
}
