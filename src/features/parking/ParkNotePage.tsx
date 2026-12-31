/** "Otopark notu": the user's own text for the current park. Presentational. */
import { Destination, NoteField, PrimaryButton, Section } from '../../design/components';
import { t } from '../../i18n';
import { NOTE_MAX_LENGTH } from './note';

export function ParkNotePage({
  value,
  initial,
  pending = false,
  problem,
  onChange,
  onSave,
}: {
  /** Navigation value of this page (parkNoteValue(id) or tripNoteValue(id)). */
  value: string;
  /** Text when the page opens; the field keeps its own state afterwards. */
  initial: string;
  /** The park is not written yet; the note waits for it. */
  pending?: boolean;
  /** Blocks saving (too long, already saving). */
  problem: string | null;
  onChange: (text: string) => void;
  onSave: () => void;
}) {
  return (
    <Destination value={value} title={t('parkNote.title')}>
      <Section footer={pending ? t('parkNote.footerPending') : t('parkNote.footer')}>
        <NoteField initial={initial} placeholder={t('parkNote.placeholder')} maxLength={NOTE_MAX_LENGTH} onChange={onChange} />
      </Section>
      <Section footer={problem ?? undefined}>
        {problem ? null : <PrimaryButton label={t('parkNote.save')} iconName="parkNote" onPress={onSave} />}
      </Section>
    </Destination>
  );
}
