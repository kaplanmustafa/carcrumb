/**
 * Home: "Arabam nerede" + detection status + context-dependent permission cards.
 * Presentational only (data and actions come in as props) so CI preview screens can
 * render it with synthetic data.
 */
import type { ParkingRecord } from '../../../modules/carcrumb-detection';
import type { ReactNode } from 'react';

import {
  InfoRow,
  NavLabel,
  NavRow,
  PrimaryButton,
  Screen,
  SecondaryButton,
  Section,
  StatusLabel,
  TimeRow,
  Txt,
} from '../../design/components';
import { statePresentation } from '../detection/presentation';
import { confidenceCopy, unlinkedParkCopy } from '../parking/presentation';
import { isLocationOff, needsAlwaysInSettings } from '../permissions/flow';
import type { HomeData } from './useHomeData';

export type HomeActions = {
  onDirections: (park: ParkingRecord) => void;
  onOpenSettings: () => void;
  /** Answer to "Bu senin araban mı?"; omitted in previews (the card is then hidden). */
  onAnswerCar?: (uid: string, isCar: boolean) => void;
};

const DIRECTIONS_NOTE = 'Yürüyüş rotası için park konumu yalnızca dokunduğunda Apple Haritalar’a aktarılır.';

/** Drill-down pages (history, trip detail) pushed from the home screen. */
export type HomeNavigation = {
  path: string[];
  onPathChange: (path: string[]) => void;
  destinations: ReactNode;
  historyValue: string;
  /** Field-test diagnostics page; omitted in previews. */
  diagnosticsValue?: string;
  /** Settings page; omitted in previews. */
  settingsValue?: string;
  /** Manual park correction / marking page; omitted in previews. */
  fixParkValue?: string;
  /** Add a trip by hand (konumsuz mod); omitted in previews. */
  addTripValue?: string;
};

export function HomeScreen({
  data,
  actions,
  navigation,
}: {
  data: HomeData;
  actions: HomeActions;
  navigation?: HomeNavigation;
}) {
  const location = data.diagnostics?.location;
  const locationOff = location ? isLocationOff(location.authorization, location.servicesEnabled) : false;
  const alwaysInSettings = location ? needsAlwaysInSettings(location.authorization, data.alwaysAsked, location.servicesEnabled) : false;
  const park = data.parking;
  const alternatives = park && park.confidence === 'low' ? data.recentParkings.filter((p) => p.id !== park.id) : [];
  const state = statePresentation[data.state];
  const suggestion = actions.onAnswerCar ? data.carSuggestion : null;
  const parkTitle = !park ? '' : park.unlinked ? unlinkedParkCopy.title : park.confidence === 'high' ? 'Park yeri kayıtlı' : 'Park yeri (tahmini)';
  const parkLabel = !park
    ? ''
    : park.source === 'manual'
      ? 'Elle düzeltildi'
      : park.unlinked
        ? unlinkedParkCopy.label
        : confidenceCopy[park.confidence].label;
  const parkHint = !park ? undefined : park.unlinked ? unlinkedParkCopy.hint : confidenceCopy[park.confidence].hint;
  // DECISIONS "Konumsuz mod araçları": always available; up front while location is off.
  const parkRow = navigation?.fixParkValue ? (
    <NavRow value={navigation.fixParkValue}>
      <NavLabel title={park ? 'Park yerini düzelt' : 'Park yerini işaretle'} iconName="edit" />
    </NavRow>
  ) : null;
  const addTripRow = navigation?.addTripValue ? (
    <NavRow value={navigation.addTripValue}>
      <NavLabel title="Yolculuk ekle" iconName="addTrip" />
    </NavRow>
  ) : null;

  return (
    <Screen
      title="CarCrumb"
      path={navigation?.path}
      onPathChange={navigation?.onPathChange}
      destinations={navigation?.destinations}>
      {locationOff ? (
        <Section title="Konum kapalı" footer="Kayıtlı park yerin ve geçmişin görünmeye devam eder.">
          <StatusLabel title="Otomatik kayıt kapalı" iconName="locationOff" tone="uncertain" />
          <Txt tone="secondary">
            Yolculuklarını ve park yerini otomatik kaydetmek için Ayarlar'dan CarCrumb'a konum izni ver.
          </Txt>
          <PrimaryButton label="Ayarları aç" iconName="settings" onPress={actions.onOpenSettings} />
        </Section>
      ) : null}

      {suggestion ? (
        <Section
          title="Bu senin araban mı?"
          footer="Evet dersen bu cihaza bağlıyken yapılan yolculuklar aracın sayılır ve park yeri kesin kaydedilir. Ayarlar’dan kaldırabilirsin.">
          <Txt>
            {`Telefonun ${suggestion.trips} yolculukta “${suggestion.name}” cihazına bağlıydı. Bu cihaz aracına mı ait?`}
          </Txt>
          <PrimaryButton label="Evet, aracım" iconName="car" onPress={() => actions.onAnswerCar?.(suggestion.uid, true)} />
          <SecondaryButton label="Hayır" onPress={() => actions.onAnswerCar?.(suggestion.uid, false)} />
        </Section>
      ) : null}

      {locationOff && (parkRow || addTripRow) ? (
        <Section title="Elle kaydet" footer="Konum kapalıyken park yerini haritada işaretleyebilir, yolculuğu elle ekleyebilirsin.">
          {parkRow}
          {addTripRow}
        </Section>
      ) : null}

      <Section
        title="Aracın"
        footer={park ? [parkHint, DIRECTIONS_NOTE].filter(Boolean).join(' ') : undefined}>
        {park ? (
          <>
            <StatusLabel
              title={parkTitle}
              iconName="parked"
              tone={park.confidence === 'high' ? 'parked' : 'pending'}
            />
            <TimeRow label="Park edildi" date={new Date(park.parkedAt)} />
            <InfoRow label="Güven" value={parkLabel} />
            <PrimaryButton label="Yürüyüş rotası" iconName="directions" onPress={() => actions.onDirections(park)} />
            {locationOff ? null : parkRow}
          </>
        ) : (
          <>
            <Txt>{data.storeUnavailable ? 'Kayıtlar telefonun kilidi açılınca görünür.' : 'Henüz park kaydı yok.'}</Txt>
            <Txt tone="secondary">
              {locationOff
                ? 'Konum kapalıyken park yeri kendiliğinden kaydedilmez; haritada işaretleyebilirsin.'
                : 'Araçtan inip uzaklaştığında park yerin kendiliğinden kaydedilir.'}
            </Txt>
            {locationOff ? null : parkRow}
          </>
        )}
      </Section>

      {alternatives.length > 0 ? (
        <Section title="Önceki parklar" footer="Son park tahmini ise aracın bunlardan birinde olabilir.">
          {alternatives.map((p) => (
            <ParkAlternative key={p.id} park={p} onDirections={actions.onDirections} />
          ))}
        </Section>
      ) : null}

      {alwaysInSettings ? (
        <Section title="Arka planda kayıt kapalı" footer="Ayarlar › Konum bölümünden “Her Zaman” seçeneğini açabilirsin.">
          <Txt>
            Yolculuk ve park yeri yalnızca uygulama açıkken kaydediliyor. Uygulama kapalıyken de kaydetmek için konuma
            her zaman erişim gerekiyor.
          </Txt>
          <PrimaryButton label="Ayarları aç" iconName="settings" onPress={actions.onOpenSettings} />
        </Section>
      ) : null}

      {navigation ? (
        <Section title="Geçmiş">
          <NavRow value={navigation.historyValue}>
            <NavLabel title="Yolculuklar" iconName="history" />
          </NavRow>
          {locationOff ? null : addTripRow}
          {navigation.diagnosticsValue ? (
            <NavRow value={navigation.diagnosticsValue}>
              <NavLabel title="Teşhis" iconName="diagnostics" />
            </NavRow>
          ) : null}
          {navigation.settingsValue ? (
            <NavRow value={navigation.settingsValue}>
              <NavLabel title="Ayarlar" iconName="settings" />
            </NavRow>
          ) : null}
        </Section>
      ) : null}

      <Section title="Durum" footer="Konum verilerin yalnızca bu iPhone'da kalır.">
        <StatusLabel title={state.title} iconName={state.iconName} tone={state.tone} />
        <Txt tone="secondary">{state.description}</Txt>
      </Section>
    </Screen>
  );
}

function ParkAlternative({ park, onDirections }: { park: ParkingRecord; onDirections: (p: ParkingRecord) => void }) {
  return (
    <>
      <TimeRow
        label={park.unlinked ? unlinkedParkCopy.title : `${confidenceCopy[park.confidence].label} güven`}
        date={new Date(park.parkedAt)}
      />
      <SecondaryButton label="Bu parka rota" iconName="directions" onPress={() => onDirections(park)} />
    </>
  );
}
