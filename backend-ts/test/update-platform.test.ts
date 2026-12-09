/** Update-endpoint platform selection tests (Rust `update_is_evaluated_against_the_client_version`). */

import { describe, expect, test } from 'bun:test';

import { substitutePlatform } from '../src/routes/app.js';

describe('platform_placeholder_is_substituted_per_os', () => {
  test('each supported family gets its own artifact URL', () => {
    const url = 'https://github.com/owner/repo/releases/download/v1.0.0/livemorph-{platform}.tar.gz';
    expect(substitutePlatform(url, 'linux')).toContain('/livemorph-linux.tar.gz');
    expect(substitutePlatform(url, 'windows')).toContain('/livemorph-windows.tar.gz');
    expect(substitutePlatform(url, 'osx')).toContain('/livemorph-macos.tar.gz');
    expect(substitutePlatform(url, 'mac')).toContain('/livemorph-macos.tar.gz');
  });

  test('an unknown OS leaves the literal template so artifact_ready is false', () => {
    const url = 'https://github.com/owner/repo/releases/download/v1.0.0/livemorph-{platform}.tar.gz';
    expect(substitutePlatform(url, 'freebsd')).toBe(url);
    expect(substitutePlatform(url, '')).toBe(url);
    expect(substitutePlatform(url, 'android')).toBe(url);
  });

  test('a non-templated URL is returned unchanged for every platform', () => {
    const plain = 'https://cdn.example.com/LiveMorph.tar.gz';
    for (const platform of ['linux', 'windows', 'macos', 'freebsd']) {
      expect(substitutePlatform(plain, platform)).toBe(plain);
    }
  });

  test('the digest placeholder is substituted independently of the URL', () => {
    const digest = 'abc123-{platform}-deadbeef';
    expect(substitutePlatform(digest, 'linux')).toBe('abc123-linux-deadbeef');
    expect(substitutePlatform(digest, 'win')).toBe('abc123-windows-deadbeef');
  });
});
