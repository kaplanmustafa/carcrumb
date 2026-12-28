/** Screen position of a touch (page coordinates: they stay correct while the view scrolls along). */
export type TouchPoint = { pageX: number; pageY: number };

/** Points a finger may wander during a tap (UIKit's own limit is about the same). */
const MAX_TAP_MOVEMENT = 10;

/** Whether a touch that began at `start` and ended at `end` was a tap, not a swipe. */
export const isTap = (start: TouchPoint | null, end: TouchPoint): boolean =>
  start !== null && Math.hypot(end.pageX - start.pageX, end.pageY - start.pageY) <= MAX_TAP_MOVEMENT;
