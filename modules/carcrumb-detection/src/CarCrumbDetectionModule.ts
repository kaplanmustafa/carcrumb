import { NativeModule, requireNativeModule } from 'expo';

import type {
  CarAudioProbeResult,
  CarCrumbDetectionModuleEvents,
  CarDeviceRecord,
  CarDeviceSuggestion,
  DecisionLogEntry,
  DetectionStateName,
  Diagnostics,
  LocationAuthorization,
  ManualEditResult,
  MotionAuthorization,
  NotificationAuthorization,
  ParkingRecord,
  RoutePoint,
  RouteRetention,
  TraceRecordingStatus,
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
   * (a newer trip suggests the car moved); show `confidence` and offer listRecentParkings().
   * `unlinked` = park of an uncertain trip ("Olası park (araç bağlantısı yok)"): the previous
   * park stays in listRecentParkings() as an alternative.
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
   * permission there is no monitor and this step succeeds), the decision log and sensor traces (the
   * recording switch itself stays as it is).
   * Rejects with code ERR_DELETE_HISTORY on failure.
   */
  deleteAllHistory(): Promise<void>;
  // Manual edits (docs/DECISIONS.md "Manuel düzeltmeler"). Each one is applied natively in one
  // database transaction; on success the park geofence follows the current park. Only closed
  // trips can be edited. Rejections: `ManualEditErrorCode` (nothing changed).
  /**
   * true: "Bu benim aracımdı" (uncertain / recovered → confirmed; counts in statistics; no park is
   * written retroactively; its unlinked park becomes a normal park; the park geofence already
   * follows the newest park). false: "Benim aracım değildi" (→ uncertain; the trip's park is
   * deleted, also the unlinked park of an already uncertain trip). true on a confirmed trip:
   * resolves without change. false on a manual trip: ERR_MANUAL_TRIP.
   */
  setTripConfirmed(tripId: number, confirmed: boolean): Promise<ManualEditResult>;
  /**
   * The car is here: writes a 'manual', high-confidence park at the given point (parked now)
   * that becomes the current park; an automatic park of the same trip can no longer replace it,
   * only a later trip's park does. Keeps the last 3 parks. Rejects with ERR_TRIP_OPEN while
   * driving, ERR_INVALID_COORDINATE for an invalid point. The coordinates are never logged.
   * Trip binding (docs/DECISIONS.md "Elle park bağı"; `result.tripId`):
   * - `tripId` omitted / null: the newest trip, only if it is closed, confirmed and ended
   *   within the last 12 h (it then replaces that trip's park); otherwise no trip (an older
   *   trip's park is kept).
   * - `tripId` given (pin sheet right after addManualTrip): that trip, no 12 h limit. It must
   *   exist (ERR_TRIP_NOT_FOUND), be closed (ERR_TRIP_OPEN), be confirmed and be the newest
   *   trip in list order (ERR_NOT_NEWEST_TRIP); ERR_INVALID_ARGUMENT for a non-integer id.
   */
  setManualParking(latitude: number, longitude: number, tripId?: number | null): Promise<ManualEditResult>;
  /**
   * The user's note of a park (DECISIONS "Otopark notu"). Surrounding whitespace is trimmed and
   * line breaks become spaces; null or empty removes the note. At most
   * `PARKING_NOTE_MAX_LENGTH` code points after that. It is deleted with the park and moves to
   * the new row when the user corrects the same park with setManualParking. Never logged.
   * Rejects with `ParkingNoteErrorCode`.
   */
  setParkingNote(parkingId: number, note: string | null): Promise<void>;
  /**
   * The same for the park of a trip, also before it is written (DECISIONS "Otopark notu"):
   * - the trip has a park: sets that park's note;
   * - the trip is in progress and the state is MAYBE_PARKED: the note waits in
   *   `TripRecord.pendingParkNote` and moves to the park in the transaction that writes it. It is
   *   dropped when the drive goes on or the trip ends without a park;
   * - otherwise ERR_PARKING_NOT_FOUND.
   * Decided natively in order with the detection, so a park confirmed meanwhile gets the note.
   */
  setTripParkingNote(tripId: number, note: string | null): Promise<void>;
  /**
   * "Yolculuk ekle": writes a closed, confirmed trip with source 'manual' (no route, no park);
   * it counts in statistics. `startedAt` / `endedAt` in ms since 1970, `distanceMeters` in
   * metres or null. Listed by its start time among the other trips. Resolves with
   * `tripId` = the new trip; `currentParking` is unchanged. Rejects with ERR_INVALID_TIME
   * (end not after start, end > now + 60 s, longer than 24 h, start before 2000, non-finite,
   * distance not 0...2_000_000 m), ERR_TRIP_OPEN (a trip is in progress), ERR_TRIP_OVERLAP
   * (overlaps another trip's [start, end]; touching endpoints are allowed).
   */
  addManualTrip(startedAt: number, endedAt: number, distanceMeters: number | null): Promise<ManualEditResult>;
  /** Deletes the trip, its route and its park permanently (confirm in the UI first). */
  deleteTrip(tripId: number): Promise<ManualEditResult>;
  /**
   * Splits the trip at `pointIndex`, the index of a point in `getTripRoute(tripId)`; it must not
   * be the first or last point. The trip keeps its id as the first part (start → point time);
   * the second part (point time → end) is a new trip, `result.tripId`, listed right after it.
   * The point is in both routes; distances are split in proportion; the park and the status
   * stay with the second part / both parts. A manual trip: ERR_MANUAL_TRIP.
   */
  splitTrip(tripId: number, pointIndex: number): Promise<ManualEditResult>;
  /**
   * Merges two consecutive closed trips (as listed by listTrips, either order). The merged trip
   * keeps the LATER trip's id (`result.tripId`) and park; the park in between is deleted. If
   * either is 'uncertain', the result is 'uncertain' and has no park. Distance = both distances
   * + the gap between them. Either one manual: ERR_MANUAL_TRIP.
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
  // Park notification (docs/DECISIONS.md "Park bildirimi"): local only, no network. Posted
  // natively after an automatic park when authorized and enabled; never asks by itself.
  /** Current notification permission. */
  getNotificationAuthorization(): Promise<NotificationAuthorization>;
  /**
   * Shows the system prompt (alert + sound) directly if it was never shown (single-button
   * explanation screen, "Devam"), then resolves with the resulting status.
   */
  requestNotificationAuthorization(): Promise<NotificationAuthorization>;
  /** "Park bildirimi" setting; true until the user turns it off. */
  getParkNotificationsEnabled(): boolean;
  /** Saves the setting; false also removes a delivered park notification. */
  setParkNotificationsEnabled(enabled: boolean): void;
  // Car devices (docs/DECISIONS.md "Araç Bluetooth'u"). uid / name are personal identifiers:
  // display only, never log them. After answerCarDevice / removeCarDevice resolve, an
  // onStateChange event (same state) is emitted so screens can refresh.
  /**
   * "Bu senin araban mı? (<name>)" candidate: a Bluetooth audio device connected during at
   * least 2 different trips and not answered yet (most trips first; ties: most recent trip).
   * null when there is none. Ask once; any answer removes it from the suggestion.
   */
  getCarDeviceSuggestion(): Promise<CarDeviceSuggestion | null>;
  /**
   * isCar true ("Evet"): the device counts as a car link like CarPlay from now on, also for a
   * trip in progress if it is connected right now. false ("Hayır"): never suggested again.
   * Rejects with `CarDeviceErrorCode`.
   */
  answerCarDevice(uid: string, isCar: boolean): Promise<void>;
  /**
   * Every answered device (Ayarlar): accepted (`isCar: true`) first, then rejected
   * (`isCar: false`), each most recently answered first. removeCarDevice forgets either.
   */
  listCarDevices(): Promise<CarDeviceRecord[]>;
  /**
   * Forgets the answer: the device no longer counts as a car link and is neither accepted nor
   * rejected (it may be suggested again after more trips). Unknown uid: resolves.
   * Rejects with `CarDeviceErrorCode`.
   */
  removeCarDevice(uid: string): Promise<void>;
  // Sensor traces (docs/DECISIONS.md "Saha sensör kaydı"), any build. Traces hold raw
  // coordinates and Bluetooth device names: share them only through the share sheet, never log
  // paths or contents; anything handed on goes through scripts/anonymize-trace.js first.
  /** Trace file names, newest first; [] when there are none (also after recording expired, until deleted). */
  listTraces(): string[];
  /** Absolute path of a trace from listTraces() (for the share sheet), else null. Never log it. */
  getTracePath(name: string): string | null;
  /** "Sensör kaydı" switch. Off by default; switches itself off 7 days after it was turned on. */
  getTraceRecording(): TraceRecordingStatus;
  /**
   * true: record for 7 days from now (turning it on again restarts the 7 days).
   * false: stop recording and delete every trace. Rejects with ERR_TRACE_DELETE when the
   * deletion failed (recording is off anyway).
   */
  setTraceRecording(enabled: boolean): Promise<void>;
  /**
   * Deletes every sensor trace file without changing the recording switch (works while it is
   * off; while on, the next event starts a new file). Rejects with ERR_TRACE_DELETE
   * (`TraceRecordingErrorCode`) when the deletion failed.
   */
  deleteTraces(): Promise<void>;
  /**
   * "Son kararlar" (docs/DECISIONS.md "Karar günlüğü"), newest first: at most 200 entries of the
   * last 7 days. No coordinates, names or ids. Never rejects.
   */
  getDecisionLog(): Promise<DecisionLogEntry[]>;
  /**
   * "Araç sesini dene" (docs/DECISIONS.md "CarPlay denemesi"): audio output kinds now, while a
   * short mixing ambient session is active, and the available inputs. Port kinds only (no
   * names / ids); does not interrupt other audio and never asks for the microphone.
   */
  probeCarAudio(): Promise<CarAudioProbeResult>;
}

export default requireNativeModule<CarCrumbDetectionModule>('CarCrumbDetection');
