import { isTap } from '../tap';

describe('isTap', () => {
  const start = { pageX: 100, pageY: 500 };
  it('a finger that stays (almost) in place is a tap', () => {
    expect(isTap(start, start)).toBe(true);
    expect(isTap(start, { pageX: 106, pageY: 492 })).toBe(true);
  });
  it('scrolling in either direction, or an unknown start, is not', () => {
    expect(isTap(start, { pageX: 100, pageY: 380 })).toBe(false);
    expect(isTap(start, { pageX: 111, pageY: 500 })).toBe(false);
    expect(isTap(null, start)).toBe(false);
  });
});
