/** The main action button: visible label, icon in its own colour, press reaches the action. */
import { all, flatten } from '../../__testutils__/elementTree';

jest.mock('@expo/ui/swift-ui', () => ({
  ...require('../../__testutils__/elementTree').stubComponents([
    'Button', 'ConfirmationDialog', 'ContentUnavailableView', 'DatePicker', 'DisclosureGroup', 'Form', 'Host', 'Image',
    'Label', 'LabeledContent', 'NavigationDestination', 'NavigationLink', 'NavigationStack', 'Picker', 'RNHostView',
    'Section', 'Slider', 'Text', 'TextField', 'Toggle', 'Toolbar', 'VStack', 'HStack', 'Spacer', 'ZStack',
  ]),
  useNativeState: jest.fn(),
}));
jest.mock('@expo/ui/swift-ui/modifiers', () => new Proxy({ __esModule: true } as Record<string, unknown>, {
  get: (o, name: string) => (name in o ? o[name] : (...args: unknown[]) => ({ name, args })),
}));

import { PrimaryButton } from '../components';
import { color, icon } from '../tokens';

it('with an icon: visible label, icon in its own colour, press reaches the action', () => {
  const onPress = jest.fn();
  const els = flatten(PrimaryButton({ label: 'Kaydet', iconName: 'confirm', onPress }));
  const button = all(els, 'Button')[0].props;
  expect(button.label).toBeUndefined(); // with a label the native button ignores its children
  (button.onPress as () => void)();
  expect(onPress).toHaveBeenCalledTimes(1);
  const label = all(els, 'Label')[0].props;
  expect(label.title).toBe('Kaydet');
  const image = all(flatten(label.icon as never), 'Image')[0].props;
  expect(image.systemName).toBe(icon.confirm);
  expect(image.modifiers).toEqual([
    { name: 'foregroundStyle', args: [color.onAccent] },
    { name: 'accessibilityHidden', args: [true] }, // VoiceOver reads the label only
  ]);
  expect(color.onAccent).not.toEqual(color.accent);
});

it('without an icon: a plain text button', () => {
  const onPress = jest.fn();
  const els = flatten(PrimaryButton({ label: 'Devam', onPress }));
  expect(all(els, 'Button')[0].props).toMatchObject({ label: 'Devam', onPress });
  expect(all(els, 'Label')).toEqual([]);
});
