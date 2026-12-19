use crate::db::Db;
use crate::error::AppResult;
use crate::models::CharacterPublic;
use actix_web::{get, web, HttpRequest, HttpResponse};
use futures_util::TryStreamExt;
use mongodb::bson::doc;
use mongodb::options::FindOptions;

pub fn configure(cfg: &mut web::ServiceConfig) {
    cfg.service(get_catalog);
}

#[get("/catalog")]
async fn get_catalog(db: web::Data<Db>, req: HttpRequest) -> AppResult<HttpResponse> {
    // Anonymous endpoint: throttle per IP so it cannot be used as a free
    // Mongo-read amplifier.
    let ip = crate::auth::client_ip(&req);
    if !crate::auth::check_rate_limit(&ip, "catalog", 60, 60) {
        return Err(crate::error::AppError::RateLimited(
            "too many catalog requests".into(),
            None,
        ));
    }
    // Single-source catalogue: the starter character catalogue is product-
    // independent reference data (identical rows, seeded from one `starters`
    // vector), so BOTH products read the primary `characters` collection
    // instead of keeping an isolated copy that can never be edited from either
    // product. Only the primary copy is seeded any more.
    //
    // Why not a third shared database (MONGODB_DB_SHARED)? Both databases are
    // names on the single MONGODB_URI, behind the same connection pool, so
    // reading the primary adds no failure domain and needs no new deployment
    // knob; a third handle would also give the secondary slot a second thing
    // to fail on for what is a public, unauthenticated read. The same pattern
    // is already used for `audit_log`, which the primary DB serves for both
    // products (see delete_account).
    //
    // Isolation is unaffected: `Character` (src/models/catalog.rs) has no
    // user_id field and nothing but the seed writes to this collection — users'
    // own characters live in `user_characters`, which stays per-product.
    let coll = db.characters();
    let opts = FindOptions::builder()
        .sort(doc! { "sort_order": 1, "name": 1 })
        .limit(500)
        .build();
    let mut cursor = coll.find(doc! {}).with_options(opts).await?;
    let mut items = Vec::new();
    while let Some(c) = cursor.try_next().await? {
        items.push(CharacterPublic::from(&c));
    }
    // Public, slowly-changing data: allow short shared caching (the global
    // no-store default is for sensitive responses). Vary on every header that
    // can change the product being served.
    Ok(HttpResponse::Ok()
        .insert_header(("Cache-Control", "public, max-age=60"))
        .insert_header((
            "Vary",
            "X-Frontend-Id, X-Client-Product, Accept-Encoding",
        ))
        .json(items))
}
