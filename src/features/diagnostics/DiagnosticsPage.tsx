/**
 * Field-test page (DECISIONS v1 "teşhis ekranı"): engine, permission and iOS location flags,
 * the "Araç sesini dene" CarPlay probe and the opt-in sensor recording (DECISIONS "Saha sensör
 * kaydı", "CarPlay denemesi"). Presentational; data and actions come in as props.
 */
import type { Diagnostics } from '../../../modules/carcrumb-detection';
import { DestructiveButton, Destination, FlagRow, SecondaryButton, Section, Txt } from '../../design/components';
import { carAudioProbeRows, diagnosticsGroups, type DiagRow } from './rows';

export const DIAGNOSTICS = 'diagnostics';

/** Probe state: not run yet, running, result rows, or failed. */
export type ProbeState = 'idle' | 'running' | 'failed' | { current: string[]; ambient: string[] | null; inputs: string[] | null };

/** Sensor recording: off, on until a date, or unknown (bridge failed). */
export type RecordingState = { enabled: false } | { enabled: true; until: Date | null } | null;

const untilText = (d: Date | null) =>
  d ? `${d.toLocaleDateString('tr-TR', { day: 'numeric', month: 'long' })} tarihine kadar açık` : 'Açık';

export function DiagnosticsPage({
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
    <Destination value={DIAGNOSTICS} title="Teşhis">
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
          <Txt tone="secondary">Teşhis bilgisi alınamadı: algılama motoru çalışmıyor olabilir.</Txt>
        </Section>
      )}

      <Section footer="Değerler her 5 saniyede bir kendiliğinden yenilenir.">
        <SecondaryButton label="Şimdi yenile" iconName="refresh" onPress={onRefresh} />
      </Section>

      <Section
        title="Araç sesi denemesi"
        footer="Araçtayken ve telefon CarPlay'e bağlıyken dokun. Çalan sesi kesmez, mikrofon izni istemez; yalnızca bağlantı türlerini gösterir.">
        {probeRows?.map((r) => <FlagRow key={r.label} label={r.label} value={r.value} />)}
        {probe === 'failed' ? <Txt tone="secondary">Deneme yapılamadı.</Txt> : null}
        <SecondaryButton
          label={probe === 'running' ? 'Deneniyor…' : 'Araç sesini dene'}
          iconName="carLink"
          onPress={() => {
            if (probe !== 'running') onProbe();
          }}
        />
      </Section>

      <Section
        title="Sensör kaydı"
        footer="Kayıt gerçek konum ve rota içerir; yalnızca bu telefonda tutulur, hiçbir yere gönderilmez. 7 gün sonra kendiliğinden kapanır. Kapatınca kayıtlar silinir. Geçmişten sildiğin yolculuklar da kayıt silinene kadar bu dosyalarda kalır.">
        {recording === null ? (
          <Txt tone="secondary">Kayıt durumu okunamadı.</Txt>
        ) : recording.enabled ? (
          <>
            <FlagRow label="Durum" value={untilText(recording.until)} />
            <DestructiveButton
              label="Kaydı kapat"
              confirmTitle="Sensör kaydı kapatılsın mı?"
              confirmMessage="Telefondaki tüm sensör kayıtları silinir."
              confirmLabel="Kapat ve sil"
              onConfirm={() => onSetRecording(false)}
            />
          </>
        ) : (
          <>
            <SecondaryButton label="Kaydı aç (7 gün)" iconName="record" onPress={() => onSetRecording(true)} />
            {traces.length > 0 ? (
              <DestructiveButton
                label="Kayıtları sil"
                confirmTitle="Sensör kayıtları silinsin mi?"
                confirmMessage="Telefondaki tüm sensör kayıtları silinir. Bu geri alınamaz."
                confirmLabel="Sil"
                onConfirm={onDeleteTraces}
              />
            ) : null}
          </>
        )}
        {deleteFailed ? <Txt tone="secondary">Kayıtlar silinemedi. Tekrar dene.</Txt> : null}
      </Section>

      {traces.length > 0 ? (
        <Section
          title="Kayıt dosyaları"
          footer="Yalnızca kendin paylaş; dosyayı repoya ya da başka bir yere ekleme. 14 günden eski kayıtlar kendiliğinden silinir.">
          {traces.map((name) => (
            <SecondaryButton key={name} label={name} iconName="share" onPress={() => onShareTrace(name)} />
          ))}
        </Section>
      ) : null}
    </Destination>
  );
}
