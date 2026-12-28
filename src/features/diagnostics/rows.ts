/**
 * Diagnostics → labelled rows for the field-test screen. Pure, so the mapping is tested.
 * Diagnostics contain no coordinates by design (see the bridge type).
 */
import type {
  AudioPortKind,
  AudioRouteKind,
  Diagnostics,
  LiveUpdateDiagnostics,
  LocationAuthorization,
  MotionAuthorization,
  ServiceSessionDiagnostics,
} from '../../../modules/carcrumb-detection';
import { localized, t } from '../../i18n';
import { statePresentation } from '../detection/presentation';

export type DiagRow = { label: string; value: string; warn?: boolean };
export type DiagGroup = { title: string; footer?: string; rows: DiagRow[] };

const yesNo = (b: boolean) => (b ? t('common.yes') : t('common.no'));

const locationAuth: Record<LocationAuthorization, string> = localized(
  ['notDetermined', 'restricted', 'denied', 'whenInUse', 'always', 'unknown', 'unavailable'] as const,
  (k) => t(`diag.locationAuth.${k}`),
);

const motionAuth: Record<MotionAuthorization, string> = localized(
  ['notDetermined', 'restricted', 'denied', 'authorized', 'unknown'] as const,
  (k) => (k === 'authorized' ? t('diag.motionAuth.authorized') : t(`diag.locationAuth.${k}`)),
);

const routeLabels: Record<AudioRouteKind, string> = localized(['carPlay', 'bluetooth', 'speaker', 'other'] as const, (k) =>
  k === 'carPlay' ? 'CarPlay' : k === 'bluetooth' ? 'Bluetooth' : k === 'speaker' ? t('common.speaker') : t('common.other'),
);

const sessionLabels: Record<keyof ServiceSessionDiagnostics, string> = localized(
  [
    'authorizationDenied',
    'authorizationDeniedGlobally',
    'authorizationRestricted',
    'insufficientlyInUse',
    'serviceSessionRequired',
    'fullAccuracyDenied',
    'alwaysAuthorizationDenied',
    'authorizationRequestInProgress',
  ] as const,
  (k) => t(`diag.session.${k}`),
);

const liveLabels: Record<keyof LiveUpdateDiagnostics, string> = localized(
  ['stationary', 'locationUnavailable', 'accuracyLimited', 'insufficientlyInUse', 'serviceSessionRequired'] as const,
  (k) => (k === 'insufficientlyInUse' || k === 'serviceSessionRequired' ? t(`diag.session.${k}`) : t(`diag.live.${k}`)),
);

/** Flags that mean "detection will not work well" — shown with a warning tone. */
const sessionWarnings = new Set<keyof ServiceSessionDiagnostics>([
  'authorizationDenied',
  'authorizationDeniedGlobally',
  'authorizationRestricted',
  'insufficientlyInUse',
  'fullAccuracyDenied',
  'alwaysAuthorizationDenied',
]);
const liveWarnings = new Set<keyof LiveUpdateDiagnostics>(['locationUnavailable', 'accuracyLimited', 'insufficientlyInUse']);

function flagRows<K extends string>(flags: Record<K, boolean>, labels: Record<K, string>, warnings: Set<K>): DiagRow[] {
  return (Object.keys(labels) as K[]).map((k) => ({
    label: labels[k],
    value: yesNo(flags[k]),
    warn: flags[k] && warnings.has(k),
  }));
}

export function diagnosticsGroups(d: Diagnostics): DiagGroup[] {
  const e = d.engine;
  const gpsPending = e.gpsRequested && !e.gpsActive;
  return [
    {
      title: t('diag.engine.title'),
      footer: gpsPending ? t('diag.engine.gpsPending') : undefined,
      rows: [
        { label: t('diag.engine.running'), value: yesNo(e.started), warn: !e.started },
        { label: t('common.status'), value: statePresentation[e.state].title },
        { label: t('diag.engine.gpsActive'), value: yesNo(e.gpsActive) },
        { label: t('diag.engine.gpsRequested'), value: yesNo(e.gpsRequested), warn: gpsPending },
        { label: t('diag.engine.geofence'), value: yesNo(e.geofenceActive) },
        { label: t('diag.engine.restGeofence'), value: yesNo(e.restGeofenceActive) },
        { label: t('diag.engine.carLink'), value: yesNo(e.carLinkConnected) },
        { label: t('diag.engine.audioRoute'), value: routeLabels[d.carLink.route] },
        { label: t('diag.engine.knownCar'), value: yesNo(d.carLink.knownCarConnected) },
        { label: t('diag.engine.trace'), value: yesNo(e.traceRecording) },
      ],
    },
    {
      title: t('diag.location.title'),
      rows: [
        {
          label: t('diag.location.authorization'),
          value: locationAuth[d.location.authorization],
          warn: d.location.authorization !== 'always',
        },
        {
          label: t('diag.location.accuracy'),
          value:
            d.location.accuracy === undefined
              ? '—'
              : d.location.accuracy === 'full'
                ? t('diag.location.accuracyFull')
                : t('diag.location.accuracyReduced'),
          warn: d.location.accuracy === 'reduced',
        },
        { label: t('diag.location.services'), value: d.location.servicesEnabled ? t('common.on') : t('common.off'), warn: !d.location.servicesEnabled },
      ],
    },
    {
      title: t('diag.motion.title'),
      rows: [
        { label: t('diag.motion.available'), value: yesNo(d.motion.available), warn: !d.motion.available },
        { label: t('diag.location.authorization'), value: motionAuth[d.motion.authorization], warn: d.motion.authorization !== 'authorized' },
      ],
    },
    {
      title: t('diag.session.title'),
      footer: d.serviceSession ? undefined : t('diag.session.empty'),
      rows: d.serviceSession ? flagRows(d.serviceSession, sessionLabels, sessionWarnings) : [],
    },
    {
      title: t('diag.live.title'),
      footer: d.liveUpdates ? undefined : t('diag.live.empty'),
      rows: d.liveUpdates ? flagRows(d.liveUpdates, liveLabels, liveWarnings) : [],
    },
  ];
}

/** Port kinds returned by `probeCarAudio` (types only: no names or ids). */
export type ProbePortKind = AudioPortKind;

/** Product and standard names stay as they are; the rest comes from the dictionary. */
const fixedPortLabels: Partial<Record<ProbePortKind, string>> = {
  carPlay: 'CarPlay',
  bluetoothLE: 'Bluetooth LE',
  usb: 'USB',
  airPlay: 'AirPlay',
  hdmi: 'HDMI',
};

const probePortLabels: Record<ProbePortKind, string> = localized(
  ['carPlay', 'bluetoothA2DP', 'bluetoothHFP', 'bluetoothLE', 'speaker', 'receiver', 'headphones', 'usb', 'airPlay', 'hdmi', 'other'] as const,
  (k) => {
    switch (k) {
      case 'bluetoothA2DP':
      case 'bluetoothHFP':
      case 'receiver':
      case 'headphones':
        return t(`diag.port.${k}`);
      case 'speaker':
        return t('common.speaker');
      case 'other':
        return t('common.other');
      default:
        return fixedPortLabels[k] ?? t('common.other');
    }
  },
);

const portList = (kinds: string[] | null): string => {
  if (kinds === null) return t('diag.port.unreadable');
  if (kinds.length === 0) return t('diag.port.none');
  return kinds.map((k) => (Object.prototype.hasOwnProperty.call(probePortLabels, k) ? probePortLabels[k as ProbePortKind] : t('common.other'))).join(', ');
};

/** "Araç sesini dene" result → rows (DECISIONS "CarPlay denemesi"). */
export function carAudioProbeRows(result: { current: string[]; ambient: string[] | null; inputs: string[] | null }): DiagRow[] {
  return [
    { label: t('diag.probe.current'), value: portList(result.current) },
    { label: t('diag.probe.ambient'), value: portList(result.ambient) },
    { label: t('diag.probe.inputs'), value: portList(result.inputs) },
  ];
}
