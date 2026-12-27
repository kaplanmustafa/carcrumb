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
import { t } from '../../i18n';
import { statePresentation } from '../detection/presentation';
import { confidenceCopy, confidenceRowLabel, unlinkedParkCopy } from '../parking/presentation';
import { isLocationOff, needsAlwaysInSettings } from '../permissions/flow';
import type { HomeData } from './useHomeData';

export type HomeActions = {
  onDirections: (park: ParkingRecord) => void;
  onOpenSettings: () => void;
  /** Answer to "Bu senin araban mı?"; omitted in previews (the card is then hidden). */
  onAnswerCar?: (uid: string, isCar: boolean) => void;
};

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
  const parkTitle = !park ? '' : park.unlinked ? unlinkedParkCopy.title : park.confidence === 'high' ? t('home.park.titleHigh') : t('home.park.titleLow');
  const parkLabel = !park
    ? ''
    : park.source === 'manual'
      ? t('home.park.manual')
      : park.unlinked
        ? unlinkedParkCopy.label
        : confidenceCopy[park.confidence].label;
  const parkHint = !park ? undefined : park.unlinked ? unlinkedParkCopy.hint : confidenceCopy[park.confidence].hint;
  // DECISIONS "Konumsuz mod araçları": always available; up front while location is off.
  const parkRow = navigation?.fixParkValue ? (
    <NavRow value={navigation.fixParkValue}>
      <NavLabel title={park ? t('park.fix') : t('park.mark')} iconName="edit" />
    </NavRow>
  ) : null;
  const addTripRow = navigation?.addTripValue ? (
    <NavRow value={navigation.addTripValue}>
      <NavLabel title={t('trips.add')} iconName="addTrip" />
    </NavRow>
  ) : null;

  return (
    <Screen
      title="CarCrumb"
      path={navigation?.path}
      onPathChange={navigation?.onPathChange}
      destinations={navigation?.destinations}>
      {locationOff ? (
        <Section title={t('home.locationOff.title')} footer={t('home.locationOff.footer')}>
          <StatusLabel title={t('home.locationOff.status')} iconName="locationOff" tone="uncertain" />
          <Txt tone="secondary">{t('home.locationOff.body')}</Txt>
          <PrimaryButton label={t('home.openSettings')} iconName="settings" onPress={actions.onOpenSettings} />
        </Section>
      ) : null}

      {suggestion ? (
        <Section title={t('home.car.title')} footer={t('home.car.footer')}>
          <Txt>{t('home.car.body', { count: suggestion.trips, name: suggestion.name })}</Txt>
          <PrimaryButton label={t('home.car.yes')} iconName="car" onPress={() => actions.onAnswerCar?.(suggestion.uid, true)} />
          <SecondaryButton label={t('home.car.no')} onPress={() => actions.onAnswerCar?.(suggestion.uid, false)} />
        </Section>
      ) : null}

      {locationOff && (parkRow || addTripRow) ? (
        <Section title={t('home.manual.title')} footer={t('home.manual.footer')}>
          {parkRow}
          {addTripRow}
        </Section>
      ) : null}

      <Section
        title={t('home.park.section')}
        footer={park ? [parkHint, t('home.directionsNote')].filter(Boolean).join(' ') : undefined}>
        {park ? (
          <>
            <StatusLabel
              title={parkTitle}
              iconName="parked"
              tone={park.confidence === 'high' ? 'parked' : 'pending'}
            />
            <TimeRow label={t('home.park.parkedAt')} date={new Date(park.parkedAt)} />
            <InfoRow label={t('home.park.confidence')} value={parkLabel} />
            <PrimaryButton label={t('home.park.directions')} iconName="directions" onPress={() => actions.onDirections(park)} />
            {locationOff ? null : parkRow}
          </>
        ) : (
          <>
            <Txt>{data.storeUnavailable ? t('home.park.storeUnavailable') : t('home.park.none')}</Txt>
            <Txt tone="secondary">
              {locationOff
                ? t('home.park.noneLocationOff')
                : t('home.park.noneHint')}
            </Txt>
            {locationOff ? null : parkRow}
          </>
        )}
      </Section>

      {alternatives.length > 0 ? (
        <Section title={t('home.previous.title')} footer={t('home.previous.footer')}>
          {alternatives.map((p) => (
            <ParkAlternative key={p.id} park={p} onDirections={actions.onDirections} />
          ))}
        </Section>
      ) : null}

      {alwaysInSettings ? (
        <Section title={t('home.always.title')} footer={t('home.always.footer')}>
          <Txt>{t('home.always.body')}</Txt>
          <PrimaryButton label={t('home.openSettings')} iconName="settings" onPress={actions.onOpenSettings} />
        </Section>
      ) : null}

      {navigation ? (
        <Section title={t('home.history.title')}>
          <NavRow value={navigation.historyValue}>
            <NavLabel title={t('trips.title')} iconName="history" />
          </NavRow>
          {locationOff ? null : addTripRow}
          {navigation.diagnosticsValue ? (
            <NavRow value={navigation.diagnosticsValue}>
              <NavLabel title={t('diag.title')} iconName="diagnostics" />
            </NavRow>
          ) : null}
          {navigation.settingsValue ? (
            <NavRow value={navigation.settingsValue}>
              <NavLabel title={t('settings.title')} iconName="settings" />
            </NavRow>
          ) : null}
        </Section>
      ) : null}

      <Section title={t('home.status.title')} footer={t('home.status.footer')}>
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
        label={park.unlinked ? unlinkedParkCopy.title : confidenceRowLabel(park.confidence)}
        date={new Date(park.parkedAt)}
      />
      <SecondaryButton label={t('home.previous.directions')} iconName="directions" onPress={() => onDirections(park)} />
    </>
  );
}
