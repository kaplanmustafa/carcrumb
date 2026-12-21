import { useCallback, useEffect, useRef, useState } from 'react';
import { AppState, Share } from 'react-native';

import CarCrumbDetection, { type Diagnostics } from '../../../modules/carcrumb-detection';
import type { ProbeState, RecordingState } from './DiagnosticsPage';

const REFRESH_MS = 5_000;

/**
 * Live diagnostics while the page is on screen (mount it only while it is pushed): polls
 * every 5 s and on state changes. Contains no coordinates.
 */
export function useDiagnostics(): { diagnostics: Diagnostics | null; traces: string[]; refresh: () => void } {
  const [state, setState] = useState<{ diagnostics: Diagnostics | null; traces: string[] }>({ diagnostics: null, traces: [] });
  const latest = useRef(0);
  const mounted = useRef(true);

  const refresh = useCallback(() => {
    const run = ++latest.current;
    void CarCrumbDetection.getDiagnostics()
      .catch(() => null)
      .then((diagnostics) => {
        if (!mounted.current || run !== latest.current) return;
        setState({ diagnostics, traces: CarCrumbDetection.listTraces() });
      });
  }, []);

  useEffect(() => {
    mounted.current = true;
    const sub = CarCrumbDetection.addListener('onStateChange', refresh);
    // Poll only while the app is in the foreground: with the page left open during a drive the
    // JS timers would otherwise keep crossing to the engine queue every 5 s in the background.
    let timer: ReturnType<typeof setInterval> | null = null;
    const start = () => {
      if (timer === null) timer = setInterval(refresh, REFRESH_MS);
    };
    const stop = () => {
      if (timer !== null) clearInterval(timer);
      timer = null;
    };
    const appSub = AppState.addEventListener('change', (s) => {
      if (s === 'active') {
        refresh();
        start();
      } else {
        stop();
      }
    });
    if (AppState.currentState !== 'background') start();
    refresh();
    return () => {
      mounted.current = false;
      sub.remove();
      appSub.remove();
      stop();
    };
  }, [refresh]);

  return { ...state, refresh };
}

/**
 * Opens the iOS share sheet for one sensor trace. Only the user's explicit tap shares it;
 * the path is never logged. No-op when the file is gone.
 */
export async function shareTrace(name: string): Promise<void> {
  const path = CarCrumbDetection.getTracePath(name);
  if (!path) return;
  // The path contains spaces ("Application Support"): encode it for a valid file URL.
  await Share.share({ url: `file://${encodeURI(path)}` }).catch(() => undefined);
}

/** Reads the opt-in sensor recording state (DECISIONS "Saha sensör kaydı"); null if unreadable. */
export function readRecording(): RecordingState {
  try {
    const r = CarCrumbDetection.getTraceRecording();
    return r.enabled ? { enabled: true, until: r.until === null ? null : new Date(r.until) } : { enabled: false };
  } catch {
    return null;
  }
}

/** "Araç sesini dene" + sensor recording switch for the diagnostics page. */
export function useDiagnosticsTools(onTracesChanged: () => void): {
  probe: ProbeState;
  recording: RecordingState;
  /** True when the last switch-off or delete could not remove the trace files. */
  deleteFailed: boolean;
  runProbe: () => void;
  setRecording: (enabled: boolean) => void;
  deleteTraces: () => void;
  /** Re-reads the switch (it expires on its own after 7 days). */
  refreshRecording: () => void;
} {
  const [probe, setProbe] = useState<ProbeState>('idle');
  const [recording, setRecordingState] = useState<RecordingState>(readRecording);
  const [deleteFailed, setDeleteFailed] = useState(false);
  const mounted = useRef(true);
  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);

  const runProbe = useCallback(() => {
    setProbe('running');
    void CarCrumbDetection.probeCarAudio()
      .then((r) => r, () => 'failed' as const)
      .then((r) => {
        if (mounted.current) setProbe(r);
      });
  }, []);

  /** Runs a switch/delete call, then re-reads the state and the file list whatever happened. */
  const settle = useCallback(
    (call: Promise<void>, deletes: boolean) => {
      void call
        .then(() => false, () => deletes)
        .then((failed) => {
          if (!mounted.current) return;
          // Only calls that delete files may change the delete-failure note.
          if (deletes) setDeleteFailed(failed);
          setRecordingState(readRecording());
          onTracesChanged();
        });
    },
    [onTracesChanged],
  );

  const setRecording = useCallback(
    (enabled: boolean) => settle(CarCrumbDetection.setTraceRecording(enabled), !enabled),
    [settle],
  );
  const deleteTraces = useCallback(() => settle(CarCrumbDetection.deleteTraces(), true), [settle]);
  const refreshRecording = useCallback(() => setRecordingState(readRecording()), []);

  return { probe, recording, deleteFailed, runProbe, setRecording, deleteTraces, refreshRecording };
}
