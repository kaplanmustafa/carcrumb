import { useCallback, useEffect, useRef, useState } from 'react';
import { Alert, Linking } from 'react-native';

import CarCrumbDetection, { type CarDeviceRecord, type ManualEditResult, type NotificationAuthorization, type ParkingRecord, type TripRecord } from './modules/carcrumb-detection';
import { Screen } from './src/design/components';
import { t } from './src/i18n';
import { ParkMapPage } from './src/design/RouteMap';
import { HomeScreen, PARK_MAP } from './src/features/home/HomeScreen';
import { DECISION_LOG, DecisionLogPage } from './src/features/diagnostics/DecisionLogPage';
import { DIAGNOSTICS, DiagnosticsPage } from './src/features/diagnostics/DiagnosticsPage';
import { useDecisionLog } from './src/features/diagnostics/useDecisionLog';
import { shareTrace, useDiagnostics, useDiagnosticsTools } from './src/features/diagnostics/useDiagnostics';
import { useHomeData } from './src/features/home/useHomeData';
import { useNow } from './src/features/home/useNow';
import { privacyPolicyUrl } from './src/features/settings/privacyPolicy';
import { SETTINGS, SettingsPage, type DeleteStatus, type RouteRetention } from './src/features/settings/SettingsPage';
import { isNoteValue, noteErrorMessage, normalizeNote, notePage, noteProblem, parkNoteIdFromValue, tripNoteIdFromValue } from './src/features/parking/note';
import { ParkNotePage } from './src/features/parking/ParkNotePage';
import { getDirectionsApp, setDirectionsApp, walkingDirectionsUrl } from './src/features/parking/directions';
import { markAsked } from './src/features/permissions/asked';
import { nextOnboardingStep } from './src/features/permissions/flow';
import { OnboardingScreen } from './src/features/permissions/OnboardingScreen';
import { DesignPreview, requestedPreview } from './src/features/preview/DesignPreview';
import {
  ADD_TRIP,
  AddTripPage,
  FIX_PARK,
  FixParkPage,
  fixParkTripFromValue,
  fixParkValue,
  isFixParkValue,
  SplitPage,
  splitIdFromValue,
  splitValue,
  type TripEditActions,
} from './src/features/trips/EditScreens';
import { defaultManualTrip, manualTripProblem, parseKm, willBeNewest } from './src/features/trips/manualTrip';
import { nextTrip } from './src/features/trips/edit';
import { editErrorMessage, errorCodeOf } from './src/features/trips/editErrors';
import { cameraForRoute, type RouteCoordinate } from './src/features/trips/camera';
import { HISTORY, HistoryPage, TripMapPage, TripPage, tripIdFromValue, tripMapIdFromValue, tripMapValue, tripValue } from './src/features/trips/TripScreens';
import { useTripRoute, useTrips } from './src/features/trips/useTrips';

export default function App() {
  const preview = requestedPreview();
  if (preview) return <DesignPreview screen={preview} />;
  return <Root />;
}

/** A system dialog that never reports back must not leave the screen hanging. */
const DIALOG_TIMEOUT_MS = 30_000;

const loadRoute = (tripId: number) => CarCrumbDetection.getTripRoute(tripId);

function Root() {
  const { data, refresh } = useHomeData();
  // One "Bu senin araban mı?" answer at a time: a second tap before the refresh would send a
  // contradicting answer.
  const answeringCar = useRef(false);
  const history = useTrips();
  const now = useNow();
  const [path, setPath] = useState<string[]>([]);

  /** A quick second tap must not push the page twice. */
  const push = (value: string) => setPath((p) => (p.includes(value) ? p : [...p, value]));

  const request = useCallback(
    (fn: () => Promise<unknown>, after?: () => void) => () => {
      let timer: ReturnType<typeof setTimeout> | undefined;
      const timeout = new Promise((resolve) => {
        timer = setTimeout(resolve, DIALOG_TIMEOUT_MS);
      });
      // Errors only mean the dialog could not be shown; the refresh shows the real status.
      void Promise.race([fn(), timeout])
        .catch(() => undefined)
        .finally(() => clearTimeout(timer))
        .then(() => after?.())
        .then(refresh);
    },
    [refresh],
  );

  /**
   * Runs a manual correction, refreshes everything, reports a rejection to the user. `onDone`
   * runs after the refresh: a new trip must be in the list before the path points at it, or
   * the render-time path pruning would drop its page.
   */
  const runEdit = useCallback(
    (fn: () => Promise<ManualEditResult>, onDone?: (result: ManualEditResult) => void): Promise<void> =>
      fn().then(
        async (result) => {
          await Promise.allSettled([refresh(), history.refresh()]);
          onDone?.(result);
        },
        (e: unknown) => {
          Alert.alert(t('app.editFailed'), editErrorMessage(e));
          void refresh();
          void history.refresh();
        },
      ),
    [refresh, history],
  );

  const onDirections = useCallback((park: ParkingRecord) => {
    const url = walkingDirectionsUrl(park.latitude, park.longitude, getDirectionsApp());
    if (url) void Linking.openURL(url).catch(() => undefined);
  }, []);

  if (!data.loaded) return <Screen title="CarCrumb">{null}</Screen>;

  const d = data.diagnostics;
  // Without diagnostics the engine is not running: show the (still usable) home screen.
  const step = d
    ? nextOnboardingStep({
        location: d.location.authorization,
        servicesEnabled: d.location.servicesEnabled,
        motion: d.motion.authorization,
        motionAvailable: d.motion.available,
        motionAsked: data.motionAsked,
        alwaysAsked: data.alwaysAsked,
        notifications: data.notifications,
        notificationsAsked: data.notificationsAsked,
      })
    : 'done';

  if (step === 'location') {
    return <OnboardingScreen step="location" onContinue={request(() => CarCrumbDetection.requestWhenInUseAuthorization())} />;
  }
  if (step === 'motion') {
    return (
      <OnboardingScreen
        step="motion"
        onContinue={request(
          () => CarCrumbDetection.requestMotionAuthorization(),
          () => markAsked('motion'),
        )}
      />
    );
  }
  if (step === 'always') {
    return (
      <OnboardingScreen
        step="always"
        onContinue={request(
          () => CarCrumbDetection.requestAlwaysAuthorization(),
          () => markAsked('always'),
        )}
      />
    );
  }

  if (step === 'notifications') {
    return (
      <OnboardingScreen step="notifications" onContinue={request(
          () => CarCrumbDetection.requestNotificationAuthorization(),
          () => markAsked('notifications'),
        )}
      />
    );
  }

  const tripOf = (id: number | null) => (id === null ? undefined : history.trips.find((t) => t.id === id));
  const idOf = (v: string) => tripIdFromValue(v) ?? tripMapIdFromValue(v) ?? splitIdFromValue(v) ?? fixParkTripFromValue(v);
  const pushedTrips = path.map(tripIdFromValue).flatMap((id) => tripOf(id) ?? []);
  const pushedTripMaps = path.map(tripMapIdFromValue).flatMap((id) => tripOf(id) ?? []);
  const pushedSplits = path.map(splitIdFromValue).flatMap((id) => tripOf(id) ?? []);
  // A trip on the stack that no longer exists (deleted, merged, beyond the list limit) would
  // leave an empty page: drop such values from the path.
  // The same for the park's map when there is no park any more, and for a note page without its park.
  const parkCamera = data.parking ? cameraForRoute([data.parking]) : null;
  const knownPath = path.filter((v) => {
    if (v === PARK_MAP) return parkCamera !== null;
    if (isNoteValue(v)) return notePage(v, data) !== null;
    return idOf(v) === null || tripOf(idOf(v)) !== undefined;
  });

  const tripActions: TripEditActions = {
    onSetConfirmed: (trip, confirmed) => runEdit(() => CarCrumbDetection.setTripConfirmed(trip.id, confirmed)),
    onDelete: (trip) =>
      runEdit(
        () => CarCrumbDetection.deleteTrip(trip.id),
        () => setPath((p) => p.filter((v) => idOf(v) !== trip.id)),
      ),
    // The merged trip keeps the later trip's id.
    onMergeWithNext: (trip, next) =>
      runEdit(
        () => CarCrumbDetection.mergeTrips(trip.id, next.id),
        // Only if the user is still on that trip (they may have navigated away meanwhile).
        (r) =>
          setPath((p) => (p.includes(tripValue(trip.id)) ? (r.tripId === null ? [HISTORY] : [HISTORY, tripValue(r.tripId)]) : p)),
      ),
  };
  const location = d?.location.authorization;
  const showUserLocation = d?.location.servicesEnabled === true && (location === 'whenInUse' || location === 'always');
  if (history.loaded && knownPath.length !== path.length) setPath(knownPath);

  return (
    <HomeScreen
      data={data}
      now={now}
      actions={{
        onDirections,
        onOpenSettings: () => void Linking.openSettings().catch(() => undefined),
        // The native side emits onStateChange afterwards, which refreshes the home data; refresh
        // here too so the card goes away even if that event is missed.
        onAnswerCar: (uid, isCar) => {
          if (answeringCar.current) return;
          answeringCar.current = true;
          void CarCrumbDetection.answerCarDevice(uid, isCar)
            .catch((e: unknown) =>
              Alert.alert(
                t('app.answerFailed'),
                errorCodeOf(e) === 'ERR_STORE_UNAVAILABLE' ? t('common.retryUnlocked') : t('common.tryLater'),
              ),
            )
            .then(() => Promise.allSettled([refresh(), history.refresh()]))
            .finally(() => {
              answeringCar.current = false;
            });
        },
      }}
      navigation={{
        path,
        onPathChange: setPath,
        historyValue: HISTORY,
        recentTrips: history.trips,
        settingsValue: SETTINGS,
        parkMapValue: PARK_MAP,
        fixParkValue: FIX_PARK,
        addTripValue: ADD_TRIP,
        destinations: (
          <>
            <HistoryPage trips={history.trips} loaded={history.loaded} addTripValue={ADD_TRIP} />
            {/* One destination per trip on the stack (built on demand, see NavigationDestination). */}
            {path.includes(DIAGNOSTICS) ? <PushedDiagnostics /> : null}
            {path.includes(DECISION_LOG) ? <PushedDecisionLog /> : null}
            {path.includes(SETTINGS) ? (
              <PushedSettings
                onHistoryDeleted={() => {
                  void refresh();
                  void history.refresh();
                }}
              />
            ) : null}
            {path.filter(isFixParkValue).map((value) => {
              const tripId = fixParkTripFromValue(value);
              return (
                <PushedFixPark
                  key={value}
                  value={value}
                  // After adding a trip, or with no park yet, the page marks rather than corrects.
                  title={tripId !== null || !data.parking ? t('park.mark') : t('park.fix')}
                  current={data.parking}
                  showUserLocation={showUserLocation}
                  onSave={(point) =>
                    runEdit(
                      () => CarCrumbDetection.setManualParking(point.latitude, point.longitude, tripId),
                      () => setPath((p) => (p.includes(value) ? [] : p)),
                    )
                  }
                />
              );
            })}
            {path.includes(ADD_TRIP) ? (
              <PushedAddTrip
                trips={history.listed}
                onSave={(form) => {
                  const newest = willBeNewest(history.listed, form.startedAt);
                  return runEdit(
                    () => CarCrumbDetection.addManualTrip(form.startedAt, form.endedAt, form.distanceMeters),
                    // Newest: straight to the pin page (back = home). Otherwise show the trip.
                    (r) =>
                      setPath((p) =>
                        !p.includes(ADD_TRIP) || r.tripId === null
                          ? p
                          : newest
                            ? [fixParkValue(r.tripId)]
                            : [HISTORY, tripValue(r.tripId)],
                      ),
                  );
                }}
              />
            ) : null}
            {pushedTrips.map((trip) => (
              <PushedTrip
                key={trip.id}
                trip={trip}
                next={nextTrip(history.listed, trip)}
                actions={tripActions}
                onOpenMap={() => push(tripMapValue(trip.id))}
                hasUnlinkedPark={data.recentParkings.some((p) => p.tripId === trip.id && p.unlinked)}
              />
            ))}
            {pushedTripMaps.map((trip) => (
              <PushedTripMap key={trip.id} trip={trip} />
            ))}
            {path.includes(PARK_MAP) && parkCamera ? (
              <ParkMapPage value={PARK_MAP} camera={parkCamera} showUserLocation={showUserLocation} onFixPark={() => push(FIX_PARK)} />
            ) : null}
            {path.flatMap((value) => {
              const page = notePage(value, data);
              return page ? (
                <PushedParkNote
                  key={value}
                  value={value}
                  note={page.note}
                  pending={page.pending}
                  onSave={(note) =>
                    saveNote(value, note).then(
                      async () => {
                        await refresh();
                        setPath((p) => p.filter((v) => v !== value));
                      },
                      (e: unknown) => {
                        Alert.alert(t('parkNote.failed'), noteErrorMessage(e, page.pending));
                        void refresh();
                      },
                    )
                  }
                />
              ) : (
                []
              );
            })}
            {pushedSplits.map((trip) => (
              <PushedSplit
                key={trip.id}
                trip={trip}
                onSplit={(t, index) =>
                  runEdit(
                    () => CarCrumbDetection.splitTrip(t.id, index),
                    () => setPath((p) => (p.includes(splitValue(t.id)) ? [HISTORY] : p)),
                  )
                }
              />
            ))}
          </>
        ),
      }}
    />
  );
}

function PushedTrip({
  trip,
  next,
  actions,
  hasUnlinkedPark,
  onOpenMap,
}: {
  trip: TripRecord;
  next: TripRecord | null;
  actions: TripEditActions;
  hasUnlinkedPark: boolean;
  onOpenMap: () => void;
}) {
  const route = useTripRoute(trip.id, loadRoute);
  return <TripPage trip={trip} route={route} onOpenMap={onOpenMap} edit={{ next, actions, hasUnlinkedPark }} />;
}

function PushedTripMap({ trip }: { trip: TripRecord }) {
  const route = useTripRoute(trip.id, loadRoute);
  return <TripMapPage trip={trip} route={route} />;
}

function PushedSplit({ trip, onSplit }: { trip: TripRecord; onSplit: (trip: TripRecord, atIndex: number) => void }) {
  const route = useTripRoute(trip.id, loadRoute);
  const points = route.status === 'ready' ? route.points : [];
  const [index, setIndex] = useState<number | null>(null);
  // Start in the middle of the route once it is loaded.
  const current = index ?? Math.max(1, Math.floor(points.length / 2));
  return (
    <SplitPage trip={trip} route={points} status={route.status} index={current} onIndexChange={setIndex} onSplit={onSplit} />
  );
}

function PushedAddTrip({
  trips,
  onSave,
}: {
  trips: TripRecord[];
  onSave: (form: { startedAt: number; endedAt: number; distanceMeters: number | null }) => Promise<void>;
}) {
  // "now" is fixed when the page opens so the pickers' upper bound does not move while editing.
  const [now] = useState(() => Date.now());
  const [form, setForm] = useState(() => ({ ...defaultManualTrip(now), km: '' }));
  // No second save while one is running (it would come back as an overlap with itself).
  const [saving, setSaving] = useState(false);
  const problem = saving ? t('common.saving') : manualTripProblem(form, trips, Date.now());
  const km = parseKm(form.km);
  return (
    <AddTripPage
      startedAt={form.startedAt}
      endedAt={form.endedAt}
      now={now}
      problem={problem}
      onStartChange={(startedAt) => setForm((f) => ({ ...f, startedAt }))}
      onEndChange={(endedAt) => setForm((f) => ({ ...f, endedAt }))}
      onKmChange={(text) => setForm((f) => ({ ...f, km: text }))}
      onSave={() => {
        if (problem !== null || km === 'invalid') return;
        setSaving(true);
        void onSave({ startedAt: form.startedAt, endedAt: form.endedAt, distanceMeters: km }).finally(() => setSaving(false));
      }}
    />
  );
}

function saveNote(value: string, note: string | null): Promise<void> {
  const tripId = tripNoteIdFromValue(value);
  if (tripId !== null) return CarCrumbDetection.setTripParkingNote(tripId, note);
  return CarCrumbDetection.setParkingNote(parkNoteIdFromValue(value) ?? -1, note);
}

function PushedParkNote({
  value,
  note,
  pending,
  onSave,
}: {
  value: string;
  note: string | null;
  pending: boolean;
  onSave: (note: string | null) => Promise<void>;
}) {
  // The value is fixed when the page opens: a refresh must not overwrite what is being typed.
  const [initial] = useState(() => note ?? '');
  const [text, setText] = useState(initial);
  const [saving, setSaving] = useState(false);
  return (
    <ParkNotePage
      value={value}
      initial={initial}
      pending={pending}
      problem={saving ? t('common.saving') : noteProblem(text)}
      onChange={setText}
      onSave={() => {
        if (saving || noteProblem(text) !== null) return;
        setSaving(true);
        void onSave(normalizeNote(text)).finally(() => setSaving(false));
      }}
    />
  );
}

function PushedFixPark({
  value,
  title,
  current,
  showUserLocation,
  onSave,
}: {
  value: string;
  title: string;
  current: ParkingRecord | null;
  showUserLocation: boolean;
  onSave: (point: RouteCoordinate) => void;
}) {
  const [picked, setPicked] = useState<RouteCoordinate | null>(null);
  // Camera is chosen once on open; re-centring on every tap (or park refresh) jumps the map.
  const [center] = useState<RouteCoordinate | null>(() =>
    current ? { latitude: current.latitude, longitude: current.longitude } : null,
  );
  return (
    <FixParkPage
      value={value}
      title={title}
      center={center}
      picked={picked}
      onPick={setPicked}
      onSave={onSave}
      showUserLocation={showUserLocation}
    />
  );
}

/** Mounted only while the diagnostics page is pushed, so its 5 s polling stops on back. */
function PushedDiagnostics() {
  const { diagnostics, traces, refresh } = useDiagnostics();
  const { probe, recording, deleteFailed, runProbe, setRecording, deleteTraces, refreshRecording } =
    useDiagnosticsTools(refresh);
  // The 7-day switch expires on its own: re-read it whenever the diagnostics poll refreshes.
  useEffect(refreshRecording, [diagnostics, refreshRecording]);
  return (
    <DiagnosticsPage
      decisionLogValue={DECISION_LOG}
      diagnostics={diagnostics}
      traces={traces}
      probe={probe}
      recording={recording}
      deleteFailed={deleteFailed}
      onRefresh={refresh}
      onShareTrace={(name) => void shareTrace(name)}
      onProbe={runProbe}
      onSetRecording={setRecording}
      onDeleteTraces={deleteTraces}
    />
  );
}

/** Mounted only while the decision log page is pushed. */
function PushedDecisionLog() {
  return <DecisionLogPage log={useDecisionLog()} />;
}

/** Mounted only while the settings page is pushed. */
function PushedSettings({ onHistoryDeleted }: { onHistoryDeleted: () => void }) {
  const [retention, setRetention] = useState<RouteRetention | null>(() => CarCrumbDetection.getRouteRetention());
  const [directionsApp, setDirectionsAppState] = useState(getDirectionsApp);
  const [deleteStatus, setDeleteStatus] = useState<DeleteStatus>('idle');
  const [parkNotifications, setParkNotifications] = useState(() => CarCrumbDetection.getParkNotificationsEnabled());
  const [notificationAuth, setNotificationAuth] = useState<NotificationAuthorization | null>(null);
  useEffect(() => {
    void CarCrumbDetection.getNotificationAuthorization().then(setNotificationAuth, () => undefined);
  }, []);
  const [carDevices, setCarDevices] = useState<CarDeviceRecord[] | null | 'failed'>(null);
  const loadCarDevices = useCallback(
    () =>
      CarCrumbDetection.listCarDevices().then(
        (list) => setCarDevices(list),
        () => setCarDevices('failed'),
      ),
    [],
  );
  useEffect(() => {
    void loadCarDevices();
  }, [loadCarDevices]);
  return (
    <SettingsPage
      diagnosticsValue={DIAGNOSTICS}
      // Opened only on tap; the URL has no user data. A failure (no browser) changes nothing.
      onOpenPrivacyPolicy={() => void Linking.openURL(privacyPolicyUrl()).catch(() => undefined)}
      carDevices={carDevices}
      onRemoveCarDevice={(uid) => {
        setCarDevices((list) => (Array.isArray(list) ? list.filter((d) => d.uid !== uid) : list));
        void CarCrumbDetection.removeCarDevice(uid)
          .catch(() => undefined)
          .then(loadCarDevices);
      }}
      parkNotifications={parkNotifications}
      notificationAuth={notificationAuth}
      onParkNotificationsChange={(on) => {
        setParkNotifications(on);
        CarCrumbDetection.setParkNotificationsEnabled(on);
        // Never asked yet (e.g. location was off during onboarding): a user tap in the
        // foreground is the moment to show the system dialog.
        if (on && notificationAuth === 'notDetermined') {
          markAsked('notifications');
          void CarCrumbDetection.requestNotificationAuthorization().then(setNotificationAuth, () => undefined);
        }
      }}
      directionsApp={directionsApp}
      onDirectionsAppChange={(app) => {
        setDirectionsAppState(app);
        setDirectionsApp(app);
      }}
      retention={retention}
      onRetentionChange={(value) => {
        setRetention(value);
        // Resolves after the purge; on failure show what the engine actually kept.
        void CarCrumbDetection.setRouteRetention(value).catch(() => setRetention(CarCrumbDetection.getRouteRetention()));
      }}
      deleteStatus={deleteStatus}
      onDeleteHistory={() => {
        setDeleteStatus('deleting');
        CarCrumbDetection.deleteAllHistory().then(
          () => {
            setDeleteStatus('done');
            onHistoryDeleted();
          },
          () => {
            setDeleteStatus('failed');
            onHistoryDeleted();
          },
        );
      }}
    />
  );
}
