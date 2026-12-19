use actix_web::{web, App};
use livemorph_backend::{config::Config, routes};
use serde_json::Value;
use std::sync::Arc;

#[actix_web::test]
async fn product_and_platform_update_metadata_are_selected() {
    std::env::set_var("MONGODB_URI", "mongodb://127.0.0.1:27017");
    std::env::set_var(
        "JWT_SECRET",
        "update-metadata-test-secret-with-32-characters",
    );
    std::env::set_var("DECART_API_KEY", "update-metadata-test-key");
    std::env::set_var("APP_LATEST_VERSION", "2.0.0");
    std::env::set_var(
        "APP_DOWNLOAD_URL",
        "https://cdn.example/Generic-{platform}.zip",
    );
    std::env::set_var(
        "LIVEMORPH_DOWNLOAD_URL",
        "https://cdn.example/LiveMorph-{platform}.zip",
    );
    std::env::set_var(
        "SECONDARY_DOWNLOAD_URL",
        "https://cdn.example/OmegaMorph-{platform}.zip",
    );
    std::env::set_var("APP_UPDATE_SHA256", "");

    let cases = [
        (
            "livemorph",
            "linux",
            "LiveMorph",
            "LIVEMORPH_UPDATE_SHA256_LINUX",
            "01",
        ),
        (
            "livemorph",
            "windows",
            "LiveMorph",
            "LIVEMORPH_UPDATE_SHA256_WINDOWS",
            "02",
        ),
        (
            "livemorph",
            "macos",
            "LiveMorph",
            "LIVEMORPH_UPDATE_SHA256_MACOS",
            "03",
        ),
        (
            "secondary",
            "linux",
            "OmegaMorph",
            "SECONDARY_UPDATE_SHA256_LINUX",
            "04",
        ),
        (
            "secondary",
            "windows",
            "OmegaMorph",
            "SECONDARY_UPDATE_SHA256_WINDOWS",
            "05",
        ),
        (
            "secondary",
            "macos",
            "OmegaMorph",
            "SECONDARY_UPDATE_SHA256_MACOS",
            "06",
        ),
    ];
    for (_, _, _, key, digit) in &cases {
        std::env::set_var(key, digit.repeat(32));
    }

    let cfg = Arc::new(Config::from_env().expect("update test config"));
    let app = actix_web::test::init_service(
        App::new()
            .app_data(web::Data::new(cfg))
            .service(web::scope("/api/v1").configure(routes::app::configure)),
    )
    .await;

    for (product, platform, app_name, _, digest) in cases {
        let response = actix_web::test::call_service(
            &app,
            actix_web::test::TestRequest::post()
                .uri("/api/v1/update/check")
                .insert_header(("X-Frontend-Id", product))
                .set_json(serde_json::json!({ "platform": platform }))
                .to_request(),
        )
        .await;
        assert!(response.status().is_success());
        let body: Value = actix_web::test::read_body_json(response).await;
        assert_eq!(
            body["download_url"].as_str(),
            Some(format!("https://cdn.example/{app_name}-{platform}.zip").as_str())
        );
        assert_eq!(body["sha256"].as_str(), Some(digest.repeat(32).as_str()));
        assert_eq!(body["artifact_ready"], true);
        assert_eq!(body["update_available"], true);
    }
}
