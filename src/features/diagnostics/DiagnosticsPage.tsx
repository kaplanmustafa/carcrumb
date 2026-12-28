/**
 * Field-test page (DECISIONS v1 "teşhis ekranı"): engine, permission and iOS location flags,
 * the "Araç sesini dene" CarPlay probe and the opt-in sensor recording (DECISIONS "Saha sensör
 * kaydı", "CarPlay denemesi"). Presentational; data and actions come in as props.
 */
import type { Diagnostics } from '../../../modules/carcrumb-detection';
import { DestructiveButton, Destination, FlagRow, NavLabel, NavRow, SecondaryButton, Section, Txt } from '../../design/components';
import { t } from '../../i18n';
import { formatDayMonth } from '../trips/format';
import { carAudioProbeRows, diagnosticsGroups, type DiagRow } from './rows';

export const DIAGNOSTICS = 'diagnostics';

/** Probe state: not run yet, running, result rows, or failed. */
export type ProbeState = 'idle' | 'running' | 'failed' | { current: string[]; ambient: string[] | null; inputs: string[] | null };

/** Sensor recording: off, on until a date, or unknown (bridge failed). */
export type RecordingState = { enabled: false } | { enabled: true; until: Date | null } | null;

const untilText = (d: Date | null) => (d ? t('diag.recordingUntil', { date: formatDayMonth(d) }) : t('common.on'));

export function DiagnosticsPage({
  decisionLogValue,
  diagnostics,
  traces,
  probe,
  recording,
  deleteFailed,
  onRefresh,
  onShareTrace,
  onProbe,
  onSetRecording,
  onDeleteTraces,
}: {
  /** Navigation value of "Son kararlar". */
  decisionLogValue: string;
  diagnostics: Diagnostics | null;
  /** Trace file names, newest first; empty while recording has never been on. */
  traces: string[];
  probe: ProbeState;
  recording: RecordingState;
  /** The last switch-off / delete could not remove the files. */
  deleteFailed: boolean;
  onRefresh: () => void;
  onShareTrace: (name: string) => void;
  onProbe: () => void;
  onSetRecording: (enabled: boolean) => void;
  onDeleteTraces: () => void;
}) {
  const probeRows: DiagRow[] | null = typeof probe === 'object' ? carAudioProbeRows(probe) : null;
  return (
    <Destination value={DIAGNOSTICS} title={t('diag.title')}>
      <Section>
        <NavRow value={decisionLogValue}>
          <NavLabel title={t('log.title')} iconName="history" />
        </NavRow>
      </Section>
      {diagnostics ? (
        diagnosticsGroups(diagnostics).map((g) => (
          <Section key={g.title} title={g.title} footer={g.footer}>
            {g.rows.map((r) => (
              <FlagRow key={r.label} label={r.label} value={r.value} warn={r.warn} />
            ))}
          </Section>
        ))
      ) : (
        <Section>
          <Txt tone="secondary">{t('diag.unavailable')}</Txt>
        </Section>
      )}

      <Section footer={t('diag.refreshFooter')}>
        <SecondaryButton label={t('diag.refresh')} iconName="refresh" onPress={onRefresh} />
      </Section>

      <Section
        title={t('diag.probe.title')}
        footer={t('diag.probe.footer')}>
        {probeRows?.map((r) => <FlagRow key={r.label} label={r.label} value={r.value} />)}
        {probe === 'failed' ? <Txt tone="secondary">{t('diag.probe.failed')}</Txt> : null}
        <SecondaryButton
          label={probe === 'running' ? t('diag.probe.running') : t('diag.probe.run')}
          iconName="carLink"
          onPress={() => {
            if (probe !== 'running') onProbe();
          }}
        />
      </Section>

      <Section
        title={t('diag.recording.title')}
        footer={t('diag.recording.footer')}>
        {recording === null ? (
          <Txt tone="secondary">{t('diag.recording.unreadable')}</Txt>
        ) : recording.enabled ? (
          <>
            <FlagRow label={t('common.status')} value={untilText(recording.until)} />
            <DestructiveButton
              label={t('diag.recording.off')}
              confirmTitle={t('diag.recording.offTitle')}
              confirmMessage={t('diag.recording.offMessage')}
              confirmLabel={t('diag.recording.offConfirm')}
              onConfirm={() => onSetRecording(false)}
            />
          </>
        ) : (
          <>
            <SecondaryButton label={t('diag.recording.on')} iconName="record" onPress={() => onSetRecording(true)} />
            {traces.length > 0 ? (
              <DestructiveButton
                label={t('diag.recording.delete')}
                confirmTitle={t('diag.recording.deleteTitle')}
                confirmMessage={t('diag.recording.deleteMessage')}
                confirmLabel={t('common.delete')}
                onConfirm={onDeleteTraces}
              />
            ) : null}
          </>
        )}
        {deleteFailed ? <Txt tone="secondary">{t('diag.recording.deleteFailed')}</Txt> : null}
      </Section>

      {traces.length > 0 ? (
        <Section
          title={t('diag.files.title')}
          footer={t('diag.files.footer')}>
          {traces.map((name) => (
            <SecondaryButton key={name} label={name} iconName="share" onPress={() => onShareTrace(name)} />
          ))}
        </Section>
      ) : null}
    </Destination>
  );
}
