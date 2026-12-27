/**
 * Jest setup (package.json "jest.setupFiles"): tests assert the Turkish source copy, so every
 * test file starts in Turkish whatever the machine's language is. Tests for other languages
 * call setLocale themselves and switch back afterwards.
 */
import { setLocale } from '../i18n';

setLocale('tr', 'tr-TR');
