import { useEffect, useState } from 'react';
import { AppState } from 'react-native';

/**
 * `value`, frozen while the app is in the background; null until the app has been in the
 * foreground once. Keeps a map mounted on the home screen from asking Apple for tiles around
 * a park that was just recorded in the background (DECISIONS "Sade ana ekran").
 * 'inactive' (app switcher, a system dialog) counts as foreground, so the map does not flicker.
 */
export function useForegroundValue<T>(value: T): T | null {
  const [foreground, setForeground] = useState(() => isForeground(AppState.currentState));
  const [shown, setShown] = useState<T | null>(() => (isForeground(AppState.currentState) ? value : null));

  useEffect(() => {
    const sub = AppState.addEventListener('change', (s) => setForeground(isForeground(s)));
    // The app may have come to the front between the first render and this subscription.
    setForeground(isForeground(AppState.currentState));
    return () => sub.remove();
  }, []);
  useEffect(() => {
    if (foreground) setShown(value);
  }, [foreground, value]);

  return shown;
}

const isForeground = (state: string | null | undefined) => state === 'active' || state === 'inactive';
