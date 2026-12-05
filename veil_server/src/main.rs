use std::{net::SocketAddr, sync::Arc, time::Duration};

use tracing::info;
use veil_server::{
    api::{AppState, build_router},
    auth::AuthService,
    config::ServerConfig,
    db::Database,
    room::Manager,
};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "veil_server=info,tower_http=info".into()),
        )
        .init();

    let config = Arc::new(ServerConfig::from_env());
    let db = Database::connect(&config.db_path).await?;

    let auth = AuthService::new(
        config.firebase_project_id.clone(),
        config.allow_mock_auth,
        config.admin_uids.clone(),
    );

    let manager = Manager::new(config.clone(), db, auth);
    let state = AppState::new(config.clone(), manager.clone());

    let app = build_router(state);
    let addr = SocketAddr::from(([0, 0, 0, 0], config.port));
    info!("Veil Rust Server v{} listening on {}", config.version, addr);

    let listener = tokio::net::TcpListener::bind(addr).await?;

    axum::serve(
        listener,
        app.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .with_graceful_shutdown(shutdown_signal(manager))
    .await?;

    Ok(())
}

async fn shutdown_signal(manager: Manager) {
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };

    #[cfg(unix)]
    let terminate = async {
        if let Ok(mut sig) =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        {
            sig.recv().await;
        }
    };

    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        _ = ctrl_c => {},
        _ = terminate => {},
    }

    info!("Shutdown signal received, notifying clients...");
    manager
        .broadcast_system_message("Server is restarting for maintenance. Please wait 10 seconds.")
        .await;
    tokio::time::sleep(Duration::from_secs(1)).await;
    manager.shutdown().await;
    info!("Veil Rust Server exited gracefully");
}
