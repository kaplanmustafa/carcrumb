import { useEffect, useState } from 'react';

import { useIsForeground } from '../../design/useForegroundValue';

const TICK_MS = 30_000;

/** The current time, refreshed while the app is in the foreground (no timer in the background). */
export function useNow(): number {
  const foreground = useIsForeground();
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    if (!foreground) return;
    setNow(Date.now());
    const timer = setInterval(() => setNow(Date.now()), TICK_MS);
    return () => clearInterval(timer);
  }, [foreground]);
  return now;
}
