import Foundation
#if CARCRUMB_SPM
import CarCrumbDetection
#endif

/// Parking history rules (docs/DECISIONS.md, "Hata dengesi"), as a pure decision shared by
/// `GRDBDetectionStore` and `InMemoryDetectionStore` so both behave identically.
///
/// ## Order = write order (row id), never the device clock
/// "Current" park and the "keep last 3" pruning follow the order in which parks were written
/// (AUTOINCREMENT id), not `parkedAt`. The device clock can jump (manual change, wrong time
/// after a reboot, time zone / NTP corrections); write order cannot. The user-approved rule is
/// "Arabam nerede = en yeni onaylı kayıt" (DECISIONS, 25 Nov 2026): the newest *written* park.
/// A replaced park (rule 2) is re-inserted, so it also becomes the newest row.
///
/// ## Rules
/// 1. **Uncertain trip → at most a low, automatic park** ("Bağlantısız park", 20 Dec 2026).
///    The reducer writes a low park for an `uncertain` trip only on a park confirmation; a
///    high or manual park for such a trip is rejected (`rejectedUncertainTrip`), e.g. a
///    buffered high park replayed after the trip was closed as uncertain. A trigger enforces
///    it in SQLite too (schema v5). Such a park is "unlinked" (`StoredParking.unlinked`): it is
///    shown as "Olası park (araç bağlantısı yok)". Since 22 Dec 2026 it carries the geofence
///    as a wake source while it is the newest park (`geofenceParking`).
/// 2. **Same trip: low never replaces high.** One park row per trip. A second park for the
///    same trip replaces the row, unless the stored one is `high` and the new one is `low`
///    (then the high row is kept untouched).
/// 3. **A low park without a trip cannot displace the latest high park it is not newer
///    than.** Only for `tripID == nil` (e.g. a write whose trip row is unknown): with a trip,
///    rule 2 covers the same parking event, and a park from another confirmed trip is newer
///    evidence by construction (write order). Compared at millisecond precision (what SQLite
///    keeps), so a value that round-trips through the database compares equal.
/// 4. **Keep the last 3** park rows by write order. Older rows are deleted, with one
///    exception that keeps the count at 3: the newest linked park (the previous real park of
///    the car) is never pruned while unlinked parks are newer. After 3 bus rides it stays as
///    the third row ("önceki park alternatif olarak kalır"). See `keptIDs`.
/// 5. **Manual beats automatic for the same trip** (DECISIONS "Manuel düzeltmeler"). A
///    manual park (`ParkingSource.manual`, always high) replaces the trip's park whatever its
///    confidence; an automatic park, low OR high, never replaces a manual one of the same trip
///    (`keptManual`). A park of a later trip is a newer write and becomes current (as always).
///    Rule 3 also protects it: a manual park is high, so a trip-less low park not newer than
///    it is rejected.
///
/// ## Why a newer low park is "current" across trips
/// A newer park, even a `low` one, comes from a newer trip, which suggests the car moved: the
/// older high-confidence point may be stale. The UI shows the confidence of the current park
/// (and "araç bağlantısı yok" for an unlinked one), and the previous parks (incl. an older
/// high one) stay available through `recentParkings()` as alternatives.
///
/// ## Geofence park
/// The park geofence (next trip's wake-up) follows `geofenceParking`: the newest park, high or
/// low, linked or unlinked (22 Dec 2026, kullanıcı kararı: one monitored condition, owned by the
/// most recent park). For an unlinked park it is a wake source only: which park is shown as
/// current, the confidence rules above and the alternatives in `recentParkings()` do not change.
public enum ParkingPolicy {
  public static let keepCount = 3

  public enum Decision: Equatable, Sendable {
    case insert
    /// Replace the existing park row of the same trip (its id): delete it, insert a new row.
    case replace(existingID: Int64)
    case reject(ParkingWriteOutcome)
  }

  /// - Parameters:
  ///   - tripID: resolved trip of the new park (nil = none / unknown trip).
  ///   - tripStatus: status of that trip; nil = no trip, or still open.
  ///   - sameTrip: the stored park of the same trip, if any.
  ///   - latestHigh: the most recently written stored `high` park (any trip), if any.
  public static func decide(
    _ point: ParkPoint,
    tripID: Int64?,
    tripStatus: StoredTripStatus?,
    sameTrip: StoredParking?,
    latestHigh: StoredParking?
  ) -> Decision {
    decision(for: point, source: .auto, tripID: tripID, tripStatus: tripStatus, sameTrip: sameTrip, latestHigh: latestHigh)
  }

  /// `decide` with the park's source (rule 5). A separate name, not an overload, so
  /// `ParkingPolicy.decide` stays an unambiguous function reference.
  public static func decision(
    for point: ParkPoint,
    source: ParkingSource,
    tripID: Int64?,
    tripStatus: StoredTripStatus?,
    sameTrip: StoredParking?,
    latestHigh: StoredParking?
  ) -> Decision {
    if tripStatus == .uncertain, source != .auto || point.confidence != .low {
      return .reject(.rejectedUncertainTrip)
    }
    if let sameTrip {
      if source == .manual { return .replace(existingID: sameTrip.id) }
      if sameTrip.source == .manual { return .reject(.keptManual) }
      if sameTrip.confidence == .high, point.confidence == .low {
        return .reject(.keptHigherConfidence)
      }
      return .replace(existingID: sameTrip.id)
    }
    if tripID == nil, point.confidence == .low, let latestHigh,
       milliseconds(point.parkedAt) <= milliseconds(latestHigh.parkedAt) {
      return .reject(.keptHigherConfidence)
    }
    return .insert
  }

  /// Rule 4: ids of the parks to keep, from all stored parks NEWEST FIRST (write order, with
  /// `unlinked` set). The newest `keepCount` rows, except that the newest linked park replaces
  /// the oldest of them when it is not among them.
  public static func keptIDs(newestFirst parks: [StoredParking]) -> [Int64] {
    let newest = Array(parks.prefix(keepCount))
    guard let anchor = parks.first(where: { !$0.unlinked }),
          !newest.contains(where: { $0.id == anchor.id }), keepCount > 0
    else { return newest.map(\.id) }
    return newest.prefix(keepCount - 1).map(\.id) + [anchor.id]
  }

  /// The park the geofence belongs to: the newest park (parks NEWEST FIRST), also an unlinked
  /// one (wake source only, 22 Dec 2026). nil: no park, no geofence.
  public static func geofenceParking(newestFirst parks: [StoredParking]) -> StoredParking? {
    parks.first
  }

  /// Write order: higher id = written later. SQL twin: `GRDBDetectionStore.newestFirst`.
  public static func isNewer(_ a: StoredParking, than b: StoredParking) -> Bool {
    a.id > b.id
  }

  /// SQLite keeps dates at millisecond precision; compare at that precision on both sides.
  /// Floor (not nearest): for any stored value s derived from x (whether the storage
  /// truncates or rounds), floor(x) <= s, and floor is idempotent on whole milliseconds, so
  /// "equal before storage" never turns into "newer" after a round trip. The tiny epsilon
  /// absorbs Double error on a stored whole millisecond (e.g. ...599.9999 for ...600).
  static func milliseconds(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1000 + 0.001).rounded(.down))
  }
}
