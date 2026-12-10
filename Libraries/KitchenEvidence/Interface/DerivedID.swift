// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation

/// Stable child identity for retries of the same root operation.
package func derivedID(namespace: UUID, kind: String, source: UUID) -> UUID {
  var input = Data()
  var namespaceBytes = namespace.uuid
  var sourceBytes = source.uuid
  withUnsafeBytes(of: &namespaceBytes) { input.append(contentsOf: $0) }
  input.append(contentsOf: kind.utf8)
  withUnsafeBytes(of: &sourceBytes) { input.append(contentsOf: $0) }
  var bytes = Array(SHA256.hash(data: input).prefix(16))
  bytes[6] = (bytes[6] & 0x0F) | 0x80
  bytes[8] = (bytes[8] & 0x3F) | 0x80
  return UUID(uuid: (
    bytes[0], bytes[1], bytes[2], bytes[3],
    bytes[4], bytes[5], bytes[6], bytes[7],
    bytes[8], bytes[9], bytes[10], bytes[11],
    bytes[12], bytes[13], bytes[14], bytes[15]
  ))
}
