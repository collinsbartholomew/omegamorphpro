/**
 * Operator-facing runtime values that live outside the validated `Config`
 * struct (update metadata, support contact, downloads, dashboard messages).
 *
 * Port of `backend/src/runtime_env.rs`.
 *
 * Every value is read ONCE per process instead of per request: process env is
 * immutable after boot, and per-request reads both scan the whole environ and
 * hide these keys from any single inventory. Boolean flags accept only
 * "1"/"true" (same semantics as the Rust original).
 */

import { PACKAGE_VERSION } from './config.js';

/** The ten keys snapshotted at first access. */
const CACHED_KEYS: readonly string[] = [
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
];

/** `flag()` — "1" or (case-insensitive) "true". */
function flag(raw: string): boolean {
  return raw === '1' || raw.toLowerCase() === 'true';
}

let snapshot: Map<string, string> | null = null;

/** Read the snapshot, building it on first access exactly like `LazyLock`. */
function cached(name: string): string {
  if (snapshot === null) {
    snapshot = new Map<string, string>();
    for (const key of CACHED_KEYS) {
      snapshot.set(key, process.env[key] ?? '');
    }
  }
  return snapshot.get(name) ?? '';
}

/** Test-only reset of the process-wide snapshot. */
export function resetRuntimeEnvForTests(): void {
  snapshot = null;
}

const DEFAULT_SUPPORT_EMAIL = 'support@platform.local';
const DEFAULT_DOWNLOAD_MIME = 'video/mp4';

export function supportEmail(): string {
  const value = cached('SUPPORT_EMAIL');
  return value === '' ? DEFAULT_SUPPORT_EMAIL : value;
}

export function appLatestVersion(): string {
  const value = cached('APP_LATEST_VERSION');
  return value === '' ? PACKAGE_VERSION : value;
}

export function appDownloadUrl(): string {
  return cached('APP_DOWNLOAD_URL');
}

export function appUpdateNotes(): string {
  return cached('APP_UPDATE_NOTES');
}

export function appUpdateSha256(): string {
  return cached('APP_UPDATE_SHA256');
}

export function appForceUpdate(): boolean {
  return flag(cached('APP_FORCE_UPDATE'));
}

export function appMaintenance(): boolean {
  return flag(cached('APP_MAINTENANCE'));
}

export function dashboardNotificationTitle(): string | null {
  const value = cached('DASHBOARD_NOTIFICATION_TITLE');
  return value === '' ? null : value;
}

export function dashboardNotificationMessage(): string | null {
  const value = cached('DASHBOARD_NOTIFICATION_MESSAGE');
  return value === '' ? null : value;
}

export interface DownloadItem {
  id: string;
  name: string;
  url: string;
  mime: string;
}

export function downloadItems(): readonly DownloadItem[] {
  const items: DownloadItem[] = [];
  const urls = cached('DOWNLOAD_URLS')
    .split(',')
    .filter((value) => value.trim() !== '')
    .map((value) => value.trim());
  for (const [index, url] of urls.entries()) {
    const position = index + 1;
    const name = process.env[`DOWNLOAD_NAME_${position}`] ?? `Tutorial ${position}`;
    const mime = process.env[`DOWNLOAD_TYPE_${position}`] ?? DEFAULT_DOWNLOAD_MIME;
    items.push({ id: `dl-${position}`, name, url, mime });
  }
  return items;
}