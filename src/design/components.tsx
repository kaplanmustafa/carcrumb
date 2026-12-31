/**
 * CarCrumb shared components, built on real SwiftUI views from `@expo/ui/swift-ui`.
 *
 * Screens compose these and never style SwiftUI views directly: all modifiers and
 * token lookups happen here. Every component except `Screen`/`PermissionScreen` is a
 * SwiftUI view, so it must live inside one of those (they provide the SwiftUI Host).
 */
import {
  Button,
  ConfirmationDialog,
  ContentUnavailableView,
  DatePicker,
  DisclosureGroup,
  Form,
  Host,
  Image,
  Label,
  LabeledContent,
  NavigationDestination,
  NavigationLink,
  NavigationStack,
  Picker,
  RNHostView,
  Section as SwiftSection,
  Slider,
  Text,
  TextField,
  Toggle,
  Toolbar,
  VStack,
  HStack,
  Spacer,
  ZStack,
  useNativeState,
} from '@expo/ui/swift-ui';
import {
  background,
  buttonBorderShape,
  buttonStyle,
  controlSize,
  font,
  accessibilityHidden,
  foregroundStyle,
  ignoreSafeArea,
  keyboardType,
  labelStyle,
  monospacedDigit,
  navigationBarTitleDisplayMode,
  navigationTitle,
  padding,
  pickerStyle,
  shapes,
  tag,
  tint,
  type ViewModifier,
} from '@expo/ui/swift-ui/modifiers';
import { useRef, useState, type ReactElement, type ReactNode } from 'react';
import { Pressable, StyleSheet, View } from 'react-native';

import { t } from '../i18n';
import { isTap, type TouchPoint } from './tap';
import { color, icon, radius, size, space, typography, type IconName, type StatusTone, type TypeRole } from './tokens';

type TextTone = keyof typeof color.text;

/** A button with an icon: in the navigation bar, in a map's corner or under a full-screen view. */
export type BarAction = { label: string; iconName: IconName; onPress: () => void };

/** A grouped form with a large navigation title: the body of a screen or a pushed page. */
function Page({
  title,
  action,
  smallTitle = false,
  children,
}: {
  title: string;
  action?: BarAction;
  smallTitle?: boolean;
  children: ReactNode;
}) {
  const form = (
    <Form modifiers={[navigationTitle(title), ...(smallTitle ? [navigationBarTitleDisplayMode('inline')] : []), tint(color.accent)]}>
      {children}
    </Form>
  );
  if (!action) return form;
  return (
    <Toolbar>
      {form}
      <Toolbar.Content>
        {/* The bar shows the icon only; the label is what VoiceOver reads. */}
        <Button label={action.label} systemImage={icon[action.iconName]} onPress={action.onPress} modifiers={[tint(color.accent)]} />
      </Toolbar.Content>
    </Toolbar>
  );
}

/**
 * Root of every screen: SwiftUI host, navigation bar with a large title, grouped form.
 * For drill-down, pass `destinations` (<Destination> elements) and a controlled `path`;
 * <NavRow value="…"> anywhere inside pushes the destination with that value.
 */
export function Screen({
  title,
  children,
  destinations,
  path,
  onPathChange,
  action,
}: {
  title: string;
  action?: BarAction;
  children: ReactNode;
  destinations?: ReactNode;
  path?: string[];
  onPathChange?: (path: string[]) => void;
}) {
  return (
    <Host style={styles.fill}>
      <NavigationStack path={path} onPathChange={onPathChange}>
        <Page title={title} action={action}>
          {children}
        </Page>
        {destinations}
      </NavigationStack>
    </Host>
  );
}

/** A page pushed onto a <Screen>'s navigation stack when a <NavRow> with the same value is tapped. */
export function Destination({
  value,
  title,
  smallTitle,
  children,
}: {
  value: string;
  title: string;
  /** Title in the bar only, like a <FullScreenDestination> (its loading state). */
  smallTitle?: boolean;
  children: ReactNode;
}) {
  return (
    <NavigationDestination value={value}>
      <Page title={title} smallTitle={smallTitle}>
        {children}
      </Page>
    </NavigationDestination>
  );
}

/**
 * A pushed page that is one React Native view (e.g. a map) filling the screen below the navigation
 * bar. Small title, so the content gets the room; Back closes it. `action`: a button below the view.
 */
export function FullScreenDestination({
  value,
  title,
  action,
  children,
}: {
  value: string;
  title: string;
  action?: BarAction;
  children: ReactElement | null;
}) {
  return (
    <NavigationDestination value={value}>
      <VStack
        modifiers={[
          // The button must stay above the home indicator; a view alone may run under it.
          ...(action ? [] : [ignoreSafeArea({ edges: 'bottom' })]),
          navigationTitle(title),
          navigationBarTitleDisplayMode('inline'),
          tint(color.accent),
        ]}>
        <RNHostView>
          <View style={styles.fill}>{children}</View>
        </RNHostView>
        {action ? (
          <VStack modifiers={[padding({ vertical: space.s })]}>
            <SecondaryButton {...action} />
          </VStack>
        ) : null}
      </VStack>
    </NavigationDestination>
  );
}

/** A row with a disclosure chevron that pushes the <Destination> with the same value. */
export function NavRow({ value, children }: { value: string; children: ReactNode }) {
  return <NavigationLink value={value}>{children}</NavigationLink>;
}

/** Icon + title row for navigation lists (e.g. "Yolculuk geçmişi"). Primary text colour, accent icon. */
export function NavLabel({ title, iconName }: { title: string; iconName: IconName }) {
  return (
    <Label
      title={title}
      icon={<Image systemName={icon[iconName]} modifiers={[foregroundStyle(color.accent)]} />}
      modifiers={[foregroundStyle(color.text.primary)]}
    />
  );
}

/**
 * Two-line list row: a title and a secondary detail line (e.g. a trip: "26 Kas 14:32" /
 * "23 dk · 12,4 km"). Optional trailing note in the secondary colour (e.g. "Belirsiz").
 */
export function DetailRow({ title, detail, note }: { title: string; detail: string; note?: string }) {
  return (
    <LabeledContent
      label={
        <VStack alignment="leading" spacing={space.xxs}>
          <Txt>{title}</Txt>
          <Txt role="caption" tone="secondary">
            {detail}
          </Txt>
        </VStack>
      }>
      {note ? (
        <Txt role="caption" tone="secondary">
          {note}
        </Txt>
      ) : null}
    </LabeledContent>
  );
}

/**
 * Embeds a React Native view (e.g. the map) in a form row at a token height. The row takes
 * its height from the hosted view (`matchContents.vertical`) and its width from the form.
 * `interactive={false}`: a picture. Touches fall through to the form, so swiping over it scrolls,
 * and VoiceOver skips it (say the same in a row next to it).
 * `onPress`: a picture that opens something when tapped; also hidden from VoiceOver, so offer the
 * same as `corner`.
 * `corner`: a round icon button in the top trailing corner, on top of the view.
 */
export function EmbeddedView({
  height,
  interactive = true,
  onPress,
  corner,
  children,
}: {
  height: keyof typeof size;
  interactive?: boolean;
  onPress?: () => void;
  corner?: BarAction;
  children: ReactElement | null;
}) {
  const pressedAt = useRef<TouchPoint | null>(null);
  const withCorner = (view: ReactElement) =>
    corner ? (
      <ZStack alignment="topTrailing">
        {view}
        <CornerButton {...corner} />
      </ZStack>
    ) : (
      view
    );
  if (onPress) {
    return withCorner(
      <RNHostView matchContents={{ vertical: true }}>
        {/* Scrolling the SwiftUI form does not cancel a React Native press: a moved finger is no tap. */}
        <Pressable
          onPressIn={(e) => {
            pressedAt.current = { pageX: e.nativeEvent.pageX, pageY: e.nativeEvent.pageY };
          }}
          onPress={(e) => {
            if (isTap(pressedAt.current, e.nativeEvent)) onPress();
          }}
          accessibilityElementsHidden
          style={[styles.embedded, { height: size[height] }]}>
          <View pointerEvents="none" style={styles.fill}>
            {children}
          </View>
        </Pressable>
      </RNHostView>,
    );
  }
  return withCorner(
    <RNHostView matchContents={{ vertical: true }}>
      <View
        pointerEvents={interactive ? 'auto' : 'none'}
        accessibilityElementsHidden={!interactive}
        style={[styles.embedded, { height: size[height] }]}>
        {children}
      </View>
    </RNHostView>,
  );
}

/** Icon-only button on a picture; the material behind it keeps the icon readable on any map. */
function CornerButton({ label, iconName, onPress }: BarAction) {
  return (
    <Button
      label={label}
      systemImage={icon[iconName]}
      onPress={onPress}
      modifiers={[
        labelStyle('iconOnly'),
        buttonStyle('bordered'),
        buttonBorderShape('circle'),
        controlSize('large'),
        tint(color.accent),
        background({ type: 'material', material: 'regular' }, shapes.circle()),
        padding({ all: space.s }),
      ]}
    />
  );
}

/**
 * Permission explanation screen (App Store 5.1.1(iv), CLAUDE.md): one explanation and
 * exactly one button, "Devam", that goes straight to the system prompt. There is no
 * second action and no way to pass one; declining happens in the system dialog.
 */
export function PermissionScreen({
  title,
  explanation,
  iconName,
  onContinue,
}: {
  title: string;
  explanation: string;
  iconName: IconName;
  onContinue: () => void;
}) {
  return (
    <Host style={styles.fill}>
      <ContentUnavailableView
        title={title}
        systemImage={icon[iconName]}
        description={explanation}
        actions={<PrimaryButton label={t('common.continue')} onPress={onContinue} />}
      />
    </Host>
  );
}

/**
 * A titled group of rows (inset grouped list section). `titleDetail`: a short value at the other
 * end of the title line (e.g. a day's total).
 */
export function Section({
  title,
  titleDetail,
  footer,
  children,
}: {
  title?: string;
  titleDetail?: string;
  footer?: string;
  children: ReactNode;
}) {
  return (
    <SwiftSection
      // SwiftUI's own title wins over a custom header, so only one of them is given.
      title={titleDetail ? undefined : title}
      header={
        title && titleDetail ? (
          <HStack>
            <Text>{title}</Text>
            <Spacer />
            <Text>{titleDetail}</Text>
          </HStack>
        ) : undefined
      }
      footer={
        footer ? (
          <Txt role="caption" tone="secondary">
            {footer}
          </Txt>
        ) : undefined
      }>
      {children}
    </SwiftSection>
  );
}

/** Text in one of the typography roles. Scales with Dynamic Type. */
export function Txt({ role = 'body', tone = 'primary', children }: { role?: TypeRole; tone?: TextTone; children: ReactNode }) {
  const t = typography[role];
  const modifiers: ViewModifier[] = [
    font({ textStyle: t.textStyle, weight: 'weight' in t ? t.weight : undefined }),
    foregroundStyle(color.text[tone]),
  ];
  if ('monospacedDigits' in t && t.monospacedDigits) modifiers.push(monospacedDigit());
  return <Text modifiers={modifiers}>{children}</Text>;
}

/**
 * Status icon + title. Only the icon is tinted with the status colour; the title stays in
 * the primary text colour so it keeps full contrast (system green/orange on white is
 * below 3:1). Colour is never the only signal: the title carries the meaning.
 */
export function StatusLabel({ title, iconName, tone }: { title: string; iconName: IconName; tone: StatusTone }) {
  return (
    <Label
      title={title}
      icon={
        // The icon is its own hosted view, so it does not inherit the Label's font:
        // give it the same text style or it stays small at large Dynamic Type sizes.
        <Image
          systemName={icon[iconName]}
          modifiers={[font({ textStyle: typography.heading.textStyle }), foregroundStyle(color.status[tone])]}
        />
      }
      modifiers={[font({ textStyle: typography.heading.textStyle }), foregroundStyle(color.text.primary)]}
    />
  );
}

/**
 * A moment shown relative to now ("12 dk", "2 sa") and kept current by SwiftUI as time
 * passes. Localised by the system in the app language iOS picked (CFBundleLocalizations).
 */
export function RelativeTime({ date, tone = 'secondary' }: { date: Date; tone?: TextTone }) {
  return (
    <Text
      date={date}
      dateStyle="relative"
      modifiers={[font({ textStyle: typography.body.textStyle }), foregroundStyle(color.text[tone]), monospacedDigit()]}
    />
  );
}

/** A label on the left, a relative time on the right ("Park edildi · 12 dk"). */
export function TimeRow({ label, date }: { label: string; date: Date }) {
  return (
    <LabeledContent label={label}>
      <RelativeTime date={date} />
    </LabeledContent>
  );
}

/**
 * Settings-style row whose value can be flagged: a flagged value gets a warning icon in the
 * pending colour, so the problem is visible without relying on colour alone.
 */
export function FlagRow({ label, value, warn = false }: { label: string; value: string; warn?: boolean }) {
  return (
    <LabeledContent label={label}>
      {warn ? (
        <Label
          title={value}
          icon={<Image systemName={icon.warning} modifiers={[foregroundStyle(color.status.pending)]} />}
          modifiers={[foregroundStyle(color.text.secondary)]}
        />
      ) : (
        <Txt tone="secondary">{value}</Txt>
      )}
    </LabeledContent>
  );
}

/** A label on the left, a value on the right (Settings-style row). */
export function InfoRow({ label, value }: { label: string; value: string }) {
  return (
    <LabeledContent label={label}>
      <Txt tone="secondary">{value}</Txt>
    </LabeledContent>
  );
}

/**
 * The one main action of a screen. The icon has its own colour: in a list row it would take the
 * accent tint and disappear on the accent-filled button.
 */
export function PrimaryButton({ label, iconName, onPress }: { label: string; iconName?: IconName; onPress: () => void }) {
  return (
    <Button
      label={iconName ? undefined : label}
      onPress={onPress}
      modifiers={[buttonStyle('borderedProminent'), controlSize('large'), tint(color.accent)]}>
      {iconName ? (
        <Label title={label} icon={<Image systemName={icon[iconName]} modifiers={[foregroundStyle(color.onAccent), accessibilityHidden(true)]} />} />
      ) : undefined}
    </Button>
  );
}

/**
 * A tappable form row that leaves the app (e.g. the privacy policy in Safari): text in the
 * accent colour with a trailing-style icon. Opens nothing by itself; the caller decides.
 */
export function LinkRow({ label, iconName = 'external', onPress }: { label: string; iconName?: IconName; onPress: () => void }) {
  return <Button label={label} systemImage={icon[iconName]} onPress={onPress} />;
}

/** A secondary action next to a primary one. Not for permission screens (see PermissionScreen). */
export function SecondaryButton({ label, iconName, onPress }: { label: string; iconName?: IconName; onPress: () => void }) {
  return (
    <Button
      label={label}
      systemImage={iconName ? icon[iconName] : undefined}
      onPress={onPress}
      modifiers={[buttonStyle('bordered'), controlSize('large'), tint(color.accent)]}
    />
  );
}

/** Integer slider row (e.g. choosing the split point along a route). */
export function RangeRow({
  value,
  min,
  max,
  onChange,
}: {
  value: number;
  min: number;
  max: number;
  onChange: (value: number) => void;
}) {
  return <Slider value={value} min={min} max={max} step={1} onValueChange={(v) => onChange(Math.round(v))} />;
}

/** Date + time picker row (e.g. manual trip start). Values are ms since 1970. */
export function DateTimeRow({
  label,
  value,
  min,
  max,
  onChange,
}: {
  label: string;
  value: number;
  min?: number;
  max?: number;
  onChange: (value: number) => void;
}) {
  return (
    <DatePicker
      title={label}
      selection={new Date(value)}
      range={{ start: min === undefined ? undefined : new Date(min), end: max === undefined ? undefined : new Date(max) }}
      displayedComponents={['date', 'hourAndMinute']}
      onDateChange={(d) => onChange(d.getTime())}
    />
  );
}

/** Decimal number entry row (e.g. distance in km); the text is parsed by the caller. */
export function NumberField({
  label,
  placeholder,
  onChange,
}: {
  label: string;
  placeholder?: string;
  onChange: (text: string) => void;
}) {
  return (
    <LabeledContent label={label}>
      <TextField placeholder={placeholder} onTextChange={onChange} modifiers={[keyboardType('decimal-pad')]} />
    </LabeledContent>
  );
}

/** Free text of one line that grows with its content; opens with the keyboard. */
export function NoteField({
  initial,
  placeholder,
  maxLength,
  onChange,
}: {
  /** Read once, when the field appears. */
  initial: string;
  placeholder: string;
  maxLength: number;
  onChange: (text: string) => void;
}) {
  const text = useNativeState(initial);
  return <TextField text={text} placeholder={placeholder} maxLength={maxLength} axis="vertical" autoFocus onTextChange={onChange} />;
}

/** An on/off setting row (SwiftUI Toggle). */
export function ToggleRow({ label, value, onChange }: { label: string; value: boolean; onChange: (value: boolean) => void }) {
  return <Toggle label={label} isOn={value} onIsOnChange={onChange} />;
}

/** One-of-many setting shown as a menu row (e.g. route retention: 3 ay / 12 ay / Süresiz). */
export function ChoiceRow<T extends string>({
  label,
  options,
  value,
  onChange,
}: {
  label: string;
  options: readonly { value: T; label: string }[];
  value: T;
  onChange: (value: T) => void;
}) {
  return (
    <Picker<string> label={label} selection={value} onSelectionChange={(v) => onChange(v as T)} modifiers={[pickerStyle('menu')]}>
      {options.map((o) => (
        <Text key={o.value} modifiers={[tag(o.value)]}>
          {o.label}
        </Text>
      ))}
    </Picker>
  );
}

/**
 * A destructive action that always asks first (system confirmation dialog with a red
 * confirm button and Cancel). Used for irreversible actions such as deleting history.
 */
export function DestructiveButton({
  label,
  confirmTitle,
  confirmMessage,
  confirmLabel,
  onConfirm,
}: {
  label: string;
  confirmTitle: string;
  confirmMessage: string;
  confirmLabel: string;
  onConfirm: () => void;
}) {
  const [presented, setPresented] = useState(false);
  return (
    <ConfirmationDialog title={confirmTitle} isPresented={presented} onIsPresentedChange={setPresented} titleVisibility="visible">
      <ConfirmationDialog.Trigger>
        <Button label={label} role="destructive" onPress={() => setPresented(true)} />
      </ConfirmationDialog.Trigger>
      <ConfirmationDialog.Actions>
        <Button
          label={confirmLabel}
          role="destructive"
          onPress={() => {
            setPresented(false);
            onConfirm();
          }}
        />
        <Button label={t('common.cancel')} role="cancel" onPress={() => setPresented(false)} />
      </ConfirmationDialog.Actions>
      <ConfirmationDialog.Message>
        <Text>{confirmMessage}</Text>
      </ConfirmationDialog.Message>
    </ConfirmationDialog>
  );
}

/** Rarely used rows folded behind one row ("Düzenle"); closed until the user opens it. */
export function Disclosure({ label, children }: { label: string; children: ReactNode }) {
  const [open, setOpen] = useState(false);
  return (
    <DisclosureGroup label={label} isExpanded={open} onIsExpandedChange={setOpen}>
      {children}
    </DisclosureGroup>
  );
}

/** Empty / unavailable content (no trips yet, location off, …). */
export function EmptyState({
  title,
  iconName,
  description,
  actions,
}: {
  title: string;
  iconName: IconName;
  description?: string;
  actions?: ReactNode;
}) {
  return <ContentUnavailableView title={title} systemImage={icon[iconName]} description={description} actions={actions} />;
}

const styles = StyleSheet.create({
  fill: { flex: 1 },
  // Hosted RN views keep the form row's corner shape.
  embedded: { borderRadius: radius.m, overflow: 'hidden' },
});
