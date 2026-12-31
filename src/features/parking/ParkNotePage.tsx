/** "Otopark notu": the user's own text for the current park. Presentational. */
import { Destination, NoteField, PrimaryButton, Section } from '../../design/components';
import { t } from '../../i18n';
import { NOTE_MAX_LENGTH } from './note';

export function ParkNotePage({
  value,
  initial,
  problem,
  onChange,
  onSave,
}: {
  /** Navigation value of this page (parkNoteValue(id)). */
  value: string;
  /** Text when the page opens; the field keeps its own state afterwards. */
  initial: string;
  /** Blocks saving (too long, already saving). */
  problem: string | null;
  onChange: (text: string) => void;
  onSave: () => void;
}) {
  return (
    <Destination value={value} title={t('parkNote.title')}>
      <Section footer={t('parkNote.footer')}>
        <NoteField initial={initial} placeholder={t('parkNote.placeholder')} maxLength={NOTE_MAX_LENGTH} onChange={onChange} />
      </Section>
      <Section footer={problem ?? undefined}>
        {problem ? null : <PrimaryButton label={t('parkNote.save')} iconName="parkNote" onPress={onSave} />}
      </Section>
    </Destination>
  );
}
