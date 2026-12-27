import type { DetectionStateName } from '../../../modules/carcrumb-detection';
import type { IconName, StatusTone } from '../../design/tokens';
import { localized, t } from '../../i18n';

/** How each detection state is shown to the user. Copy comes from the dictionary (src/i18n). */
export type StatePresentation = {
  title: string;
  description: string;
  iconName: IconName;
  tone: StatusTone;
};

const STATES = ['IDLE', 'MAYBE_DRIVING', 'DRIVING', 'MAYBE_PARKED', 'PARKED'] as const satisfies readonly DetectionStateName[];

const visuals: Record<DetectionStateName, { iconName: IconName; tone: StatusTone }> = {
  IDLE: { iconName: 'idle', tone: 'idle' },
  MAYBE_DRIVING: { iconName: 'pending', tone: 'pending' },
  DRIVING: { iconName: 'driving', tone: 'driving' },
  MAYBE_PARKED: { iconName: 'walking', tone: 'pending' },
  PARKED: { iconName: 'parked', tone: 'parked' },
};

export const statePresentation: Record<DetectionStateName, StatePresentation> = localized(STATES, (s) => ({
  title: t(`state.${s}.title`),
  description: t(`state.${s}.description`),
  ...visuals[s],
}));
