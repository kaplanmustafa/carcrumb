import { useEffect, useState } from 'react';
import { AppState } from 'react-native';

import CarCrumbDetection from '../../../modules/carcrumb-detection';
import type { DecisionLogState } from './DecisionLogPage';

/**
 * The decision log while its page is on screen (mount it only while pushed): read on mount, on
 * state changes and when the app returns to the foreground.
 */
export function useDecisionLog(): DecisionLogState {
  const [log, setLog] = useState<DecisionLogState>(null);
  useEffect(() => {
    let latest = 0;
    let mounted = true;
    const load = () => {
      const run = ++latest;
      void CarCrumbDetection.getDecisionLog()
        .catch(() => 'failed' as const)
        .then((next) => {
          if (mounted && run === latest) setLog(next);
        });
    };
    const sub = CarCrumbDetection.addListener('onStateChange', load);
    const appSub = AppState.addEventListener('change', (s) => {
      if (s === 'active') load();
    });
    load();
    return () => {
      mounted = false;
      sub.remove();
      appSub.remove();
    };
  }, []);
  return log;
}
