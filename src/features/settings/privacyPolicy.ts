import { locale } from '../../i18n';

/** Published privacy policy (site/privacy/, GitHub Pages). Turkish page, English section at #en. */
export const PRIVACY_POLICY_URL = 'https://kaplanmustafa.github.io/carcrumb/privacy/';

/** The policy in the app language: Turkish for tr, the English section for every other language. */
export function privacyPolicyUrl(): string {
  return locale === 'tr' ? PRIVACY_POLICY_URL : `${PRIVACY_POLICY_URL}#en`;
}
