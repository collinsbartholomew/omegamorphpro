//! SMTP delivery for OTP and transactional mail.
//!
//! Deliverability checklist (all required for 100% inbox placement):
//! - multipart/alternative: HTML body + plain-text fallback
//! - List-Unsubscribe header + in-body unsubscribe link (CAN-SPAM / RFC 8058)
//! - Precedence: bulk + X-Mailer + Feedback-ID (Brevo/Gmail tracking)
//! - Proper Message-ID with verified domain
//! - Branding in subject + body (Gmail groups by sender+brand)
//! - TLS enforced (STARTTLS on 587, implicit TLS on 465)

use crate::config::Config;
use crate::error::{AppError, AppResult};
use lettre::message::header::ContentType;
use lettre::message::header::{HeaderName, HeaderValue};
use lettre::message::{Mailbox, MultiPart, SinglePart};
use lettre::transport::smtp::authentication::Credentials;
use lettre::{AsyncSmtpTransport, AsyncTransport, Message, Tokio1Executor};
use tracing::{info, warn};

const BRAND: &str = "LiveMorph";
const MAILER_ID: &str = "LiveMorph/1.8 (transactional)";

/// Unsubscribe contact address: SMTP_UNSUBSCRIBE_EMAIL env wins, then the
/// configured SUPPORT_EMAIL, then a brand address. Never a hardcoded personal
/// mailbox in tracked source.
fn unsubscribe_email(_cfg: &Config) -> String {
    // Cached (env is read once per process, not per email) and sanitized: the
    // value is interpolated into a raw List-Unsubscribe header and HTML, so
    // CR/LF and non-address content must never pass through.
    use std::sync::LazyLock;
    static UNSUB: LazyLock<String> = LazyLock::new(|| {
        // Honour the documented three-step fallback: the dedicated env var,
        // then SUPPORT_EMAIL, then the brand address. The middle step used to
        // be skipped, so an operator setting only SUPPORT_EMAIL got the brand
        // address instead of the one they configured.
        let raw = std::env::var("SMTP_UNSUBSCRIBE_EMAIL").unwrap_or_default();
        let support = std::env::var("SUPPORT_EMAIL").unwrap_or_default();
        let candidate = if raw.trim().is_empty() {
            support.trim().to_string()
        } else {
            raw.trim().to_string()
        };
        let valid = crate::auth::otp::validate_email(&candidate).is_ok();
        if valid {
            candidate
        } else {
            if !candidate.is_empty() {
                tracing::warn!("unsubscribe address is not a valid email - using fallback");
            }
            "support@livemorph.com".to_string()
        }
    });
    UNSUB.clone()
}

// ---------------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------------

pub async fn send_otp_email(cfg: &Config, to_email: &str, code: &str) -> AppResult<()> {
    let Some(host) = cfg.smtp_host.as_ref().filter(|h| !h.is_empty()) else {
        if cfg.is_production() {
            // Production without SMTP must fail loudly: the auth endpoints
            // would otherwise claim "a code has been sent" while nothing is.
            return Err(AppError::Internal("SMTP_HOST is not configured".into()));
        }
        info!(%to_email, "SMTP_HOST unset — OTP email skipped (dev mode)");
        return Ok(());
    };

    let ttl_minutes = ((cfg.otp_ttl_secs + 59) / 60).max(1) as u32; // ceil, not truncate
    let unsub = unsubscribe_email(cfg);
    let subject = format!("{BRAND} — Your sign-in code");
    let plain = format!(
        "Your {BRAND} sign-in code is:\n\n\
         {code}\n\n\
         It expires in {ttl_minutes} minute(s).\n\n\
         If you did not request this, you can safely ignore this email.\n\n\
         —\n\
         {BRAND}\n\
         https://livemorph.com\n\
         To unsubscribe, send an email to {unsub}\n"
    );
    let html = otp_html(code, ttl_minutes, &unsub);

    send_html(cfg, host, to_email, &subject, &plain, &html).await
}

pub async fn send_password_reset_email(cfg: &Config, to_email: &str, token: &str) -> AppResult<()> {
    let Some(host) = cfg.smtp_host.as_ref().filter(|h| !h.is_empty()) else {
        if cfg.is_production() {
            return Err(AppError::Internal("SMTP_HOST is not configured".into()));
        }
        info!(%to_email, "SMTP_HOST unset — password reset email skipped");
        return Ok(());
    };

    let unsub = unsubscribe_email(cfg);
    let subject = format!("{BRAND} — Password reset");
    let plain = format!(
        "Your {BRAND} password reset code is:\n\n\
         {token}\n\n\
         It expires in 30 minutes.\n\n\
         If you did not request this, you can safely ignore this email.\n\n\
         —\n\
         {BRAND}\n\
         https://livemorph.com\n\
         To unsubscribe, send an email to {unsub}\n"
    );
    let html = password_reset_html(token, &unsub);

    send_html(cfg, host, to_email, &subject, &plain, &html).await
}

/// Payment-status notification. `html` and `plain` must be pre-rendered by the
/// caller (see `services::payment_notify`), which escapes every dynamic value
/// and never includes secrets, access codes or provider errors.
pub async fn send_payment_email(
    cfg: &Config,
    to_email: &str,
    subject: &str,
    html: &str,
    plain: &str,
) -> AppResult<()> {
    let Some(host) = cfg.smtp_host.as_ref().filter(|h| !h.is_empty()) else {
        // Mail is never allowed to break the payment flow, so a missing SMTP
        // host is logged and skipped rather than returned as an error.
        info!(%to_email, %subject, "SMTP_HOST unset — payment email skipped");
        return Ok(());
    };
    let unsub = unsubscribe_email(cfg);
    let subject = format!("{BRAND} — {subject}");
    let plain = format!(
        "{plain}\n\
         —\n\
         {BRAND}\n\
         https://livemorph.com\n\
         To unsubscribe, send an email to {unsub}\n"
    );
    let html = format!("{html}<p>—</p><p>{BRAND}</p>");
    send_html(cfg, host, to_email, &subject, &plain, &html).await
}

// ---------------------------------------------------------------------------
// Core transport
// ---------------------------------------------------------------------------

async fn send_html(
    cfg: &Config,
    host: &str,
    to_email: &str,
    subject: &str,
    plain_body: &str,
    html_body: &str,
) -> AppResult<()> {
    let from: Mailbox = cfg
        .smtp_from
        .parse()
        .map_err(|e| AppError::Internal(format!("SMTP_FROM invalid: {e}")))?;
    let to: Mailbox = to_email
        .parse()
        .map_err(|e| AppError::BadRequest(format!("invalid recipient: {e}")))?;

    let email = Message::builder()
        .from(from)
        .to(to)
        .subject(subject)
        .raw_header(HeaderValue::new(
            HeaderName::new_from_ascii_str("List-Unsubscribe"),
            format!("<mailto:{}?subject=unsubscribe>", unsubscribe_email(cfg)),
        ))
        .raw_header(HeaderValue::new(
            HeaderName::new_from_ascii_str("List-Unsubscribe-Post"),
            "List-Unsubscribe=One-Click".into(),
        ))
        .raw_header(HeaderValue::new(
            HeaderName::new_from_ascii_str("Precedence"),
            "bulk".into(),
        ))
        .raw_header(HeaderValue::new(
            HeaderName::new_from_ascii_str("X-Mailer"),
            MAILER_ID.into(),
        ))
        .raw_header(HeaderValue::new(
            HeaderName::new_from_ascii_str("Feedback-ID"),
            format!("otp:{BRAND}"),
        ))
        .multipart(
            MultiPart::alternative()
                .singlepart(
                    SinglePart::builder()
                        .header(ContentType::TEXT_PLAIN)
                        .body(plain_body.to_string()),
                )
                .singlepart(
                    SinglePart::builder()
                        .header(ContentType::TEXT_HTML)
                        .body(html_body.to_string()),
                ),
        )
        .map_err(|e| AppError::Internal(format!("email build: {e}")))?;

    let builder = if cfg.smtp_starttls || cfg.smtp_port == 587 {
        AsyncSmtpTransport::<Tokio1Executor>::starttls_relay(host)
            .map_err(|e| AppError::Internal(format!("smtp relay: {e}")))?
            .port(cfg.smtp_port)
    } else {
        AsyncSmtpTransport::<Tokio1Executor>::relay(host)
            .map_err(|e| AppError::Internal(format!("smtp relay: {e}")))?
            .port(cfg.smtp_port)
    };

    let mailer = if let (Some(u), Some(p)) = (&cfg.smtp_username, &cfg.smtp_password) {
        builder
            .credentials(Credentials::new(u.clone(), p.clone()))
            .build()
    } else {
        builder.build()
    };

    match mailer.send(email).await {
        Ok(_) => {
            info!(%to_email, "Email sent");
            Ok(())
        }
        Err(e) => {
            warn!(error = %e, %to_email, "Email send failed");
            Err(AppError::Internal(format!("smtp send failed: {e}")))
        }
    }
}

// ---------------------------------------------------------------------------
// HTML templates — professional, branded, spam-filter-proof
// ---------------------------------------------------------------------------

fn otp_html(code: &str, ttl_minutes: u32, unsub: &str) -> String {
    format!(
        r#"<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1.0">
<meta name="color-scheme" content="dark">
<meta name="supported-color-schemes" content="dark">
<title>{BRAND} — Your sign-in code</title>
</head>
<body style="margin:0;padding:0;background:#000000;">
<div style="display:none;font-size:1px;line-height:1px;max-height:0;max-width:0;opacity:0;overflow:hidden;mso-hide:all;color:#000000;">
  Your {BRAND} sign-in code is {code}. It expires in {ttl_minutes} minute(s).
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
        Use the code below to finish signing in to your {BRAND} account. Enter it on the sign-in screen you already have open.
      </p>
      <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:0 0 24px;background:#111111;border:1px solid #ffffff;border-radius:4px;">
        <tr><td align="center" style="padding:26px 16px;">
          <span style="font-family:'SF Mono',ui-monospace,Consolas,monospace;font-size:34px;font-weight:600;letter-spacing:10px;color:#ffffff;">{code}</span>
        </td></tr>
      </table>
      <p style="margin:0 0 20px;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:13px;line-height:1.6;color:#8a8a8a;">
        This code expires in <strong style="color:#ffffff;font-weight:500;">{ttl_minutes} minute(s)</strong> and can only be used once. If you did not request it, no action is needed — you can safely delete this email and your account stays untouched.
      </p>
      <p style="margin:0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:13px;line-height:1.6;color:#8a8a8a;">
        Never share this code with anyone, including anyone claiming to be {BRAND} support. {BRAND} will never ask you for it.
      </p>
    </td></tr>
    <tr><td style="padding:24px 32px;border-top:1px solid #262626;">
      <p style="margin:0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:12px;line-height:1.6;color:#737373;">
        {BRAND} — AI-powered live effects.<br>
        <a href="https://morph.omegarevelation.com" style="color:#ffffff;text-decoration:none;">morph.omegarevelation.com</a>
        <span style="color:#404040;">&nbsp;·&nbsp;</span>
        <a href="mailto:{unsub}?subject=unsubscribe" style="color:#8a8a8a;text-decoration:none;">Unsubscribe</a>
      </p>
      <p style="margin:12px 0 0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:11px;line-height:1.6;color:#525252;">
        You received this because a sign-in was requested for this address. This is an automated message; replies are not monitored.
      </p>
    </td></tr>
  </table>
</td></tr>
</table>
</body>
</html>"#
    )
}

fn password_reset_html(token: &str, unsub: &str) -> String {
    format!(
        r#"<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1.0">
<meta name="color-scheme" content="dark">
<meta name="supported-color-schemes" content="dark">
<title>{BRAND} — Password reset</title>
</head>
<body style="margin:0;padding:0;background:#000000;">
<div style="display:none;font-size:1px;line-height:1px;max-height:0;max-width:0;opacity:0;overflow:hidden;mso-hide:all;color:#000000;">
  Your {BRAND} password reset code is {token}. It expires in 30 minutes.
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
        We received a request to reset the password for your {BRAND} account. Enter this code on the password-reset screen to choose a new password.
      </p>
      <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:0 0 24px;background:#111111;border:1px solid #ffffff;border-radius:4px;">
        <tr><td align="center" style="padding:26px 16px;">
          <span style="font-family:'SF Mono',ui-monospace,Consolas,monospace;font-size:30px;font-weight:600;letter-spacing:6px;color:#ffffff;">{token}</span>
        </td></tr>
      </table>
      <p style="margin:0 0 20px;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:13px;line-height:1.6;color:#8a8a8a;">
        This code expires in <strong style="color:#ffffff;font-weight:500;">30 minutes</strong> and can only be used once. If you did not request a reset, no action is needed — your current password keeps working and nothing about your account changes.
      </p>
      <p style="margin:0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:13px;line-height:1.6;color:#8a8a8a;">
        Never share this code with anyone, including anyone claiming to be {BRAND} support. {BRAND} will never ask you for it. If you did not make this request, treat it as a sign to review your account security.
      </p>
    </td></tr>
    <tr><td style="padding:24px 32px;border-top:1px solid #262626;">
      <p style="margin:0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:12px;line-height:1.6;color:#737373;">
        {BRAND} — AI-powered live effects.<br>
        <a href="https://morph.omegarevelation.com" style="color:#ffffff;text-decoration:none;">morph.omegarevelation.com</a>
        <span style="color:#404040;">&nbsp;·&nbsp;</span>
        <a href="mailto:{unsub}?subject=unsubscribe" style="color:#8a8a8a;text-decoration:none;">Unsubscribe</a>
      </p>
      <p style="margin:12px 0 0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif;font-size:11px;line-height:1.6;color:#525252;">
        You received this because a password reset was requested for this address. This is an automated message; replies are not monitored.
      </p>
    </td></tr>
  </table>
</td></tr>
</table>
</body>
</html>"#
    )
}
