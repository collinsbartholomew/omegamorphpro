/**
 * Confirmed-defect regressions — port of `backend/tests/confirmed_defect_regressions.rs`.
 *
 * Two of the eight Rust cases exercise auth helpers owned here
 * (`account_tombstone_update`, `oauth_cleanup_links`) and two exercise the frozen
 * config resolver/validator. The remaining four depend on cross-slice production
 * helpers that are not yet exported in TypeScript, so they are documented by name
 * at the bottom and left for their owning implementers (impl-commerce/impl-payments):
 *
 *   - legacy_secondary_order_balance_uses_authoritative_lookup_location  (payments)
 *   - burn_request_hash_binds_amount_and_reason                          (credits)
 *   - exact_burn_retry_returns_original_response                        (credits)
 *   - changed_burn_retry_is_409_and_does_not_mutate_receipt             (credits)
 *
 * Every ported test keeps its Rust name verbatim for a 1:1 diff.
 */

import { describe, expect, test } from 'bun:test';

import type { DocumentRow } from '../src/lib/document.js';
import { resolveModel, validate, type Config } from '../src/lib/config.js';
import { testConfig } from './helpers/config.js';
import { accountTombstoneUpdate, oauthCleanupLinks } from '../src/routes/auth.js';

/** The Rust `test_config(default_model, allowlist)` fixture, per the source suite. */
function remediationConfig(defaultModel: string, allowlist: string | null): Config {
  return testConfig({ rustEnv: 'development', decartDefaultModel: defaultModel, decartAllowedModels: allowlist });
}

describe('confirmed defect regressions', () => {
  test('deletion_tombstone_clears_google_subject_and_preserves_revocation', () => {
    const tomb = accountTombstoneUpdate('deleted+user-1@invalid.local') as {
      $set: Record<string, unknown>;
      $unset: Record<string, unknown>;
    };
    expect('google_sub' in tomb.$unset).toBe(true);
    expect(tomb.$set['email']).toBe('deleted+user-1@invalid.local');
    expect(tomb.$set['is_active']).toBe(false);
    expect(tomb.$set['token_version']).toBe(999_999);
    expect(tomb.$set['active_sessions']).toBe(0);
    expect(tomb.$set['credit_balance']).toBe(0);
    expect(tomb.$set['bonus_balance']).toBe(0);
    expect('google_sub' in tomb.$set).toBe(false);
  });

  test('deletion_links_oauth_tickets_to_results_and_grants', () => {
    const tickets: DocumentRow[] = [
      { _id: 'ticket-b', verifier: 'verifier-2' },
      { _id: 'ticket-a', verifier: 'verifier-1' },
      // Duplicate linkage must not produce redundant cleanup values.
      { _id: 'ticket-a', verifier: 'verifier-1' },
    ];
    expect(oauthCleanupLinks(tickets)).toEqual({
      ticket_ids: ['ticket-a', 'ticket-b'],
      state_verifiers: ['verifier-1', 'verifier-2'],
    });
  });

  test('empty_default_model_is_rejected_in_every_allowlist_mode', () => {
    for (const allowlist of [null, '', 'lucy-2.1'] as (string | null)[]) {
      const cfg = remediationConfig(' \t ', allowlist);
      expect(resolveModel(cfg, null).ok).toBe(false);
      const error = validate(cfg);
      expect(error).not.toBeNull();
      if (error !== null) {
        expect(error).toContain('DECART_DEFAULT_MODEL');
      }
    }
  });

  test('default_model_validation_uses_session_resolution_in_every_mode', () => {
    for (const [allowlist, defaultModel, resolved] of [
      [null, 'lucy-2.1', 'lucy-2.1'],
      ['', 'lucy-2.6', 'lucy-2.6'],
      ['lucy-2.6', 'lucy-latest', 'lucy-2.6'],
      ['lucy-2.1,lucy-2.5', 'lucy-2.5', 'lucy-2.5'],
    ] as [string | null, string, string][]) {
      const cfg = remediationConfig(defaultModel, allowlist);
      const result = resolveModel(cfg, null);
      expect(result.ok).toBe(true);
      if (result.ok) {
        expect(result.value).toBe(resolved);
      }
      expect(validate(cfg)).toBeNull();
    }
    for (const [allowlist, defaultModel] of [
      [null, 'unknown-model'],
      ['', 'unknown-model'],
      ['lucy-2.6', 'lucy-2.1'],
    ] as [string | null, string][]) {
      const cfg = remediationConfig(defaultModel, allowlist);
      expect(resolveModel(cfg, null).ok).toBe(false);
      expect(validate(cfg)).not.toBeNull();
    }
  });
});
