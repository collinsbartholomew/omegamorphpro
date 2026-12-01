//! Unified creator / payout routes – product aware, auth enforced.

use crate::auth::middleware::require_user;
use crate::db::{new_id, Db};
use crate::error::{AppError, AppResult};
use crate::product::ProductId;
use actix_web::{get, post, web, HttpRequest, HttpResponse};
use mongodb::bson::doc;
use serde::{Deserialize, Serialize};
use serde_json::json;

pub fn configure(cfg: &mut web::ServiceConfig) {
    cfg.service(payout_get)
        .service(payout_post);
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PayoutDetails {
    #[serde(rename = "_id")]
    pub id: String,
    pub user_id: String,
    pub account_name: String,
    pub bank_name: String,
    pub account_number: String,
    pub routing_number: Option<String>,
    pub country: Option<String>,
    pub product: String,
    pub updated_at: bson::DateTime,
}

#[get("/creator/payout-details")]
async fn payout_get(db: web::Data<Db>, req: HttpRequest) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let product = ProductId::from_request(&req);
    let coll = match product {
        ProductId::Secondary => {
            db.db_secondary
                .collection::<PayoutDetails>("creator_payouts")
        }
        ProductId::LiveMorph => {
            db.db.collection::<PayoutDetails>("creator_payouts")
        }
    };
    let details = coll
        .find_one(doc! { "user_id": &auth.user_id })
        .await?;
    Ok(HttpResponse::Ok().json(json!({
        "details": details,
        "product": product.as_str(),
    })))
}

#[derive(Deserialize)]
struct PayoutBody {
    #[serde(default)]
    account_name: Option<String>,
    #[serde(default)]
    bank_name: Option<String>,
    #[serde(default)]
    account_number: Option<String>,
    #[serde(default)]
    routing_number: Option<String>,
    #[serde(default)]
    country: Option<String>,
}

#[derive(Debug)]
struct ValidatedPayoutBody {
    account_name: String,
    bank_name: String,
    account_number: String,
    routing_number: Option<String>,
    country: Option<String>,
}

fn required_payout_field(value: Option<String>, name: &str, max: usize) -> AppResult<String> {
    let value = value
        .map(|value| value.trim().to_string())
        .filter(|value| !value.is_empty())
        .ok_or_else(|| AppError::BadRequest(format!("{name} required")))?;
    if value.chars().count() > max {
        return Err(AppError::BadRequest(format!(
            "{name} too long (max {max} chars)"
        )));
    }
    Ok(value)
}

fn optional_payout_field(
    value: Option<String>,
    name: &str,
    max: usize,
) -> AppResult<Option<String>> {
    let value = value
        .map(|value| value.trim().to_string())
        .filter(|value| !value.is_empty());
    if let Some(ref value) = value {
        if value.chars().count() > max {
            return Err(AppError::BadRequest(format!(
                "{name} too long (max {max} chars)"
            )));
        }
    }
    Ok(value)
}

impl PayoutBody {
    fn validate(self) -> AppResult<ValidatedPayoutBody> {
        let Self {
            account_name,
            bank_name,
            account_number,
            routing_number,
            country,
        } = self;
        Ok(ValidatedPayoutBody {
            account_name: required_payout_field(account_name, "account_name", 120)?,
            bank_name: required_payout_field(bank_name, "bank_name", 120)?,
            account_number: required_payout_field(account_number, "account_number", 34)?,
            routing_number: optional_payout_field(routing_number, "routing_number", 20)?,
            country: optional_payout_field(country, "country", 64)?,
        })
    }
}

impl ValidatedPayoutBody {
    fn set_doc(&self, product: ProductId, updated_at: bson::DateTime) -> mongodb::bson::Document {
        doc! {
            "account_name": &self.account_name,
            "bank_name": &self.bank_name,
            "account_number": &self.account_number,
            "routing_number": &self.routing_number,
            "country": &self.country,
            "product": product.as_str(),
            "updated_at": updated_at,
        }
    }
}

#[post("/creator/payout-details")]
async fn payout_post(
    db: web::Data<Db>,
    req: HttpRequest,
    body: web::Json<PayoutBody>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let product = ProductId::from_request(&req);

    // Validate and normalize once; the exact returned values are persisted.
    // Caps count chars rather than bytes so multibyte input is bounded without
    // rejecting otherwise valid values early.
    let body = body.into_inner().validate()?;

    let coll = match product {
        ProductId::Secondary => db.db_secondary.collection::<PayoutDetails>("creator_payouts"),
        ProductId::LiveMorph => db.db.collection::<PayoutDetails>("creator_payouts"),
    };

    // One atomic upsert keyed on user_id (unique index) — a concurrent
    // find-then-insert could create two rows for the same user.
    let set_doc = body.set_doc(
        product,
        bson::DateTime::from_chrono(chrono::Utc::now()),
    );
    let e = coll
        .find_one_and_update(
            doc! { "user_id": &auth.user_id },
            doc! {
                "$set": set_doc,
                "$setOnInsert": {
                    "_id": new_id(),
                    "user_id": &auth.user_id,
                },
            },
        )
        .with_options(
            mongodb::options::FindOneAndUpdateOptions::builder()
                .upsert(true)
                .return_document(mongodb::options::ReturnDocument::After)
                .build(),
        )
        .await?
        .ok_or_else(|| AppError::Internal("payout upsert failed".into()))?;
    Ok(HttpResponse::Ok().json(json!({ "ok": true, "details": e, "product": product.as_str() })))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn payout_body(routing_number: Option<String>, country: Option<String>) -> PayoutBody {
        PayoutBody {
            account_name: Some("  Ada Lovelace  ".into()),
            bank_name: Some("  Example Bank  ".into()),
            account_number: Some("  1234567890  ".into()),
            routing_number,
            country,
        }
    }

    #[test]
    fn route_regression_creator_persists_normalized_values_at_character_caps() {
        let routing_number = "r".repeat(20);
        let country = "é".repeat(64);
        let validated = payout_body(
            Some(format!("  {routing_number}  ")),
            Some(format!("  {country}  ")),
        )
        .validate()
        .expect("values at the normalized character caps are valid");
        let updated_at = bson::DateTime::from_millis(1_700_000_000_000);
        let persisted = validated.set_doc(ProductId::Secondary, updated_at);

        assert_eq!(persisted.get_str("account_name").unwrap(), "Ada Lovelace");
        assert_eq!(persisted.get_str("bank_name").unwrap(), "Example Bank");
        assert_eq!(persisted.get_str("account_number").unwrap(), "1234567890");
        assert_eq!(
            persisted.get_str("routing_number").unwrap(),
            routing_number
        );
        assert_eq!(persisted.get_str("country").unwrap(), country);
        assert_eq!(persisted.get_datetime("updated_at").unwrap(), &updated_at);
    }

    #[test]
    fn route_regression_creator_rejects_overcap_and_persists_blank_options_as_null() {
        let routing_error = payout_body(Some("r".repeat(21)), None)
            .validate()
            .expect_err("21 routing characters exceed the cap");
        assert!(matches!(
            routing_error,
            AppError::BadRequest(message) if message.contains("routing_number")
        ));

        let country_error = payout_body(None, Some("é".repeat(65)))
            .validate()
            .expect_err("65 country characters exceed the cap");
        assert!(matches!(
            country_error,
            AppError::BadRequest(message) if message.contains("country")
        ));

        let blanks = payout_body(Some(" \t ".into()), Some(" \n ".into()))
            .validate()
            .expect("blank optional values normalize to none");
        let persisted = blanks.set_doc(
            ProductId::LiveMorph,
            bson::DateTime::from_millis(1_700_000_000_000),
        );
        assert_eq!(persisted.get("routing_number"), Some(&bson::Bson::Null));
        assert_eq!(persisted.get("country"), Some(&bson::Bson::Null));
    }
}
