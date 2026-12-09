/**
 * Rust `f64`/`i64` display formatting helpers.
 *
 * `Config::validate()` interpolates numbers into error strings, so the text must
 * match Rust's `Display` impl exactly:
 *   - finite values print without an exponent (`1e21` -> `1000000000000000000000`)
 *   - integral values drop the fractional part (`6.0` -> `6`)
 *   - non-finite values print `NaN`, `inf`, `-inf` (JavaScript prints `NaN`,
 *     `Infinity`, `-Infinity`)
 *   - `{v:.2}` prints exactly two decimals with round-half-to-even on ties
 */

/** Format a number the way Rust's `f64::fmt::Display` does. */
export function fmtF64(value: number): string {
  if (Number.isNaN(value)) return 'NaN';
  if (value === Infinity) return 'inf';
  if (value === -Infinity) return '-inf';
  if (Object.is(value, -0)) return '-0';
  if (Number.isInteger(value) && Math.abs(value) < 1e21) {
    return value.toFixed(0);
  }
  const asString = String(value);
  const exponentAt = asString.indexOf('e');
  if (exponentAt < 0) return asString;
  const mantissa = asString.slice(0, exponentAt);
  const exponent = Number(asString.slice(exponentAt + 1));
  const negative = mantissa.startsWith('-');
  const digits = (negative ? mantissa.slice(1) : mantissa).replace('.', '');
  const pointAt = (negative ? mantissa.slice(1) : mantissa).indexOf('.');
  const fractionLength = pointAt < 0 ? 0 : digits.length - pointAt;
  const shifted = exponent - fractionLength;
  let plain: string;
  if (shifted >= 0) {
    plain = digits + '0'.repeat(shifted);
  } else {
    const splitAt = digits.length + shifted;
    plain =
      splitAt > 0 ? `${digits.slice(0, splitAt)}.${digits.slice(splitAt)}` : `0.${'0'.repeat(-splitAt)}${digits}`;
  }
  return negative ? `-${plain}` : plain;
}

/** Format a number the way Rust's `{value:.precision}` does. */
export function fmtF64Fixed(value: number, precision: number): string {
  if (Number.isNaN(value)) return 'NaN';
  if (value === Infinity) return 'inf';
  if (value === -Infinity) return '-inf';
  return value.toFixed(precision);
}

/**
 * `serde_json`'s `f64` rendering, which is NOT `Display`.
 *
 * Rust's `Display` for `f64` drops the fraction (`6.0` → `6`), but
 * `serde_json` serialises through ryu, which **always** keeps a decimal point:
 * the live oracle returns `{"credits_per_second":2.0}` where
 * `JSON.stringify({ credits_per_second: 2 })` returns `{"credits_per_second":2}`.
 *
 * The difference is presentational: both parse to the same number. It is not
 * fixable globally, because the same object mixes Rust `f64` fields
 * (`amount_usd` → `2.0`) with `u32`/`i64` fields (`amount_subunit` → `750000`),
 * and a JS `number` does not carry that distinction. A handler that returns a
 * known `f64` field uses this to get byte parity for that field.
 */
export function serdeJsonF64(value: number): string {
  if (Number.isNaN(value) || !Number.isFinite(value)) {
    // serde_json refuses to serialise a non-finite f64; a Rust handler would
    // have failed the request rather than emit a bare number.
    return '0.0';
  }
  if (Object.is(value, -0)) return '-0.0';
  if (Number.isInteger(value) && Math.abs(value) < 1e21) {
    return `${value.toFixed(0)}.0`;
  }
  // ryu drops the exponent's `+`, where JS keeps it: `1e+21` → `1e21`.
  const asString = String(value);
  return asString.includes('e+') ? asString.replace('e+', 'e') : asString;
}


/** Format an integer with no grouping, the way Rust prints `usize`/`u32`/`i64`. */
export function fmtInt(value: number): string {
  return Math.trunc(value).toFixed(0);
}

/**
 * Rust's `char` `Debug` formatting for a single character: single-quoted with
 * `\`-escapes for the ambiguous ones. `valid_db_name()` interpolates `{c:?}`.
 */
/**
 * A body value that serialises with Rust's `serde_json` float rendering.
 *
 * A plain JS `number` cannot express "this field is an `f64`", because the same
 * body mixes `f64` (`amount_usd` → `2.0`) with `u32`/`i64` (`amount_subunit` →
 * `750000`) and `JSON.stringify` cannot tell them apart. A handler that needs
 * byte parity for a known `f64` field wraps it:
 *
 *     jsonOk({ credits_per_second: jsonFloat(cfg.creditsPerSecond) })
 *
 * → `{"credits_per_second":6.0}`, unquoted. Unwrapped numbers stay numbers, so
 * there is no regression for integer fields.
 */
export class JsonFloat {
  readonly rendered: string;

  constructor(value: number) {
    this.rendered = serdeJsonF64(value);
  }
}

/** Wrap a known Rust `f64` for a response body. */
export function jsonFloat(value: number): JsonFloat {
  return new JsonFloat(value);
}

export function fmtCharDebug(char: string): string {
  switch (char) {
    case '\\':
      return "'\\\\'";
    case "'":
      return "'\\''";
    case '\n':
      return "'\\n'";
    case '\r':
      return "'\\r'";
    case '\t':
      return "'\\t'";
    case '\0':
      return "'\\0'";
    default:
      return `'${char}'`;
  }
}
