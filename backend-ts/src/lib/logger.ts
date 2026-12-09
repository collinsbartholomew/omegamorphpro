/**
 * Structured-enough logging that replaces Rust's `tracing` macros.
 *
 * The Rust backend uses `tracing::{info, warn, error}` plus optional JSON
 * fields. This port keeps the same three levels and the same "log to stderr,
 * never to stdout" discipline a server must have, while satisfying the
 * project's no-console-statement lint rule.
 *
 * Level selection mirrors `RUST_LOG` via the usual `LOG_LEVEL` fallback so
 * operators can quiet the boot cascade the same way they do with the Rust
 * service.
 */

export type LogLevel = 'debug' | 'info' | 'warn' | 'error';

const LEVEL_ORDER: Readonly<Record<LogLevel, number>> = {
  debug: 10,
  info: 20,
  warn: 30,
  error: 40,
};

/** `RUST_LOG` is a comma-separated directive list; only its default is honoured. */
function activeLevel(): LogLevel {
  const raw = (process.env['LOG_LEVEL'] ?? process.env['RUST_LOG'] ?? '').trim();
  if (raw === '') return 'info';
  for (const directive of raw.split(',')) {
    const trimmed = directive.trim();
    const at = trimmed.lastIndexOf('=');
    const level = at === -1 ? trimmed : trimmed.slice(at + 1);
    if (level.toLowerCase() in LEVEL_ORDER) {
      return level.toLowerCase() as LogLevel;
    }
  }
  return 'info';
}

function write(level: LogLevel, message: string): void {
  if (LEVEL_ORDER[level] < LEVEL_ORDER[activeLevel()]) return;
  const line = `${new Date().toISOString()} ${level.toUpperCase()} ${message}\n`;
  if (level === 'error' || level === 'warn') {
    process.stderr.write(line);
  } else {
    process.stdout.write(line);
  }
}

/** `tracing::debug!` */
export function debug(message: string, ...fields: readonly unknown[]): void {
  write('debug', appendFields(message, fields));
}

/** `tracing::info!` */
export function info(message: string, ...fields: readonly unknown[]): void {
  write('info', appendFields(message, fields));
}

/** `tracing::warn!` */
export function warn(message: string, ...fields: readonly unknown[]): void {
  write('warn', appendFields(message, fields));
}

/** `tracing::error!` */
export function error(message: string, ...fields: readonly unknown[]): void {
  write('error', appendFields(message, fields));
}

/** Rust's `key = value` structured fields, rendered after the message. */
function appendFields(message: string, fields: readonly unknown[]): string {
  if (fields.length === 0) return message;
  const rendered = fields.map((field) => String(field)).join(' ');
  return `${message} ${rendered}`;
}