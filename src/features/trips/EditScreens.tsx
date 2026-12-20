/**
 * Manual corrections (DECISIONS "Manuel düzeltmeler"): trip actions section, split page,
 * park correction page. Presentational; data and actions come in as props.
 */
import type { RoutePoint, TripRecord } from '../../../modules/carcrumb-detection';
import {
  DateTimeRow,
  Destination,
  DestructiveButton,
  InfoRow,
  NavLabel,
  NavRow,
  NumberField,
  PrimaryButton,
  RangeRow,
  Section,
  Txt,
} from '../../design/components';
import { PickPointMap, RouteMap } from '../../design/RouteMap';
import { cameraForRoute, type RouteCoordinate } from './camera';
import { canEdit, splitPreview, splitRange } from './edit';
import { EARLIEST_MANUAL_TRIP } from './manualTrip';
import { formatDistance, formatTime } from './format';

export const splitValue = (id: number) => `split:${id}`;
export const splitIdFromValue = (value: string): number | null => {
  const m = /^split:(\d+)$/.exec(value);
  return m ? Number(m[1]) : null;
};
export const FIX_PARK = 'fixpark';
/** Pin page opened right after adding a trip: the pin is bound to that trip. */
export const fixParkValue = (tripId: number) => `fixpark:${tripId}`;
export const fixParkTripFromValue = (value: string): number | null => {
  const m = /^fixpark:(\d+)$/.exec(value);
  return m ? Number(m[1]) : null;
};
export const isFixParkValue = (value: string) => value === FIX_PARK || fixParkTripFromValue(value) !== null;
export const ADD_TRIP = 'addtrip';

export type TripEditActions = {
  onSetConfirmed: (trip: TripRecord, confirmed: boolean) => void;
  onDelete: (trip: TripRecord) => void;
  onMergeWithNext: (trip: TripRecord, next: TripRecord) => void;
};

/** "Düzelt" section at the bottom of a trip page. Nothing for a running trip. */
export function TripEditSection({
  trip,
  next,
  canSplit,
  actions,
  hasUnlinkedPark = false,
}: {
  trip: TripRecord;
  /** Uncertain trip with an "Olası park": offer removing it ("Araç değildim"). */
  hasUnlinkedPark?: boolean;
  /** The merge target (next trip), if any. */
  next: TripRecord | null;
  canSplit: boolean;
  actions: TripEditActions;
}) {
  if (!canEdit(trip)) return null;
  // DECISIONS "Konumsuz mod araçları": a hand-added trip can only be deleted.
  const manual = trip.source === 'manual';
  return (
    <Section title="Düzelt" footer="Düzeltmeler bu cihazdaki kayıtları kalıcı olarak değiştirir.">
      {manual ? null : trip.status === 'uncertain' ? (
        <>
          <PrimaryButton label="Bu benim aracımdı" iconName="confirm" onPress={() => actions.onSetConfirmed(trip, true)} />
          {hasUnlinkedPark ? (
            <DestructiveButton
              label="Araç değildim"
              confirmTitle="Olası park silinsin mi?"
              confirmMessage="Bu yolculuk belirsiz kalır ve onun olası park yeri silinir."
              confirmLabel="Parkı sil"
              onConfirm={() => actions.onSetConfirmed(trip, false)}
            />
          ) : null}
        </>
      ) : (
        <DestructiveButton
          label="Araç değildim"
          confirmTitle="Yolculuk belirsiz olarak işaretlensin mi?"
          confirmMessage="Bu yolculuk istatistiklerden çıkar ve kayıtlı park yeri silinir."
          confirmLabel="Belirsiz yap"
          onConfirm={() => actions.onSetConfirmed(trip, false)}
        />
      )}
      {canSplit && !manual ? (
        <NavRow value={splitValue(trip.id)}>
          <NavLabel title="Yolculuğu böl" iconName="split" />
        </NavRow>
      ) : null}
      {next && !manual ? (
        <DestructiveButton
          label="Sonraki yolculukla birleştir"
          confirmTitle="İki yolculuk birleştirilsin mi?"
          confirmMessage={`${formatTime(next.startedAt)}'teki yolculukla tek yolculuk olur. Aradaki park yeri silinir.`}
          confirmLabel="Birleştir"
          onConfirm={() => actions.onMergeWithNext(trip, next)}
        />
      ) : null}
      <DestructiveButton
        label="Yolculuğu sil"
        confirmTitle="Yolculuk silinsin mi?"
        confirmMessage="Yolculuk, rotası ve park yeri bu cihazdan kalıcı olarak silinir. Geri alınamaz."
        confirmLabel="Sil"
        onConfirm={() => actions.onDelete(trip)}
      />
    </Section>
  );
}

/** Choose a route point and split the trip there. */
export function SplitPage({
  trip,
  route,
  status = 'ready',
  index,
  onIndexChange,
  onSplit,
}: {
  trip: TripRecord;
  route: RoutePoint[];
  /** Route load state; `route` is only meaningful when 'ready'. */
  status?: 'loading' | 'ready' | 'error';
  index: number;
  onIndexChange: (index: number) => void;
  onSplit: (trip: TripRecord, atIndex: number) => void;
}) {
  const range = status === 'ready' ? splitRange(route) : null;
  const preview = range ? splitPreview(trip, route, index) : null;
  const camera = cameraForRoute(route);
  return (
    <Destination value={splitValue(trip.id)} title="Yolculuğu böl">
      {range && preview && camera ? (
        <>
          <Section footer="Kaydırıcıyla bölme noktasını rota üzerinde seç.">
            <RouteMap points={route} camera={camera} highlight={route[index]} />
            <RangeRow value={index} min={range.min} max={range.max} onChange={onIndexChange} />
          </Section>
          <Section title="Sonuç" footer="Park yeri ikinci yolculukta kalır.">
            <InfoRow
              label="1. yolculuk"
              value={`${formatTime(preview[0].startedAt)}–${formatTime(preview[0].endedAt)} · ${formatDistance(preview[0].distanceMeters)}`}
            />
            <InfoRow
              label="2. yolculuk"
              value={`${formatTime(preview[1].startedAt)}–${formatTime(preview[1].endedAt)} · ${formatDistance(preview[1].distanceMeters)}`}
            />
            <PrimaryButton label="Burada böl" iconName="split" onPress={() => onSplit(trip, index)} />
          </Section>
        </>
      ) : (
        <Section>
          <Txt tone="secondary">
            {status === 'loading'
              ? 'Rota yükleniyor…'
              : status === 'error'
                ? 'Rota şu an okunamadı.'
                : 'Bu yolculuğun rotası bölmek için yeterli değil.'}
          </Txt>
        </Section>
      )}
    </Destination>
  );
}

/** Tap the map where the car is; save makes it a manual, high-confidence park. */
export function FixParkPage({
  value = FIX_PARK,
  title = 'Park yerini düzelt',
  center,
  picked,
  onPick,
  onSave,
  showUserLocation,
}: {
  /** Navigation value of this page (FIX_PARK or fixParkValue(tripId)). */
  value?: string;
  title?: string;
  /** Fixed camera centre chosen when the page opens (current park); taps do not move it. */
  center: RouteCoordinate | null;
  picked: RouteCoordinate | null;
  onPick: (point: RouteCoordinate) => void;
  onSave: (point: RouteCoordinate) => void;
  showUserLocation: boolean;
}) {
  return (
    <Destination value={value} title={title}>
      <Section
        footer={
          showUserLocation
            ? 'Haritada aracının olduğu yere dokun. Mavi nokta şu anki konumun.'
            : 'Haritada aracının olduğu yere dokun.'
        }
      >
        {center ? (
          <PickPointMap
            camera={{ coordinates: center, zoom: 17 }}
            picked={picked}
            onPick={onPick}
            showUserLocation={showUserLocation}
          />
        ) : (
          <PickPointMap
            camera={{ coordinates: { latitude: 0, longitude: 0 }, zoom: 3 }}
            picked={picked}
            onPick={onPick}
            showUserLocation={showUserLocation}
          />
        )}
      </Section>
      {picked ? (
        <Section footer="Elle seçtiğin yer, otomatik kayıtların önüne geçer; sonraki yolculuğun parkı onun yerini alır.">
          <PrimaryButton label="Park yerini kaydet" iconName="edit" onPress={() => onSave(picked)} />
        </Section>
      ) : null}
    </Destination>
  );
}

/** Add a trip by hand (konumsuz mod): start/end, optional km. `problem` blocks saving. */
export function AddTripPage({
  startedAt,
  endedAt,
  now,
  problem,
  onStartChange,
  onEndChange,
  onKmChange,
  onSave,
}: {
  startedAt: number;
  endedAt: number;
  now: number;
  problem: string | null;
  onStartChange: (ms: number) => void;
  onEndChange: (ms: number) => void;
  onKmChange: (text: string) => void;
  onSave: () => void;
}) {
  return (
    <Destination value={ADD_TRIP} title="Yolculuk ekle">
      <Section footer="Rota kaydedilmez; yolculuk geçmişte “Elle eklendi” olarak görünür.">
        <DateTimeRow label="Başlangıç" value={startedAt} min={EARLIEST_MANUAL_TRIP} max={now} onChange={onStartChange} />
        <DateTimeRow label="Bitiş" value={endedAt} max={now} onChange={onEndChange} />
        <NumberField label="Mesafe (km)" placeholder="İsteğe bağlı" onChange={onKmChange} />
      </Section>
      <Section footer={problem ?? 'Kaydedince park yerini haritada işaretleyebilirsin.'}>
        {problem ? null : <PrimaryButton label="Kaydet" iconName="confirm" onPress={onSave} />}
      </Section>
    </Destination>
  );
}
