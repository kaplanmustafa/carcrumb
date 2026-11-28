import { NativeModule, requireNativeModule } from 'expo';

import type {
  CarCrumbDetectionModuleEvents,
  DetectionStateName,
  Diagnostics,
  LocationAuthorization,
  ManualEditResult,
  MotionAuthorization,
  ParkingRecord,
  RoutePoint,
  RouteRetention,
  TripRecord,
} from './CarCrumbDetection.types';

// Keep in sync with ios/CarCrumbDetectionModule.swift.
declare class CarCrumbDetectionModule extends NativeModule<CarCrumbDetectionModuleEvents> {
  getState(): DetectionStateName;
  /** Shows the system prompt directly (permission screen's single "Devam" button). */
  requestWhenInUseAuthorization(): Promise<LocationAuthorization>;
  /**
   * Always upgrade; prompts only from 'whenInUse'. Any other status (incl. 'notDetermined')
   * resolves immediately with the current status and shows no prompt: ask While Using first.
   */
  requestAlwaysAuthorization(): Promise<LocationAuthorization>;
  requestMotionAuthorization(): Promise<MotionAuthorization>;
  getDiagnostics(): Promise<Diagnostics>;
  /**
   * Current park ("Arabam nerede") or null. Newest park wins, even a low-confidence one
   * (a newer trip proves the car moved); show `confidence` and offer listRecentParkings().
   * Contains coordinates: never log the result.
   */
  getLastParking(): Promise<ParkingRecord | null>;
  /** Up to 3 parks, current (newest written) first. Contains coordinates: never log the result. */
  listRecentParkings(): Promise<ParkingRecord[]>;
  /**
   * Trips, newest written first (not sorted by startedAt: the device clock can jump; sort
   * in the UI if a by-time view is needed; the second part of a split is listed right after its
   * first part). Pass an integer; natively it is rounded to the nearest integer and
   * clamped to 1...500 (NaN / Infinity → 50).
   */
  listTrips(limit: number): Promise<TripRecord[]>;
  /**
   * Route of one trip (`TripRecord.id`), in driving order. [] for an unknown trip, a trip
   * without route, or an id that is not a non-negative integer. Only points driven at vehicle
   * speed with good accuracy are stored (roughly every 25 m), so the line is an approximation.
   * Contains coordinates: never log the result. Rejects like listTrips.
   */
  getTripRoute(tripId: number): Promise<RoutePoint[]>;
  /**
   * Deletes all history: database rows (+ VACUUM, WAL truncate), engine state (back to IDLE),
   * the park geofence (resolves only after its removal is confirmed; without location
   * permission there is no monitor and this step succeeds) and debug traces.
   * Rejects with code ERR_DELETE_HISTORY on failure.
   */
  deleteAllHistory(): Promise<void>;
  // Manual edits (docs/DECISIONS.md "Manuel düzeltmeler"). Each one is applied natively in one
  // database transaction; on success the park geofence follows the current park. Only closed
  // trips can be edited. Rejections: `ManualEditErrorCode` (nothing changed).
  /**
   * true: "Bu benim aracımdı" (uncertain → confirmed; counts in statistics; no park is
   * written retroactively). false: "Araç değildim" (→ uncertain; the trip's park is deleted).
   * Same status again: resolves without change.
   */
  setTripConfirmed(tripId: number, confirmed: boolean): Promise<ManualEditResult>;
  /**
   * The car is here: writes a 'manual', high-confidence park at the given point (parked now)
   * that becomes the current park; an automatic park of the same trip can no longer replace it,
   * only a later trip's park does. Keeps the last 3 parks. Rejects with ERR_TRIP_OPEN while
   * driving, ERR_INVALID_COORDINATE for an invalid point. The coordinates are never logged.
   */
  setManualParking(latitude: number, longitude: number): Promise<ManualEditResult>;
  /** Deletes the trip, its route and its park permanently (confirm in the UI first). */
  deleteTrip(tripId: number): Promise<ManualEditResult>;
  /**
   * Splits the trip at `pointIndex`, the index of a point in `getTripRoute(tripId)`; it must not
   * be the first or last point. The trip keeps its id as the first part (start → point time);
   * the second part (point time → end) is a new trip, `result.tripId`, listed right after it.
   * The point is in both routes; distances are split in proportion; the park and the status
   * stay with the second part / both parts.
   */
  splitTrip(tripId: number, pointIndex: number): Promise<ManualEditResult>;
  /**
   * Merges two consecutive closed trips (as listed by listTrips, either order). The merged trip
   * keeps the LATER trip's id (`result.tripId`) and park; the park in between is deleted. If
   * either is 'uncertain', the result is 'uncertain' and has no park. Distance = both distances
   * + the gap between them.
   */
  mergeTrips(firstId: number, secondId: number): Promise<ManualEditResult>;
  /** Route retention setting; 'twelveMonths' until the user changes it. */
  getRouteRetention(): RouteRetention;
  /**
   * Saves the setting and deletes the routes of trips that ended before the new limit before
   * resolving (the trips themselves, with distance, stay). Rejects with ERR_INVALID_ARGUMENT
   * for an unknown value. If the database is still locked (not unlocked since restart) it
   * resolves anyway; the deletion then runs at the next engine start.
   */
  setRouteRetention(value: RouteRetention): Promise<void>;
  /** Debug builds: trace file names, newest first. Release: always []. */
  listTraces(): string[];
  /** Debug builds: absolute path of a trace from listTraces(). Release: always null. */
  getTracePath(name: string): string | null;
}

export default requireNativeModule<CarCrumbDetectionModule>('CarCrumbDetection');
