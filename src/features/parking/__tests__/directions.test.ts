const mockStore: Record<string, unknown> = {};
jest.mock('react-native', () => ({
  Settings: { get: (k: string) => mockStore[k], set: (v: Record<string, unknown>) => Object.assign(mockStore, v) },
}));

import { getDirectionsApp, setDirectionsApp, walkingDirectionsUrl } from '../directions';

describe('walkingDirectionsUrl', () => {
  it('opens walking directions to the park in the chosen app', () => {
    expect(walkingDirectionsUrl(41.000123, -40.000456, 'apple')).toBe('maps://?daddr=41.000123,-40.000456&dirflg=w');
    expect(walkingDirectionsUrl(41.000123, -40.000456, 'google')).toBe(
      'https://www.google.com/maps/dir/?api=1&destination=41.000123%2C-40.000456&travelmode=walking',
    );
  });

  it('rounds to 6 decimals', () => {
    expect(walkingDirectionsUrl(41.1234567891, -39.9, 'apple')).toBe('maps://?daddr=41.123457,-39.900000&dirflg=w');
  });

  it.each(['apple', 'google'] as const)('%s: rejects invalid coordinates instead of opening a broken link', (app) => {
    expect(walkingDirectionsUrl(Number.NaN, 0, app)).toBeNull();
    expect(walkingDirectionsUrl(0, Number.POSITIVE_INFINITY, app)).toBeNull();
    expect(walkingDirectionsUrl(91, 0, app)).toBeNull();
    expect(walkingDirectionsUrl(0, -181, app)).toBeNull();
  });
});

describe('directions app setting', () => {
  it('is Apple Maps until the user picks Google Maps; unknown values fall back to Apple', () => {
    expect(getDirectionsApp()).toBe('apple');
    setDirectionsApp('google');
    expect(getDirectionsApp()).toBe('google');
    setDirectionsApp('apple');
    expect(getDirectionsApp()).toBe('apple');
    for (const k of Object.keys(mockStore)) mockStore[k] = 'other';
    expect(getDirectionsApp()).toBe('apple');
  });
});
