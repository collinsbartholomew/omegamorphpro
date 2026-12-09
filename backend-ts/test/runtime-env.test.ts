/**
 * Unit tests for the runtime environment snapshot, porting
 * `backend/src/runtime_env.rs` and the operator-facing defaults it documents.
 */

import { afterEach, describe, expect, test } from 'bun:test';

import {
  appDownloadUrl,
  appForceUpdate,
  appLatestVersion,
  appMaintenance,
  appUpdateNotes,
  appUpdateSha256,
  downloadItems,
  dashboardNotificationMessage,
  dashboardNotificationTitle,
  resetRuntimeEnvForTests,
  supportEmail,
  type DownloadItem,
} from '../src/lib/runtime-env.js';

const SNAPSHOT_KEYS = [
  'SUPPORT_EMAIL',
  'APP_LATEST_VERSION',
  'APP_DOWNLOAD_URL',
  'APP_UPDATE_NOTES',
  'APP_UPDATE_SHA256',
  'APP_FORCE_UPDATE',
  'APP_MAINTENANCE',
  'DASHBOARD_NOTIFICATION_TITLE',
  'DASHBOARD_NOTIFICATION_MESSAGE',
  'DOWNLOAD_URLS',
] as const;

/**
 * Run `body` with a clean environment snapshot.
 *
 * The keys under test are deleted first so an operator's real environment can
 * never make an assertion pass by accident, then the overrides are applied, then
 * the whole snapshot is restored afterwards.
 */
function runWithEnv(overrides: Record<string, string | undefined>, body: () => void): void {
  const saved = new Map<string, string | undefined>();
  for (const key of new Set<string>([...SNAPSHOT_KEYS, ...Object.keys(overrides)])) {
    saved.set(key, process.env[key]);
    Reflect.deleteProperty(process.env, key);
  }
  for (const [key, value] of Object.entries(overrides)) {
    if (value !== undefined) process.env[key] = value;
  }
  resetRuntimeEnvForTests();
  try {
    body();
  } finally {
    for (const [key, value] of saved) {
      if (value === undefined) Reflect.deleteProperty(process.env, key);
      else process.env[key] = value;
    }
    resetRuntimeEnvForTests();
  }
}

afterEach(() => {
  resetRuntimeEnvForTests();
});

describe('support contact', () => {
  test('unset falls back to platform.local', () => {
    runWithEnv({}, () => {
      expect(supportEmail()).toBe('support@platform.local');
    });
  });

  test('a set value is used verbatim', () => {
    runWithEnv({ SUPPORT_EMAIL: 'help@omega.dev' }, () => {
      expect(supportEmail()).toBe('help@omega.dev');
    });
  });
});

describe('update metadata', () => {
  test('every field defaults to empty', () => {
    runWithEnv({}, () => {
      expect(appDownloadUrl()).toBe('');
      expect(appUpdateNotes()).toBe('');
      expect(appUpdateSha256()).toBe('');
      expect(appForceUpdate()).toBe(false);
      expect(appMaintenance()).toBe(false);
      expect(dashboardNotificationTitle()).toBeNull();
      expect(dashboardNotificationMessage()).toBeNull();
    });
  });

  test('the version falls back to the package version', () => {
    runWithEnv({}, () => {
      expect(appLatestVersion()).toBe('1.0.0');
    });
  });

  test('a configured version wins', () => {
    runWithEnv({ APP_LATEST_VERSION: '9.9.9' }, () => {
      expect(appLatestVersion()).toBe('9.9.9');
    });
  });
});

describe('boolean flags', () => {
  test('only 1 and true (case-insensitive) are truthy', () => {
    runWithEnv({ APP_FORCE_UPDATE: '1', APP_MAINTENANCE: 'TRUE' }, () => {
      expect(appForceUpdate()).toBe(true);
      expect(appMaintenance()).toBe(true);
    });
    for (const raw of ['0', 'yes', 'on', 'TRUE ', '2', '']) {
      runWithEnv({ APP_FORCE_UPDATE: raw }, () => {
        expect(appForceUpdate()).toBe(false);
      });
    }
  });
});

describe('dashboard notification', () => {
  test('only a truly empty value is absent, whitespace is kept verbatim', () => {
    runWithEnv(
      { DASHBOARD_NOTIFICATION_TITLE: ' Heard ', DASHBOARD_NOTIFICATION_MESSAGE: '  ' },
      () => {
        // Rust uses `is_empty()`, not `trim().is_empty()`: a whitespace-only
        // value is a value, so it is returned as-is.
        expect(dashboardNotificationTitle()).toBe(' Heard ');
        expect(dashboardNotificationMessage()).toBe('  ');
      },
    );
  });
});

describe('download items', () => {
  test('empty is empty', () => {
    runWithEnv({}, () => {
      expect(downloadItems()).toEqual([]);
    });
    runWithEnv({ DOWNLOAD_URLS: ' , ,' }, () => {
      expect(downloadItems()).toEqual([]);
    });
  });

  test('ids, names, urls and mimes are derived', () => {
    runWithEnv(
      {
        DOWNLOAD_URLS: 'https://cdn.example/a.mp4, https://cdn.example/b.zip ',
        DOWNLOAD_NAME_1: 'Walkthrough',
        DOWNLOAD_TYPE_2: 'application/zip',
      },
      () => {
        expect(downloadItems()).toEqual<DownloadItem[]>([
          { id: 'dl-1', name: 'Walkthrough', url: 'https://cdn.example/a.mp4', mime: 'video/mp4' },
          { id: 'dl-2', name: 'Tutorial 2', url: 'https://cdn.example/b.zip', mime: 'application/zip' },
        ]);
      },
    );
  });

  test('numbering continues past the tenth entry without collision', () => {
    const urls = Array.from({ length: 11 }, (_unused, index) => `u${index}`).join(',');
    runWithEnv({ DOWNLOAD_URLS: urls }, () => {
      const items = downloadItems();
      expect(items).toHaveLength(11);
      expect(items[0]?.id).toBe('dl-1');
      expect(items[9]?.id).toBe('dl-10');
      expect(items[10]?.id).toBe('dl-11');
      expect(new Set(items.map((item) => item.id)).size).toBe(11);
    });
  });
});