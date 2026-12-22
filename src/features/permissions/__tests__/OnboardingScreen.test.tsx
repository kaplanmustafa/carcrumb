/** OnboardingScreen copy (design components are stubs; see src/__testutils__/elementTree.ts). */
import { all, flatten } from '../../../__testutils__/elementTree';
import { icon } from '../../../design/tokens';
import { OnboardingScreen, permissionCopy } from '../OnboardingScreen';

jest.mock('../../../design/components', () => require('../../../__testutils__/elementTree').stubComponents(['PermissionScreen']));

const steps = ['location', 'motion', 'always', 'notifications'] as const;

describe('OnboardingScreen', () => {
  it.each(steps)('%s: one PermissionScreen with a known icon, the button goes straight to onContinue', (step) => {
    const onContinue = jest.fn();
    const screens = all(flatten(OnboardingScreen({ step, onContinue })), 'PermissionScreen');
    expect(screens).toHaveLength(1);
    const p = screens[0].props;
    expect(p.title).toBe(permissionCopy[step].title);
    expect(p.explanation).toBe(permissionCopy[step].explanation);
    expect(Object.keys(icon)).toContain(p.iconName);
    // One action only (CLAUDE.md: tek buton "Devam"); no skip / secondary handler.
    expect(Object.values(p).filter((v) => typeof v === 'function')).toEqual([onContinue]);
    (p.onContinue as () => void)();
    expect(onContinue).toHaveBeenCalledTimes(1);
  });
});

describe('notifications copy (DECISIONS "Park bildirimi")', () => {
  const { title, explanation } = permissionCopy.notifications;

  it('is about the park notification', () => {
    expect(title).toBe('Park bildirimi');
    expect(explanation).toMatch(/park yerini kaydettiğinde/);
  });

  it('says the notification carries no address or location (lock screen)', () => {
    expect(explanation).toMatch(/adres ya da konum yer almaz/);
    expect(explanation).toMatch(/Kilit ekranında/);
  });

  it('says it can be turned off later', () => {
    expect(explanation).toMatch(/Ayarlar'dan/);
  });

  it('uses the bell icon', () => {
    const p = all(flatten(OnboardingScreen({ step: 'notifications', onContinue: () => undefined })), 'PermissionScreen')[0].props;
    expect(p.iconName).toBe('notification');
    expect(icon.notification).toBe('bell.badge.fill');
  });
});
