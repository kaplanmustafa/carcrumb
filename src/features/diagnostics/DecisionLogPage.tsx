/**
 * "Son kararlar": why a trip or park was (not) saved, newest first (DECISIONS "Karar günlüğü").
 * Presentational; read only, nothing to share or edit.
 */
import type { DecisionLogEntry } from '../../../modules/carcrumb-detection';
import { Destination, DetailRow, Section, Txt } from '../../design/components';
import { t } from '../../i18n';
import { decisionRows } from './decisionLog';

export const DECISION_LOG = 'decision-log';

/** null: still loading. */
export type DecisionLogState = DecisionLogEntry[] | 'failed' | null;

export function DecisionLogPage({ log }: { log: DecisionLogState }) {
  return (
    <Destination value={DECISION_LOG} title={t('log.title')}>
      <Section footer={t('log.footer')}>
        {log === null ? null : log === 'failed' ? (
          <Txt tone="secondary">{t('log.failed')}</Txt>
        ) : log.length === 0 ? (
          <Txt tone="secondary">{t('log.empty')}</Txt>
        ) : (
          decisionRows(log).map((r) => <DetailRow key={r.key} title={r.title} detail={r.detail} />)
        )}
      </Section>
    </Destination>
  );
}
