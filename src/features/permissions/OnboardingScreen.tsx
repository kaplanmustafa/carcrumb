import { PermissionScreen } from '../../design/components';
import type { OnboardingStep } from './flow';

/** Copy for each permission explanation. One button ("Devam") straight to the system dialog. */
export const permissionCopy: Record<Exclude<OnboardingStep, 'done'>, { title: string; explanation: string }> = {
  location: {
    title: 'Konum izni',
    explanation:
      'Park ettiğin yeri ve yolculuklarını kaydetmek için CarCrumb\'ın konumuna erişmesi gerekir. Örneğin aracına dönerken nereye park ettiğini haritada görürsün. Konum verilerin yalnızca bu iPhone\'da saklanır; CarCrumb onları hiçbir sunucuya göndermez.',
  },
  motion: {
    title: 'Hareket izni',
    explanation:
      'Hareket ve Fitness verileriyle CarCrumb, sürdüğünü ve araçtan inip yürümeye başladığını ayırt eder; adım ve kat değişimiyle kapalı otoparkta da park ettiğini anlar. Bu veriler yalnızca bu iPhone\'da işlenir.',
  },
  always: {
    title: 'Arka planda kayıt',
    explanation:
      'Uygulamayı açmana gerek kalmadan yolculuklarının ve park yerinin kendiliğinden kaydedilmesi için CarCrumb\'ın konumuna her zaman erişmesi gerekir. GPS yalnızca sürüş sırasında açılır; geri kalan zamanda iOS\'un düşük enerjili konum bildirimleri kullanılır. Tercihini sonraki pencerede yapabilirsin.',
  },
  notifications: {
    title: 'Park bildirimi',
    explanation:
      'CarCrumb park yerini kaydettiğinde sana kısa bir bildirim gönderir. Kilit ekranında görünebileceği için bildirimde adres ya da konum yer almaz. Bildirimleri Ayarlar\'dan istediğin zaman kapatabilirsin.',
  },
};

const stepIcon = { location: 'location', motion: 'motion', always: 'car', notifications: 'notification' } as const;

export function OnboardingScreen({ step, onContinue }: { step: Exclude<OnboardingStep, 'done'>; onContinue: () => void }) {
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
