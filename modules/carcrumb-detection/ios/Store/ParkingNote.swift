import Foundation

/// The user's own text for a park ("B2, mavi kolon"; docs/DECISIONS.md "Otopark notu"). Pure
/// rules shared by `GRDBDetectionStore` and `InMemoryDetectionStore`.
///
/// Privacy: free text. Kept only in SQLite and shown in the app; never logged, never in the
/// park notification, `state.json`, the decision log or a sensor trace.
public enum ParkingNote {
  /// Unicode scalars (code points), as SQLite's length() and `PARKING_NOTE_MAX_LENGTH` in
  /// src/CarCrumbDetection.types.ts.
  public static let maxLength = 80

  /// The text to store: line breaks (CR LF counts as one) and other control characters become
  /// spaces, surrounding whitespace is removed. nil: no note (nil or nothing left). Throws
  /// `ParkingNoteError.tooLong` when more than `maxLength` scalars are left (never cut).
  public static func normalize(_ text: String?) throws -> String? {
    guard let text else { return nil }
    let space: Unicode.Scalar = " "
    var scalars = String.UnicodeScalarView()
    var afterCR = false
    for scalar in text.unicodeScalars {
      let endsCRLF = afterCR && scalar == "\n"
      afterCR = scalar == "\r"
      if endsCRLF { continue }
      scalars.append(isControl(scalar) ? space : scalar)
    }
    guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
          let last = scalars.lastIndex(where: { !$0.properties.isWhitespace })
    else { return nil }
    let trimmed = String.UnicodeScalarView(scalars[first...last])
    guard trimmed.count <= maxLength else { throw ParkingNoteError.tooLong }
    return String(trimmed)
  }

  /// Also NUL, at which SQLite's length() would stop counting. Format characters (the joiner
  /// inside an emoji) are not control characters and stay.
  private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .control, .lineSeparator, .paragraphSeparator: return true
    default: return false
    }
  }
}

/// Why a note was refused. Nothing was written. Never contains the text.
public enum ParkingNoteError: String, Error, Equatable, Sendable {
  case tooLong
  /// No park with that id (deleted, pruned or replaced meanwhile); `setTripParkingNote`: the trip
  /// has no park and is not being parked.
  case parkingNotFound
}
