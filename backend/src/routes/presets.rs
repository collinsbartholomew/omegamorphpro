//! Preset templates, saved user presets, preset folders and preset media.
//!
//! The decart HTML/Electron bundle needs these to drive the restyling workflow
//! (see backend-ts/docs/OMEGAMORPH_GAP_ANALYSIS.md). Everything lives under the
//! unified /api/v1 scope, product-scoped exactly like user_characters.rs:
//! LiveMorph and Secondary each have their own collection in their own database.
//!
//! Templates themselves are a static catalogue shipped with the app, not a DB
//! table, so the operator can add a new template by editing this file (or by
//! pointing the env override at a JSON file). Saved presets and folders are
//! per-user and stored in Mongo.

use crate::auth::middleware::require_user;
use crate::db::{new_id, Db};
use crate::error::{AppError, AppResult};
use crate::product::ProductId;
use actix_web::{delete, get, patch, post, web, HttpRequest, HttpResponse};
use chrono::Utc;
use mongodb::bson::doc;
use serde_json::{json, Value};
use std::sync::LazyLock;

/// Per-product collection selection, matching user_characters.rs.
fn coll(db: &Db, req: &HttpRequest, name: &str) -> mongodb::Collection<mongodb::bson::Document> {
    match ProductId::from_request(req) {
        ProductId::Secondary => db.db_secondary.collection(name),
        ProductId::LiveMorph => db.db.collection(name),
    }
}

/// The static preset-template catalogue. Each entry is a prompt plus a preview
/// image path (served from the app's assets) and a category.
static TEMPLATES: LazyLock<Vec<Value>> = LazyLock::new(|| {
    vec![
        json!({
            "id": "cyberpunk",
            "name": "Cyberpunk",
            "category": "Sci-Fi",
            "prompt": "Transform into a cyberpunk character with neon accents, chrome armor and a rain-soaked neon city background",
            "image": "/assets/presets/cyberpunk.webp",
            "sort_order": 1,
        }),
        json!({
            "id": "anime",
            "name": "Anime",
            "category": "Style",
            "prompt": "Convert to a hand-drawn anime character with large expressive eyes and soft cel shading",
            "image": "/assets/presets/anime.webp",
            "sort_order": 2,
        }),
        json!({
            "id": "noir",
            "name": "Film Noir",
            "category": "Style",
            "prompt": "Restyle as a 1940s film noir character in a trench coat with dramatic low-key lighting",
            "image": "/assets/presets/noir.webp",
            "sort_order": 3,
        }),
        json!({
            "id": "watercolor",
            "name": "Watercolor",
            "category": "Style",
            "prompt": "Render as a soft watercolor painting with visible brush strokes and paper texture",
            "image": "/assets/presets/watercolor.webp",
            "sort_order": 4,
        }),
        json!({
            "id": "vampire",
            "name": "Vampire",
            "category": "Horror",
            "prompt": "Become an elegant vampire noble in gothic attire with a pale complexion and a gothic castle backdrop",
            "image": "/assets/presets/vampire.webp",
            "sort_order": 5,
        }),
        json!({
            "id": "cyber-ronin",
            "name": "Cyber Ronin",
            "category": "Sci-Fi",
            "prompt": "Futuristic samurai with neon accents and chrome armor",
            "image": "/assets/presets/cyber-ronin.webp",
            "sort_order": 6,
        }),
        json!({
            "id": "crimson-knight",
            "name": "Crimson Knight",
            "category": "Fantasy",
            "prompt": "Armored knight in deep crimson plate, heroic stance",
            "image": "/assets/presets/crimson-knight.webp",
            "sort_order": 7,
        }),
        json!({
            "id": "forest-spirit",
            "name": "Forest Spirit",
            "category": "Fantasy",
            "prompt": "Ethereal guardian of the ancient woods, glowing runes",
            "image": "/assets/presets/forest-spirit.webp",
            "sort_order": 8,
        }),
    ]
});

/// `GET /api/v1/presets/templates` — the static restyling prompt catalogue.
#[get("/presets/templates")]
async fn templates(req: HttpRequest) -> AppResult<HttpResponse> {
    let product = ProductId::from_request(&req);
    Ok(HttpResponse::Ok().json(json!({
        "templates": *TEMPLATES,
        "product": product.as_str(),
    })))
}

/// `GET /api/v1/presets/media` — preview media for a template, keyed by template id.
#[get("/presets/media")]
async fn media(req: HttpRequest) -> AppResult<HttpResponse> {
    let product = ProductId::from_request(&req);
    let items: Vec<Value> = TEMPLATES
        .iter()
        .map(|t| {
            json!({
                "template_id": t["id"],
                "image": t["image"],
                "name": t["name"],
            })
        })
        .collect();
    Ok(HttpResponse::Ok().json(json!({
        "media": items,
        "product": product.as_str(),
    })))
}

/// `GET /api/v1/presets` — the caller's saved presets, newest first.
#[get("/presets")]
async fn list(db: web::Data<Db>, req: HttpRequest) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let product = ProductId::from_request(&req);
    let coll = coll(&db, &req, "presets");
    let docs = coll
        .find(doc! { "user_id": &auth.user_id })
        .await?
        .try_collect::<Vec<_>>()
        .await?;
    let mut items = docs;
    items.sort_by(|a, b| {
        let a = a.get_datetime("created_at").ok().map(|d| d.timestamp_millis());
        let b = b.get_datetime("created_at").ok().map(|d| d.timestamp_millis());
        b.cmp(&a)
    });
    Ok(HttpResponse::Ok().json(json!({
        "presets": items,
        "product": product.as_str(),
    })))
}

#[derive(serde::Deserialize)]
struct PresetBody {
    name: Option<String>,
    prompt: Option<String>,
    image_url: Option<String>,
    folder_id: Option<String>,
}

/// `POST /api/v1/presets` — create a saved preset for the caller.
#[post("/presets")]
async fn create(
    db: web::Data<Db>,
    req: HttpRequest,
    body: web::Json<PresetBody>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let product = ProductId::from_request(&req);
    let name: String = body
        .name
        .clone()
        .unwrap_or_default()
        .trim()
        .chars()
        .take(100)
        .collect();
    let prompt: String = body
        .prompt
        .clone()
        .unwrap_or_default()
        .trim()
        .chars()
        .take(4000)
        .collect();
    if name.is_empty() || prompt.is_empty() {
        return Err(AppError::BadRequest("name and prompt are required".into()));
    }
    let id = new_id();
    let document = doc! {
        "_id": &id,
        "user_id": &auth.user_id,
        "product": product.as_str(),
        "name": name,
        "prompt": prompt,
        "image_url": body.image_url.clone().unwrap_or_default().chars().take(2000).collect::<String>(),
        "folder_id": body.folder_id.clone().unwrap_or_default().chars().take(128).collect::<String>(),
        "versions": mongodb::bson::Array::new(),
        "created_at": mongodb::bson::DateTime::from_chrono(Utc::now()),
    };
    coll(&db, &req, "presets").insert_one(document).await?;
    Ok(HttpResponse::Created().json(json!({
        "id": id,
        "product": product.as_str(),
    })))
}

/// `POST /api/v1/presets/{id}/versions` — append a new prompt version to a preset.
#[post("/presets/{id}/versions")]
async fn add_version(
    db: web::Data<Db>,
    req: HttpRequest,
    body: web::Json<PresetBody>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let id: String = req.match_info().get("id").unwrap_or_default().chars().take(128).collect();
    let prompt: String = body
        .prompt
        .clone()
        .unwrap_or_default()
        .trim()
        .chars()
        .take(4000)
        .collect();
    if prompt.is_empty() {
        return Err(AppError::BadRequest("prompt is required".into()));
    }
    let coll = coll(&db, &req, "presets");
    let now = mongodb::bson::DateTime::from_chrono(Utc::now());
    let version = doc! {
        "prompt": prompt,
        "created_at": now,
        "published": false,
    };
    let res = coll
        .update_one(
            doc! { "_id": &id, "user_id": &auth.user_id },
            // Keep only the newest 50 versions per preset: an unbounded
            // $push would grow the preset document without limit.
            doc! { "$push": { "versions": { "$each": [version], "$slice": -50 } } },
        )
        .await?;
    if res.matched_count == 0 {
        return Err(AppError::NotFound("preset not found".into()));
    }
    Ok(HttpResponse::Ok().json(json!({ "ok": true })))
}

/// `POST /api/v1/presets/{id}/versions/{index}/publish` — publish one version.
#[post("/presets/{id}/versions/{index}/publish")]
async fn publish_version(db: web::Data<Db>, req: HttpRequest) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let id: String = req.match_info().get("id").unwrap_or_default().chars().take(128).collect();
    let index: usize = match req
        .match_info()
        .get("index")
        .unwrap_or_default()
        .parse()
    {
        Ok(i) => i,
        Err(_) => return Err(AppError::BadRequest("version index must be a number".into())),
    };
    if index >= 1000 {
        return Err(AppError::BadRequest("version index out of range".into()));
    }
    let coll = coll(&db, &req, "presets");
    let field = format!("versions.{}.published", index);
    let res = coll
        .update_one(
            doc! { "_id": &id, "user_id": &auth.user_id },
            doc! { "$set": { field: true } },
        )
        .await?;
    if res.matched_count == 0 {
        return Err(AppError::NotFound("preset not found".into()));
    }
    Ok(HttpResponse::Ok().json(json!({ "ok": true })))
}

/// `GET /api/v1/presets/folders` — the caller's preset folders.
#[get("/presets/folders")]
async fn folders(db: web::Data<Db>, req: HttpRequest) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let product = ProductId::from_request(&req);
    let coll = coll(&db, &req, "preset_folders");
    let items = coll
        .find(doc! { "user_id": &auth.user_id })
        .await?
        .try_collect::<Vec<_>>()
        .await?;
    Ok(HttpResponse::Ok().json(json!({
        "folders": items,
        "product": product.as_str(),
    })))
}

#[derive(serde::Deserialize)]
struct FolderBody {
    name: Option<String>,
}

/// `POST /api/v1/presets/folders` — create a preset folder.
#[post("/presets/folders")]
async fn create_folder(
    db: web::Data<Db>,
    req: HttpRequest,
    body: web::Json<FolderBody>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let product = ProductId::from_request(&req);
    let name: String = body.name.clone().unwrap_or_default().trim().chars().take(100).collect();
    if name.is_empty() {
        return Err(AppError::BadRequest("name is required".into()));
    }
    let id = new_id();
    let document = doc! {
        "_id": &id,
        "user_id": &auth.user_id,
        "product": product.as_str(),
        "name": name,
        "created_at": mongodb::bson::DateTime::from_chrono(Utc::now()),
    };
    coll(&db, &req, "preset_folders").insert_one(document).await?;
    Ok(HttpResponse::Created().json(json!({ "id": id })))
}

/// `PATCH /api/v1/presets/folders/{id}` — rename a folder.
#[patch("/presets/folders/{id}")]
async fn rename_folder(
    db: web::Data<Db>,
    req: HttpRequest,
    body: web::Json<FolderBody>,
) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let id: String = req.match_info().get("id").unwrap_or_default().chars().take(128).collect();
    let name: String = body.name.clone().unwrap_or_default().trim().chars().take(100).collect();
    if name.is_empty() {
        return Err(AppError::BadRequest("name is required".into()));
    }
    let res = coll(&db, &req, "preset_folders")
        .update_one(
            doc! { "_id": &id, "user_id": &auth.user_id },
            doc! { "$set": { "name": name } },
        )
        .await?;
    if res.matched_count == 0 {
        return Err(AppError::NotFound("folder not found".into()));
    }
    Ok(HttpResponse::Ok().json(json!({ "ok": true })))
}

/// `DELETE /api/v1/presets/folders/{id}` — delete a folder.
#[delete("/presets/folders/{id}")]
async fn delete_folder(db: web::Data<Db>, req: HttpRequest) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let id: String = req.match_info().get("id").unwrap_or_default().chars().take(128).collect();
    let res = coll(&db, &req, "preset_folders")
        .delete_one(doc! { "_id": &id, "user_id": &auth.user_id })
        .await?;
    if res.deleted_count == 0 {
        return Err(AppError::NotFound("folder not found".into()));
    }
    Ok(HttpResponse::Ok().json(json!({ "ok": true })))
}

/// `DELETE /api/v1/presets/{id}` — delete a preset and its versions.
#[delete("/presets/{id}")]
async fn delete_preset(db: web::Data<Db>, req: HttpRequest) -> AppResult<HttpResponse> {
    let auth = require_user(&req)?;
    let id: String = req.match_info().get("id").unwrap_or_default().chars().take(128).collect();
    let res = coll(&db, &req, "presets")
        .delete_one(doc! { "_id": &id, "user_id": &auth.user_id })
        .await?;
    if res.deleted_count == 0 {
        return Err(AppError::NotFound("preset not found".into()));
    }
    Ok(HttpResponse::Ok().json(json!({ "ok": true })))
}

pub fn configure(cfg: &mut web::ServiceConfig) {
    cfg.service(templates)
        .service(media)
        .service(list)
        .service(create)
        .service(add_version)
        .service(publish_version)
        .service(folders)
        .service(create_folder)
        .service(rename_folder)
        .service(delete_folder)
        .service(delete_preset);
}

use futures_util::TryStreamExt;