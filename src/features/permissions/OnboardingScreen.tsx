import { PermissionScreen } from '../../design/components';
import { localized, t } from '../../i18n';
import type { OnboardingStep } from './flow';

type PermissionStep = Exclude<OnboardingStep, 'done'>;

/** Copy for each permission explanation. One button ("Devam") straight to the system dialog. */
export const permissionCopy: Record<PermissionStep, { title: string; explanation: string }> = localized(
  ['location', 'motion', 'always', 'notifications'] as const,
  (step) => ({ title: t(`permission.${step}.title`), explanation: t(`permission.${step}.explanation`) }),
);

const stepIcon = { location: 'location', motion: 'motion', always: 'car', notifications: 'notification' } as const;

export function OnboardingScreen({ step, onContinue }: { step: PermissionStep; onContinue: () => void }) {
  const copy = permissionCopy[step];
  return (
    <PermissionScreen
      title={copy.title}
      explanation={copy.explanation}
      iconName={stepIcon[step]}
      onContinue={onContinue}
    />
  );
}
