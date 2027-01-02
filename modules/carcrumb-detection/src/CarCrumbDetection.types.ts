/** Mirrors `DetectionState.name` in Swift. Keep in sync with DetectionTypes.swift. */
export type DetectionStateName =
  | 'IDLE'
  | 'MAYBE_DRIVING'
  | 'DRIVING'
  | 'MAYBE_PARKED'
  | 'PARKED';

export type StateChangeEvent = {
  state: DetectionStateName;
};

export type CarCrumbDetectionModuleEvents = {
  onStateChange: (event: StateChangeEvent) => void;
};

/** Mirrors `DetectionEngine.name(of: CLAuthorizationStatus)`. "unavailable" = engine not started. */
export type LocationAuthorization =
  | 'notDetermined'
  | 'restricted'
  | 'denied'
  | 'whenInUse'
  | 'always'
  | 'unknown'
  | 'unavailable';

/**
 * Notification permission. Mirrors `ParkNotifier.name(of: UNAuthorizationStatus)`
 * (ios/Engine/ParkNotifier.swift). Only 'authorized' / 'provisional' get park notifications.
 */
export type NotificationAuthorization = 'notDetermined' | 'denied' | 'authorized' | 'provisional';

/** Mirrors `DetectionEngine.name(of: CMAuthorizationStatus)`. */
export type MotionAuthorization = 'notDetermined' | 'restricted' | 'denied' | 'authorized' | 'unknown';

/** `CLServiceSession.Diagnostic` flags (iOS 18). Mirrors `ServiceSessionFlags.dictionary`. */
export type ServiceSessionDiagnostics = {
  authorizationDenied: boolean;
  authorizationDeniedGlobally: boolean;
  authorizationRestricted: boolean;
  insufficientlyInUse: boolean;
  serviceSessionRequired: boolean;
  fullAccuracyDenied: boolean;
  alwaysAuthorizationDenied: boolean;
  authorizationRequestInProgress: boolean;
};

/** Flags of the latest live location update while GPS is on. Mirrors `LiveUpdateFlags.dictionary`. */
export type LiveUpdateDiagnostics = {
  stationary: boolean;
  locationUnavailable: boolean;
  accuracyLimited: boolean;
  insufficientlyInUse: boolean;
  serviceSessionRequired: boolean;
};

/** Result of `getDiagnostics()`. Contains no coordinates by design. Mirrors `DetectionEngine.diagnostics()`. */
export type Diagnostics = {
  engine: {
    started: boolean;
    state: DetectionStateName;
    /** A live location loop is running right now. */
    gpsActive: boolean;
    /** The state machine wants GPS; true while gpsActive is false means a restart is pending. */
    gpsRequested: boolean;
    /** Park geofence. */
    geofenceActive: boolean;
    /** Rest geofence ("Bekleme çemberi", docs/DECISIONS.md): wake source only, never a park. */
    restGeofenceActive: boolean;
    /** Car link level: CarPlay (`.carAudio`) or an accepted car Bluetooth device in the route. */
    carLinkConnected: boolean;
    /** "Sensör kaydı" switch is on right now (any build; see getTraceRecording()). */
    traceRecording: boolean;
  };
  /** Current audio route (no device names / ids). Mirrors `DetectionEngine.diagnostics()`. */
  carLink: {
    /**
     * Main audio output now: 'carPlay' (any CarAudio output), else the first output's type:
     * 'bluetooth' (A2DP / HFP / LE), 'speaker' (speaker or earpiece), 'other' (wired, AirPlay,
     * unknown, route not read yet).
     */
    route: AudioRouteKind;
    /** An accepted car device (listCarDevices) is in the route right now. */
    knownCarConnected: boolean;
  };
  location: {
    authorization: LocationAuthorization;
    /** Missing when the engine has not started. */
    accuracy?: 'full' | 'reduced';
    servicesEnabled: boolean;
  };
  /** null until a CLServiceSession exists (authorization decided) and reported once. */
  serviceSession: ServiceSessionDiagnostics | null;
  /** null while GPS is off. */
  liveUpdates: LiveUpdateDiagnostics | null;
  motion: {
    available: boolean;
    authorization: MotionAuthorization;
  };
};

/** Mirrors `AudioRouteKind` in Swift (ios/Detection/CarLinkRule.swift). */
export type AudioRouteKind = 'carPlay' | 'bluetooth' | 'speaker' | 'other';

/**
 * Sensor recording switch (docs/DECISIONS.md "Saha sensör kaydı"). Mirrors the
 * getTraceRecording bridge value (ios/CarCrumbDetectionModule.swift).
 */
export type TraceRecordingStatus = {
  enabled: boolean;
  /** Milliseconds since 1970 when recording switches itself off; null while off. */
  until: number | null;
};

/**
 * Audio port kind. Mirrors `CarAudioProbe.kind(of:)` (ios/Sensors/CarAudioProbe.swift):
 * 'carPlay' = CarAudio (CarPlay / car head unit), 'headphones' = wired headphones or headset mic,
 * 'other' = anything else (built-in mic, line in/out, unknown).
 */
export type AudioPortKind =
  | 'carPlay'
  | 'bluetoothA2DP'
  | 'bluetoothHFP'
  | 'bluetoothLE'
  | 'speaker'
  | 'receiver'
  | 'headphones'
  | 'usb'
  | 'airPlay'
  | 'hdmi'
  | 'other';

/**
 * Result of probeCarAudio() ("Araç sesini dene", docs/DECISIONS.md "CarPlay denemesi").
 * Port kinds only: no device names or ids.
 */
export type CarAudioProbeResult = {
  /** Audio outputs right now (current route, nothing changed). */
  current: AudioPortKind[];
  /** Outputs while a short ambient, mix-with-others session was active; null if it could not be activated. */
  ambient: AudioPortKind[] | null;
  /** Available inputs under the current audio category (no microphone prompt); null if iOS reports none. */
  inputs: AudioPortKind[] | null;
};

/**
 * Rejection code of setTraceRecording(false) and deleteTraces() (`error.code`): ERR_TRACE_DELETE =
 * the traces could not be deleted (after setTraceRecording(false) recording is off anyway).
 */
export type TraceRecordingErrorCode = 'ERR_TRACE_DELETE';

/** Mirrors `Confidence` in Swift. */
export type ParkingConfidence = 'low' | 'high';

/**
 * A stored park point. Mirrors `BridgeValues.parking` (ios/CarCrumbDetectionModule.swift).
 * Contains raw coordinates: use them for display / map links only, never log them
 * (no console.log, no error reports) and never send them over the network.
 */
export type ParkingRecord = {
  id: number;
  /** null when the trip row is unknown (e.g. the database was locked when the trip began). */
  tripId: number | null;
  latitude: number;
  longitude: number;
  /** Horizontal accuracy of the chosen fix, metres. */
  accuracy: number;
  confidence: ParkingConfidence;
  /** Milliseconds since 1970 (`new Date(parkedAt)`). */
  parkedAt: number;
  /**
   * Who chose the point. 'manual' = set by the user with setManualParking ("Elle düzeltildi"):
   * always 'high' confidence, `accuracy` 0, `parkedAt` = when it was set.
   */
  source: ParkingSource;
  /**
   * The park belongs to an 'uncertain' trip (no car link: maybe a bus or a taxi). Show it as
   * "Olası park (araç bağlantısı yok)". Always 'low' confidence. While it is the newest park
   * it holds the park geofence as a wake source only (22 Dec 2026); display rules are unchanged. "Bu benim aracımdı" (setTripConfirmed(tripId, true)) makes it a normal park;
   * "Benim aracım değildi" (setTripConfirmed(tripId, false)) or deleteTrip removes it.
   */
  unlinked: boolean;
  /**
   * The user's own text for this park ("B2, mavi kolon"), DECISIONS "Otopark notu"; null: none.
   * Free text: display only, never log it and never send it over the network.
   */
  note: string | null;
};

/** Longest park note, in Unicode code points (`ParkingNote.maxLength` in Swift). */
export const PARKING_NOTE_MAX_LENGTH = 80;

/**
 * Rejection codes of setParkingNote / setTripParkingNote (`error.code`); nothing was changed:
 * - ERR_PARKING_NOT_FOUND: no park with that id (deleted or replaced meanwhile); setTripParkingNote:
 *   the trip has no park and is not being parked right now (e.g. the drive went on),
 * - ERR_INVALID_ARGUMENT: the id is not a non-negative integer, or the note is too long,
 * - ERR_STORE_UNAVAILABLE: database not writable yet (device not unlocked since restart),
 * - ERR_STORE: other database error.
 */
export type ParkingNoteErrorCode =
  | 'ERR_PARKING_NOT_FOUND'
  | 'ERR_INVALID_ARGUMENT'
  | 'ERR_STORE_UNAVAILABLE'
  | 'ERR_STORE';

/** Mirrors `ParkingSource` in Swift (ios/Store/ManualEdits.swift). */
export type ParkingSource = 'auto' | 'manual';

/**
 * Result of every manual edit. Mirrors `BridgeValues.editResult` (ios/CarCrumbDetectionModule.swift).
 * `currentParking` is the current park after the edit (what getLastParking() would return now).
 * Contains coordinates: never log it.
 */
export type ManualEditResult = {
  /**
   * setTripConfirmed / deleteTrip: the edited trip; splitTrip: the NEW second part;
   * mergeTrips: the merged trip (the later trip's id); setManualParking: the trip the park was
   * attached to (see setManualParking), or null; addManualTrip: the new trip.
   */
  tripId: number | null;
  currentParking: ParkingRecord | null;
};

/**
 * Rejection codes of the manual edit functions (`error.code`); nothing was changed:
 * - ERR_TRIP_NOT_FOUND: no trip with that id (already deleted / merged away),
 * - ERR_TRIP_OPEN: the trip is still in progress (or, setManualParking / addManualTrip, a trip
 *   is in progress),
 * - ERR_INVALID_SPLIT_POINT: splitTrip index is the first / last point, out of range, or the
 *   trip has fewer than 3 route points (e.g. route deleted by the retention setting),
 * - ERR_TRIPS_NOT_ADJACENT: mergeTrips got the same trip twice or another trip lies between,
 * - ERR_INVALID_COORDINATE: setManualParking got a non-finite / out-of-range coordinate,
 * - ERR_INVALID_TIME: addManualTrip got non-finite times, an end not after the start, an end more
 *   than 60 s in the future, a duration over 24 h, a start before 2000, or a distance that is not
 *   null / finite / 0...2_000_000 m,
 * - ERR_TRIP_OVERLAP: addManualTrip's interval overlaps another trip (touching endpoints are fine),
 * - ERR_NOT_NEWEST_TRIP: setManualParking got a tripId that is not confirmed or not the newest trip,
 * - ERR_MANUAL_TRIP: splitTrip / mergeTrips / setTripConfirmed(false) on a manually added trip,
 * - ERR_INVALID_ARGUMENT: a trip id that is not a non-negative integer,
 * - ERR_STORE_UNAVAILABLE: database not writable yet (device not unlocked since restart),
 * - ERR_STORE: other database error.
 */
export type ManualEditErrorCode =
  | 'ERR_TRIP_NOT_FOUND'
  | 'ERR_TRIP_OPEN'
  | 'ERR_INVALID_SPLIT_POINT'
  | 'ERR_TRIPS_NOT_ADJACENT'
  | 'ERR_INVALID_COORDINATE'
  | 'ERR_INVALID_TIME'
  | 'ERR_TRIP_OVERLAP'
  | 'ERR_NOT_NEWEST_TRIP'
  | 'ERR_MANUAL_TRIP'
  | 'ERR_INVALID_ARGUMENT'
  | 'ERR_STORE_UNAVAILABLE'
  | 'ERR_STORE';

/**
 * Mirrors `StoredTripStatus` in Swift; 'open' = trip in progress (no status yet).
 * 'uncertain' = no car link (bus, taxi): out of statistics until confirmed; may have one
 * low-confidence, unlinked park (`ParkingRecord.unlinked`).
 * 'recovered' = a missed trip found later in the motion history (docs/DECISIONS.md "Kurtarma"): no
 * route, park or distance; out of statistics until confirmed (setTripConfirmed).
 */
export type TripStatusName = 'confirmed' | 'uncertain' | 'recovered' | 'open';

/** Mirrors `TripSource` in Swift (ios/Store/ManualEdits.swift). */
export type TripSource = 'auto' | 'manual';

/** Mirrors `BridgeValues.trip` (ios/CarCrumbDetectionModule.swift). */
export type TripRecord = {
  id: number;
  /** Milliseconds since 1970; the real start (refined from motion history when possible). */
  startedAt: number;
  /** Milliseconds since 1970; null while the trip is open. */
  endedAt: number | null;
  status: TripStatusName;
  /**
   * Driven distance in metres (haversine sum of the recorded route points, accumulated while
   * driving, so it is current for an open trip too and survives route thinning / retention).
   * null for trips without a route (e.g. begun before the first unlock after a restart, or no
   * usable GPS yet). Manual trips: the entered distance, or null when none was entered.
   */
  distanceMeters: number | null;
  /**
   * Note written with setTripParkingNote while the car was being parked (MAYBE_PARKED), waiting
   * for the park of this open trip; it moves to `ParkingRecord.note` when that park is written.
   * null: none, and always for a closed trip. Free text: display only, never log it.
   */
  pendingParkNote: string | null;
  /** Who recorded the trip. 'manual' = added with addManualTrip ("Elle eklendi"): confirmed, no route. */
  source: TripSource;
};

/**
 * How long trip routes are kept. Mirrors `RouteRetention` in Swift (ios/Store/RouteRetention.swift).
 * After the limit only the route points are deleted; the trip (dates, duration, distance, status) stays.
 */
export type RouteRetention = 'threeMonths' | 'twelveMonths' | 'forever';

/**
 * One point of a trip route. Mirrors `BridgeValues.routePoint` (ios/CarCrumbDetectionModule.swift).
 * Contains raw coordinates: use them for drawing the route only, never log them
 * (no console.log, no error reports) and never send them over the network.
 */
export type RoutePoint = {
  latitude: number;
  longitude: number;
  /** Fix time, milliseconds since 1970 (`new Date(timestamp)`). */
  timestamp: number;
};

/**
 * Rejection codes of the history functions (`error.code`):
 * - ERR_STORE_UNAVAILABLE: database not readable yet (device not unlocked since restart),
 * - ERR_STORE: other read error,
 * - ERR_DELETE_HISTORY: deleteAllHistory failed; the message is the failed step
 *   ('database' | 'stateFile' | 'geofence' | 'traces'),
 * - ERR_INVALID_ARGUMENT: setRouteRetention got an unknown value.
 */
export type HistoryErrorCode = 'ERR_STORE_UNAVAILABLE' | 'ERR_STORE' | 'ERR_DELETE_HISTORY' | 'ERR_INVALID_ARGUMENT';

/**
 * "Bu senin araban mı?" candidate. Mirrors the Swift `CarDeviceSuggestion`
 * (ios/Store/CarDevices.swift). `uid` and `name` identify a personal device: display only,
 * never log them and never send them over the network.
 */
export type CarDeviceSuggestion = {
  /** Device id; pass it back to answerCarDevice. */
  uid: string;
  /** Device name as last seen (e.g. the wireless CarPlay adapter's Bluetooth name). */
  name: string;
  /** Number of distinct trips it was connected in (at least 2). */
  trips: number;
};

/**
 * An answered car device (Ayarlar): accepted ("Evet") or rejected ("Hayır"). Rejected ones are
 * listed too so the user can see the stored name and forget it with removeCarDevice.
 * Same privacy rules as CarDeviceSuggestion. Mirrors `BridgeValues` listCarDevices
 * (ios/CarCrumbDetectionModule.swift).
 */
export type CarDeviceRecord = {
  uid: string;
  name: string;
  /** When it was answered, milliseconds since 1970. */
  decidedAt: number;
  /** true: accepted, counts as a car link like CarPlay. false: rejected, never suggested again. */
  isCar: boolean;
};

/**
 * Rejection codes of answerCarDevice / removeCarDevice (`error.code`); nothing was changed:
 * - ERR_INVALID_ARGUMENT: empty uid, surrounding whitespace or longer than 256 Unicode code
 *   points,
 * - ERR_UNKNOWN_DEVICE: answerCarDevice for a device never seen during a trip nor in the
 *   current audio route,
 * - ERR_STORE_UNAVAILABLE: database not writable yet (device not unlocked since restart),
 * - ERR_STORE: other database error.
 * getCarDeviceSuggestion / listCarDevices reject like the history reads (HistoryErrorCode).
 */
export type CarDeviceErrorCode = 'ERR_INVALID_ARGUMENT' | 'ERR_UNKNOWN_DEVICE' | 'ERR_STORE_UNAVAILABLE' | 'ERR_STORE';

/**
 * What the engine decided (DECISIONS "Karar günlüğü"). The names equal Swift's
 * `DecisionLogCode` raw values. No coordinates, names or ids.
 */
export type DecisionLogCode =
  | 'engineStarted'
  /** Why MAYBE_DRIVING began. */
  | 'wakeParkGeofence'
  | 'wakeRestGeofence'
  | 'wakeSignificantChange'
  | 'wakeVisit'
  | 'wakeMotion'
  | 'wakeCarLink'
  | 'drivingStarted'
  /** MAYBE_DRIVING timed out. value: highest speed seen, km/h; limit: speed that confirms. */
  | 'driveNotConfirmed'
  | 'maybeParked'
  /** MAYBE_PARKED went back to the same trip. */
  | 'drivingResumed'
  | 'tripSavedConfirmed'
  | 'tripSavedUncertain'
  /** parkSaved…: value: GPS error of the chosen fix, whole metres; null when unknown. */
  | 'parkSavedHigh'
  | 'parkSavedLow'
  /** Low park of a trip without car link ("Olası park"). */
  | 'parkSavedUnlinked'
  | 'parkNotSaved'
  /** The user set the spot on the map. value: metres from the automatic one; null without one near. */
  | 'parkSetManually'
  /**
   * Written right after a saved automatic park when it could be measured. value: metres (0.1 m,
   * negative = below) from the last good GPS fix to where the car stopped; see DECISIONS
   * "Kat tahmini".
   */
  | 'parkElevation'
  /** parkSkipped…: why a trip ended without a park. Steps after the stop / needed. */
  | 'parkSkippedTooFewSteps'
  /** No walking was reported and the steps could not be read. */
  | 'parkSkippedStepsUnknown'
  /** Seconds walked / needed. */
  | 'parkSkippedShortWalk'
  | 'parkSkippedNoStopPoint'
  /** The app did not run while the trip ended. */
  | 'parkSkippedInterrupted'
  | 'shortTripRecorded'
  /** Why the very short trip rule wrote nothing at the timeout (one per timeout). */
  | 'shortTripNoPark'
  | 'shortTripMotionUnavailable'
  | 'shortTripNoAnswer'
  | 'shortTripNoDrive'
  /** Seconds in the car / needed. */
  | 'shortTripDriveTooShort'
  /** Minutes since the drive ended / allowed. */
  | 'shortTripDriveTooOld'
  | 'shortTripDeletedTrip'
  | 'shortTripNoWalking'
  /** Steps after the drive / needed. */
  | 'shortTripTooFewSteps'
  | 'shortTripWalkingPace'
  | 'shortTripCarLinkConnected'
  | 'shortTripNoFix'
  /** Metres from the old park (rounded to 10) / needed. */
  | 'shortTripTooClose'
  | 'restGeofenceSet'
  /** value: number of recovered trips (only when > 0). */
  | 'tripsRecovered'
  | 'storeFailed';

export type DecisionLogEntry = {
  /** Epoch ms. */
  at: number;
  code: DecisionLogCode;
  /** Measured value and threshold; the unit depends on `code`. */
  value: number | null;
  limit: number | null;
};
