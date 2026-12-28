/** SettingsPage logic (design components are stubs; see src/__testutils__/elementTree.ts). */
import type { CarDeviceRecord, NotificationAuthorization } from '../../../../modules/carcrumb-detection';
import { all, flatten, texts } from '../../../__testutils__/elementTree';
import { setLocale } from '../../../i18n';
import { PRIVACY_POLICY_URL, privacyPolicyUrl } from '../privacyPolicy';
import { retentionOptions, SettingsPage } from '../SettingsPage';

jest.mock('react-native', () => ({ Settings: { get: jest.fn(), set: jest.fn() } }));
jest.mock('../../../design/components', () =>
  require('../../../__testutils__/elementTree').stubComponents(['ChoiceRow', 'Destination', 'DestructiveButton', 'InfoRow', 'LinkRow', 'NavLabel', 'NavRow', 'Section', 'ToggleRow', 'Txt']),
);

function render(over: Partial<Parameters<typeof SettingsPage>[0]> = {}) {
  const props = {
    retention: 'twelveMonths' as const,
    onRetentionChange: jest.fn(),
    deleteStatus: 'idle' as const,
    onDeleteHistory: jest.fn(),
    carDevices: [] as CarDeviceRecord[] | null | 'failed',
    onRemoveCarDevice: jest.fn(),
    parkNotifications: true,
    notificationAuth: 'authorized' as NotificationAuthorization | null,
    onParkNotificationsChange: jest.fn(),
    onOpenPrivacyPolicy: jest.fn(),
    directionsApp: 'apple' as const,
    onDirectionsAppChange: jest.fn(),
    ...over,
  };
  const els = flatten(SettingsPage(props));
  return { props, els, sections: all(els, 'Section') };
}

describe('SettingsPage', () => {
  it('offers exactly 3 ay / 12 ay / Süresiz, 12 ay selected by default', () => {
    expect(retentionOptions().map((o) => o.label)).toEqual(['3 ay', '12 ay', 'Süresiz']);
    const choice = all(render().els, 'ChoiceRow')[0];
    expect(choice.props.value).toBe('twelveMonths');
  });

  it('passes the chosen retention up', () => {
    const { els, props } = render();
    (all(els, 'ChoiceRow')[0].props.onChange as (v: string) => void)('threeMonths');
    expect(props.onRetentionChange).toHaveBeenCalledWith('threeMonths');
  });

  it('map app: Apple Maps or Google Maps; Google shows who receives the spot', () => {
    const section = (r: ReturnType<typeof render>) => r.sections.find((s) => s.props.title === 'Yol tarifi')!;
    const privacy = (r: ReturnType<typeof render>) => r.sections.find((s) => s.props.title === 'Gizlilik')!.props.footer;
    const apple = render();
    const choice = all(flatten(section(apple).props.children), 'ChoiceRow')[0];
    expect(choice.props.options).toEqual([
      { value: 'apple', label: 'Apple Haritalar' },
      { value: 'google', label: 'Google Haritalar' },
    ]);
    (choice.props.onChange as (v: string) => void)('google');
    expect(apple.props.onDirectionsAppChange).toHaveBeenCalledWith('google');
    expect(section(apple).props.footer).toBeUndefined();
    expect(privacy(apple)).toContain('Apple Haritalar uygulamasına');
    const google = render({ directionsApp: 'google' });
    expect(section(google).props.footer).toContain('Google’a iletilir');
    expect(privacy(google)).toContain('Google Haritalar uygulamasına');
  });

  it('shows a loading text until the retention is read', () => {
    const { els } = render({ retention: null });
    expect(all(els, 'ChoiceRow').map((e) => e.props.label)).toEqual(['Harita uygulaması']); // no retention choice
    expect(texts(els)).toContain('Yükleniyor…');
  });

  it('deleting history always asks for confirmation and says it cannot be undone', () => {
    const { els, props } = render();
    const button = all(els, 'DestructiveButton')[0];
    expect(button.props.confirmMessage).toMatch(/geri alınamaz/);
    (button.props.onConfirm as () => void)();
    expect(props.onDeleteHistory).toHaveBeenCalledTimes(1);
  });

  it('reports the delete result in the section footer', () => {
    const footer = (s: ReturnType<typeof render>) => s.sections.find((x) => x.props.title === 'Veriler')!.props.footer;
    expect(footer(render({ deleteStatus: 'done' }))).toBe('Geçmiş silindi.');
    expect(footer(render({ deleteStatus: 'failed' }))).toMatch(/kilidi açıkken/);
  });

  it('hides the delete button while a deletion is running (no duplicate deletes)', () => {
    expect(all(render({ deleteStatus: 'deleting' }).els, 'DestructiveButton')).toHaveLength(0);
    expect(all(render({ deleteStatus: 'failed' }).els, 'DestructiveButton')).toHaveLength(1);
  });
});

describe('SettingsPage car devices (DECISIONS "Araç Bluetooth\'u")', () => {
  const TITLE = 'Araç cihazları';
  const devices: CarDeviceRecord[] = [
    { uid: 'uid-a', name: 'Adaptör A', decidedAt: 2, isCar: true },
    { uid: 'uid-b', name: 'Kulaklık B', decidedAt: 1, isCar: false },
  ];
  const inside = (r: ReturnType<typeof render>) => flatten(r.sections.find((s) => s.props.title === TITLE)!.props.children);

  it('comes first and shows a loading text while the list is read', () => {
    const r = render({ carDevices: null });
    expect(r.sections[0].props.title).toBe(TITLE);
    expect(texts(inside(r))).toEqual(['Yükleniyor…']);
    expect(all(inside(r), 'DestructiveButton')).toHaveLength(0);
  });

  it('empty list → explains when it will ask, no rows', () => {
    const els = inside(render({ carDevices: [] }));
    expect(texts(els)).toHaveLength(1);
    expect(String(texts(els)[0])).toMatch(/^Henüz yok/);
    expect(all(els, 'InfoRow')).toHaveLength(0);
  });

  it('one row and one "Kaldır" button per device, in the given order', () => {
    const els = inside(render({ carDevices: devices }));
    expect(all(els, 'InfoRow').map((e) => [e.props.label, e.props.value])).toEqual([
      ['Adaptör A', 'Aracım'],
      ['Kulaklık B', 'Araç değil'],
    ]);
    expect(all(els, 'DestructiveButton').map((e) => e.props.label)).toEqual(['Kaldır', 'Kaldır']);
    expect(texts(els)).toEqual([]);
  });

  it('remove asks for confirmation naming the device and passes its uid up', () => {
    const r = render({ carDevices: devices });
    const second = all(inside(r), 'DestructiveButton')[1];
    expect(second.props.confirmTitle).toContain('Kulaklık B');
    expect(second.props.confirmLabel).toBe('Kaldır');
    expect(second.props.confirmMessage).toBeTruthy();
    expect(r.props.onRemoveCarDevice).not.toHaveBeenCalled(); // only on confirm
    (second.props.onConfirm as () => void)();
    expect(r.props.onRemoveCarDevice).toHaveBeenCalledWith('uid-b');
    expect(r.props.onDeleteHistory).not.toHaveBeenCalled();
  });

  it('deleting history says car devices are kept; the delete button is the one in "Veriler"', () => {
    const r = render({ carDevices: devices });
    const del = all(r.els, 'DestructiveButton').find((b) => b.props.label === 'Geçmişi sil')!;
    expect(del.props.confirmMessage).toMatch(/Araç cihazların kalır/);
    (del.props.onConfirm as () => void)();
    expect(r.props.onDeleteHistory).toHaveBeenCalledTimes(1);
    expect(r.props.onRemoveCarDevice).not.toHaveBeenCalled();
  });
});

describe('SettingsPage park notifications (DECISIONS "Park bildirimi")', () => {
  const section = (r: ReturnType<typeof render>) => r.sections.find((s) => s.props.title === 'Bildirimler')!;
  const toggle = (r: ReturnType<typeof render>) => all(flatten(section(r).props.children), 'ToggleRow');

  it('one "Park bildirimi" switch showing the setting', () => {
    expect(toggle(render({ parkNotifications: true }))).toHaveLength(1);
    expect(toggle(render({ parkNotifications: true }))[0].props).toMatchObject({ label: 'Park bildirimi', value: true });
    expect(toggle(render({ parkNotifications: false }))[0].props.value).toBe(false);
  });

  it('never asked → switch shown off even if the setting is on, so turning it on asks', () => {
    expect(toggle(render({ parkNotifications: true, notificationAuth: 'notDetermined' }))[0].props.value).toBe(false);
    expect(toggle(render({ parkNotifications: true, notificationAuth: 'denied' }))[0].props.value).toBe(true);
  });

  it('passes the switch change up', () => {
    const r = render({ parkNotifications: true });
    (toggle(r)[0].props.onChange as (v: boolean) => void)(false);
    expect(r.props.onParkNotificationsChange).toHaveBeenCalledWith(false);
  });

  it('footer: says no address/location while allowed (also provisional / unreadable / loading)', () => {
    for (const notificationAuth of ['authorized', 'provisional', null] as const) {
      expect(section(render({ notificationAuth })).props.footer).toMatch(/adres ya da konum içermez/);
    }
  });

  it('footer: points to iOS Settings when denied', () => {
    const denied = section(render({ notificationAuth: 'denied' })).props.footer as string;
    expect(denied).toMatch(/Bildirim izni kapalı/);
    expect(denied).toMatch(/iPhone Ayarlar/);
  });

  it('footer: never asked → says the switch asks for the permission', () => {
    expect(section(render({ notificationAuth: 'notDetermined' })).props.footer).toBe(
      'Park bildirimi için bildirim izni gerekir. Anahtarı açtığında izin istenir.',
    );
  });

  it('the switch stays usable when denied (the setting is kept for later)', () => {
    expect(toggle(render({ notificationAuth: 'denied', parkNotifications: true }))[0].props.value).toBe(true);
  });

  it('comes after car devices and before privacy', () => {
    const titles = render().sections.map((s) => s.props.title);
    expect(titles.indexOf('Bildirimler')).toBeGreaterThan(titles.indexOf('Araç cihazları'));
    expect(titles.indexOf('Bildirimler')).toBeLessThan(titles.indexOf('Gizlilik'));
  });
});

describe('privacy policy link', () => {
  afterEach(() => setLocale('tr', 'tr-TR'));

  it('is a row in Gizlilik that only calls back on tap', () => {
    const { sections, props } = render();
    const privacy = sections.find((s) => s.props.title === 'Gizlilik');
    const link = all(flatten(privacy?.props.children), 'LinkRow');
    expect(link.map((l) => l.props.label)).toEqual(['Gizlilik politikası']);
    expect(props.onOpenPrivacyPolicy).not.toHaveBeenCalled();
    (link[0].props.onPress as () => void)();
    expect(props.onOpenPrivacyPolicy).toHaveBeenCalledTimes(1);
  });

  it('Teşhis is reached from Settings; none without a value', () => {
    expect(all(render({ diagnosticsValue: 'diagnostics' }).els, 'NavRow').map((e) => e.props.value)).toEqual(['diagnostics']);
    expect(all(render().els, 'NavRow')).toHaveLength(0);
  });

  it('says when the park goes to Apple Maps', () => {
    expect(all(render().els, 'Section').map((s) => String(s.props.footer)).join(' ')).toContain('Apple Haritalar');
  });

  it('opens the Turkish page in Turkish, the English section otherwise; no parameters', () => {
    expect(privacyPolicyUrl()).toBe('https://kaplanmustafa.github.io/carcrumb/privacy/');
    setLocale('de');
    expect(privacyPolicyUrl()).toBe(`${PRIVACY_POLICY_URL}#en`);
    expect(all(render().els, 'LinkRow')[0].props.label).toBe('Datenschutzerklärung');
    expect(privacyPolicyUrl()).not.toMatch(/\?/);
  });
});
