/**
 * Manual corrections (DECISIONS "Manuel düzeltmeler"): trip actions section, split page,
 * park correction page. Presentational; data and actions come in as props.
 */
import type { RoutePoint, TripRecord } from '../../../modules/carcrumb-detection';
import {
  Destination,
  DestructiveButton,
  InfoRow,
  NavLabel,
  NavRow,
  PrimaryButton,
  RangeRow,
  Section,
  Txt,
} from '../../design/components';
import { PickPointMap, RouteMap } from '../../design/RouteMap';
import { cameraForRoute, type RouteCoordinate } from './camera';
import { canEdit, splitPreview, splitRange } from './edit';
import { formatDistance, formatTime } from './format';

export const splitValue = (id: number) => `split:${id}`;
export const splitIdFromValue = (value: string): number | null => {
  const m = /^split:(\d+)$/.exec(value);
  return m ? Number(m[1]) : null;
};
export const FIX_PARK = 'fixpark';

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
}: {
  trip: TripRecord;
  /** The merge target (next trip), if any. */
  next: TripRecord | null;
  canSplit: boolean;
  actions: TripEditActions;
}) {
  if (!canEdit(trip)) return null;
  return (
    <Section title="Düzelt" footer="Düzeltmeler bu cihazdaki kayıtları kalıcı olarak değiştirir.">
      {trip.status === 'uncertain' ? (
        <PrimaryButton label="Bu benim aracımdı" iconName="confirm" onPress={() => actions.onSetConfirmed(trip, true)} />
      ) : (
        <DestructiveButton
          label="Araç değildim"
          confirmTitle="Yolculuk belirsiz olarak işaretlensin mi?"
          confirmMessage="Bu yolculuk istatistiklerden çıkar ve kayıtlı park yeri silinir."
          confirmLabel="Belirsiz yap"
          onConfirm={() => actions.onSetConfirmed(trip, false)}
        />
      )}
      {canSplit ? (
        <NavRow value={splitValue(trip.id)}>
          <NavLabel title="Yolculuğu böl" iconName="split" />
        </NavRow>
      ) : null}
      {next ? (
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
  center,
  picked,
  onPick,
  onSave,
  showUserLocation,
}: {
  /** Fixed camera centre chosen when the page opens (current park); taps do not move it. */
  center: RouteCoordinate | null;
  picked: RouteCoordinate | null;
  onPick: (point: RouteCoordinate) => void;
  onSave: (point: RouteCoordinate) => void;
  showUserLocation: boolean;
}) {
  return (
    <Destination value={FIX_PARK} title="Park yerini düzelt">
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
