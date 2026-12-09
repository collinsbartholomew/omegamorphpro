/**
 * SMTP delivery for OTP and transactional mail.
 *
 * Port of `backend/src/services/mail.rs` (279 lines) onto `nodemailer` (the Rust
 * uses `lettre`). Deliverability contract preserved: multipart/alternative, the
 * List-Unsubscribe / List-Unsubscribe-Post / Precedence / X-Mailer / Feedback-ID
 * headers, STARTTLS on 587 (or `SMTP_STARTTLS`) else implicit TLS, and
 * production-without-SMTP failing closed.
 */

import nodemailer from 'nodemailer';
import type { Config } from '../lib/config.js';
import { isProductionConfig } from '../lib/config.js';
import { internal } from '../lib/errors.js';
import { validateEmail } from '../lib/crypto.js';
import { info, warn } from '../lib/logger.js';

const BRAND = 'LiveMorph';
const MAILER_ID = 'LiveMorph/1.8 (transactional)';

/** `unsubscribe_email` — cached once per process, sanitized. */
let unsubscribeCache: string | null = null;
function unsubscribeEmail(): string {
  if (unsubscribeCache === null) {
    const candidate = (process.env['SMTP_UNSUBSCRIBE_EMAIL'] ?? '').trim();
    if (validateEmail(candidate) === null) {
      unsubscribeCache = candidate;
    } else {
      if (candidate !== '') {
        warn('SMTP_UNSUBSCRIBE_EMAIL is not a valid address — using fallback');
      }
      unsubscribeCache = 'support@livemorph.com';
    }
  }
  return unsubscribeCache;
}

function otpHtml(code: string, ttlMinutes: number, unsub: string): string {
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1.0">
<meta name="color-scheme" content="dark">
<meta name="supported-color-schemes" content="dark">
<title>LiveMorph — Your sign-in code</title>
</head>
<body style="margin:0;padding:0;background:#000000;">
<div style="display:none;font-size:1px;line-height:1px;max-height:0;max-width:0;opacity:0;overflow:hidden;mso-hide:all;color:#000000;">
  Your LiveMorph sign-in code is ${code}. It expires in ${ttlMinutes} minute(s).
</div>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#000000;padding:40px 20px;">
<tr><td align="center">
  <table role="presentation" width="520" cellpadding="0" cellspacing="0" style="background:#0a0a0a;border:1px solid #262626;border-radius:4px;">
    <tr>
      <td style="padding:32px 32px 24px;border-bottom:1px solid #262626;">
        <table role="presentation" cellpadding="0" cellspacing="0"><tr>
          <td style="font-family:'SF Mono',ui-monospace,Consolas,monospace;font-size:20px;font-weight:600;letter-spacing:4px;color:#ffffff;">LIVEMORPH</td>
        </tr></table>
        <p style="margin:10px 0 0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:13px;line-height:1.5;color:#8a8a8a;">Sign-in verification</p>
      </td>
    </tr>
    <tr><td style="padding:32px;">
      <p style="margin:0 0 20px;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:15px;line-height:1.6;color:#d4d4d4;">Hello,</p>
      <p style="margin:0 0 24px;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:15px;line-height:1.6;color:#d4d4d4;">
        Use the code below to finish signing in to your LiveMorph account. Enter it on the sign-in screen you already have open.
      </p>
      <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:0 0 24px;background:#111111;border:1px solid #ffffff;border-radius:4px;">
        <tr><td align="center" style="padding:26px 16px;">
          <span style="font-family:'SF Mono',ui-monospace,Consolas,monospace;font-size:34px;font-weight:600;letter-spacing:10px;color:#ffffff;">${code}</span>
        </td></tr>
      </table>
      <p style="margin:0 0 20px;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:13px;line-height:1.6;color:#8a8a8a;">
        This code expires in <strong style="color:#ffffff;font-weight:500;">${ttlMinutes} minute(s)</strong> and can only be used once. If you did not request it, no action is needed — you can safely delete this email and your account stays untouched.
      </p>
      <p style="margin:0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:13px;line-height:1.6;color:#8a8a8a;">
        Never share this code with anyone, including anyone claiming to be LiveMorph support. LiveMorph will never ask you for it.
      </p>
    </td></tr>
    <tr><td style="padding:24px 32px;border-top:1px solid #262626;">
      <p style="margin:0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:12px;line-height:1.6;color:#737373;">
        LiveMorph — AI-powered live effects.<br>
        <a href="https://morph.omegarevelation.com" style="color:#ffffff;text-decoration:none;">morph.omegarevelation.com</a>
        <span style="color:#404040;">&nbsp;·&nbsp;</span>
        <a href="mailto:${unsub}?subject=unsubscribe" style="color:#8a8a8a;text-decoration:none;">Unsubscribe</a>
      </p>
      <p style="margin:12px 0 0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:11px;line-height:1.6;color:#525252;">
        You received this because a sign-in was requested for this address. This is an automated message; replies are not monitored.
      </p>
    </td></tr>
  </table>
</td></tr>
</table>
</body>
</html>`;
}

function passwordResetHtml(token: string, unsub: string): string {
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1.0">
<meta name="color-scheme" content="dark">
<meta name="supported-color-schemes" content="dark">
<title>LiveMorph — Password reset</title>
</head>
<body style="margin:0;padding:0;background:#000000;">
<div style="display:none;font-size:1px;line-height:1px;max-height:0;max-width:0;opacity:0;overflow:hidden;mso-hide:all;color:#000000;">
  Your LiveMorph password reset code is ${token}. It expires in 30 minutes.
</div>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#000000;padding:40px 20px;">
<tr><td align="center">
  <table role="presentation" width="520" cellpadding="0" cellspacing="0" style="background:#0a0a0a;border:1px solid #262626;border-radius:4px;">
    <tr>
      <td style="padding:32px 32px 24px;border-bottom:1px solid #262626;">
        <table role="presentation" cellpadding="0" cellspacing="0"><tr>
          <td style="font-family:'SF Mono',ui-monospace,Consolas,monospace;font-size:20px;font-weight:600;letter-spacing:4px;color:#ffffff;">LIVEMORPH</td>
        </tr></table>
        <p style="margin:10px 0 0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:13px;line-height:1.5;color:#8a8a8a;">Password reset</p>
      </td>
    </tr>
    <tr><td style="padding:32px;">
      <p style="margin:0 0 20px;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:15px;line-height:1.6;color:#d4d4d4;">Hello,</p>
      <p style="margin:0 0 24px;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:15px;line-height:1.6;color:#d4d4d4;">
        We received a request to reset the password for your LiveMorph account. Enter this code on the password-reset screen to choose a new password.
      </p>
      <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:0 0 24px;background:#111111;border:1px solid #ffffff;border-radius:4px;">
        <tr><td align="center" style="padding:26px 16px;">
          <span style="font-family:'SF Mono',ui-monospace,Consolas,monospace;font-size:30px;font-weight:600;letter-spacing:6px;color:#ffffff;">${token}</span>
        </td></tr>
      </table>
      <p style="margin:0 0 20px;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:13px;line-height:1.6;color:#8a8a8a;">
        This code expires in <strong style="color:#ffffff;font-weight:500;">30 minutes</strong> and can only be used once. If you did not request a reset, no action is needed — your current password keeps working and nothing about your account changes.
      </p>
      <p style="margin:0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:13px;line-height:1.6;color:#8a8a8a;">
        Never share this code with anyone, including anyone claiming to be LiveMorph support. LiveMorph will never ask you for it. If you did not make this request, treat it as a sign to review your account security.
      </p>
    </td></tr>
    <tr><td style="padding:24px 32px;border-top:1px solid #262626;">
      <p style="margin:0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:12px;line-height:1.6;color:#737373;">
        LiveMorph — AI-powered live effects.<br>
        <a href="https://morph.omegarevelation.com" style="color:#ffffff;text-decoration:none;">morph.omegarevelation.com</a>
        <span style="color:#404040;">&nbsp;·&nbsp;</span>
        <a href="mailto:${unsub}?subject=unsubscribe" style="color:#8a8a8a;text-decoration:none;">Unsubscribe</a>
      </p>
      <p style="margin:12px 0 0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:11px;line-height:1.6;color:#525252;">
        You received this because a password reset was requested for this address. This is an automated message; replies are not monitored.
      </p>
    </td></tr>
  </table>
</td></tr>
</table>
</body>
</html>`;
}


/** `send_html` — STARTTLS on 587 / when flagged, else implicit TLS. */
async function sendHtml(
  cfg: Config,
  host: string,
  toEmail: string,
  subject: string,
  plainBody: string,
  htmlBody: string,
): Promise<void> {
  const useStarttls = cfg.smtpStarttls || cfg.smtpPort === 587;
  const transport = nodemailer.createTransport({
    host,
    port: cfg.smtpPort,
    secure: !useStarttls,
    requireTLS: useStarttls,
    ...(cfg.smtpUsername !== null && cfg.smtpPassword !== null
      ? { auth: { user: cfg.smtpUsername, pass: cfg.smtpPassword } }
      : {}),
  });
  const unsub = unsubscribeEmail();
  try {
    await transport.sendMail({
      from: cfg.smtpFrom,
      to: toEmail,
      subject,
      text: plainBody,
      html: htmlBody,
      headers: {
        'List-Unsubscribe': `<mailto:${unsub}?subject=unsubscribe>`,
        'List-Unsubscribe-Post': 'List-Unsubscribe=One-Click',
        Precedence: 'bulk',
        'X-Mailer': MAILER_ID,
        'Feedback-ID': `otp:${BRAND}`,
      },
    });
    info(`Email sent to ${toEmail}`);
  } catch (error) {
    warn(`Email send failed: ${error instanceof Error ? error.message : String(error)}`);
    throw internal(`smtp send failed: ${error instanceof Error ? error.message : String(error)}`);
  }
}

export async function sendOtpEmail(cfg: Config, toEmail: string, code: string): Promise<void> {
  const host = cfg.smtpHost !== null && cfg.smtpHost !== '' ? cfg.smtpHost : null;
  if (host === null) {
    if (isProductionConfig(cfg)) {
      throw internal('SMTP_HOST is not configured');
    }
    info(`SMTP_HOST unset — OTP email skipped (dev mode) to ${toEmail}`);
    return;
  }
  const ttlMinutes = Math.max(Math.floor((cfg.otpTtlSecs + 59) / 60), 1);
  const unsub = unsubscribeEmail();
  const subject = `${BRAND} — Your sign-in code`;
  const plain =
    `Your ${BRAND} sign-in code is:\n\n${code}\n\nIt expires in ${ttlMinutes} minute(s).\n\n` +
    `If you did not request this, you can safely ignore this email.\n\n—\n${BRAND}\nhttps://livemorph.com\n` +
    `To unsubscribe, send an email to ${unsub}\n`;
  const html = otpHtml(code, ttlMinutes, unsub);
  await sendHtml(cfg, host, toEmail, subject, plain, html);
}

export async function sendPasswordResetEmail(cfg: Config, toEmail: string, token: string): Promise<void> {
  const host = cfg.smtpHost !== null && cfg.smtpHost !== '' ? cfg.smtpHost : null;
  if (host === null) {
    if (isProductionConfig(cfg)) {
      throw internal('SMTP_HOST is not configured');
    }
    info(`SMTP_HOST unset — password reset email skipped to ${toEmail}`);
    return;
  }
  const unsub = unsubscribeEmail();
  const subject = `${BRAND} — Password reset`;
  const plain =
    `Your ${BRAND} password reset code is:\n\n${token}\n\nIt expires in 30 minutes.\n\n` +
    `If you did not request this, you can safely ignore this email.\n\n—\n${BRAND}\nhttps://livemorph.com\n` +
    `To unsubscribe, send an email to ${unsub}\n`;
  const html = passwordResetHtml(token, unsub);
  await sendHtml(cfg, host, toEmail, subject, plain, html);
}
