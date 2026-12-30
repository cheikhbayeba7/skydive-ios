#![allow(dead_code)]
extern crate self as idevice;
use std::sync::atomic::{AtomicUsize, Ordering::SeqCst};
static CONNECTIONS: AtomicUsize = AtomicUsize::new(0);
static REQUESTS: AtomicUsize = AtomicUsize::new(0);
mod tcp {
    pub mod handle {
        pub struct AdapterHandle;
    }
}
struct RsdHandshake;
fn require_prepared_service(_: &RsdHandshake, _: &str) -> Result<(), ()> {
    Ok(())
}
trait RsdService {
    fn rsd_service_name() -> String;
}
mod core_device {
    use super::*;
    pub struct AppServiceClient;
    pub struct ListedApp {
        pub name: String,
        pub is_hidden: bool,
        pub is_internal: bool,
        pub is_app_clip: bool,
        pub is_first_party: bool,
    }
    impl RsdService for AppServiceClient {
        fn rsd_service_name() -> String {
            "appservice".into()
        }
    }
    impl AppServiceClient {
        pub async fn list_apps(
            &mut self,
            _: bool,
            _: bool,
            _: bool,
            _: bool,
            _: bool,
        ) -> Result<Vec<ListedApp>, ()> {
            let app = |name: &str, is_hidden, is_first_party| ListedApp {
                name: name.into(),
                is_hidden,
                is_internal: false,
                is_app_clip: false,
                is_first_party,
            };
            Ok(vec![app("Notes", false, true), app("Secret", true, false), app("Spotify", false, false)])
        }
        pub async fn connect_rsd(
            _: &mut tcp::handle::AdapterHandle,
            _: &mut RsdHandshake,
        ) -> Result<Self, ()> {
            CONNECTIONS.fetch_add(1, SeqCst);
            Ok(Self)
        }
        pub async fn launch_application(
            &mut self,
            target: &str,
            args: &[&str],
            kill: bool,
            suspended: bool,
            _: Option<()>,
            _: Option<()>,
            _: Option<()>,
        ) -> Result<(), ()> {
            assert!(args.is_empty() && !kill && !suspended);
            REQUESTS.fetch_add(1, SeqCst);
            if target == "com.apple.Maps" {
                std::future::pending().await
            } else {
                Ok(())
            }
        }
    }
}
include!("quick-launch.rs");

#[tokio::test(start_paused = true)]
async fn connection_reuse_and_timeout() {
    use quick_launch::*;
    let worker = tokio::spawn(serve(tcp::handle::AdapterHandle, RsdHandshake));
    tokio::task::yield_now().await;
    for target in [1, 2, 3, 1] {
        let id = skydive_launch_begin(target);
        assert_ne!(id, 0);
        tokio::task::yield_now().await;
        if target == 3 {
            assert_eq!(CONNECTIONS.load(SeqCst), 1);
            tokio::time::advance(std::time::Duration::from_secs(3)).await;
            tokio::task::yield_now().await;
        }
        assert_eq!(
            skydive_launch_poll(id, true),
            if target == 3 { -4 } else { 1 }
        );
    }
    assert_eq!(REQUESTS.load(SeqCst), 4);
    assert_eq!(CONNECTIONS.load(SeqCst), 2);
    // The listing shares the connection and leaves out hidden apps.
    let id = skydive_apps_begin();
    let mut bytes = [0u8; 256];
    assert_eq!(unsafe { skydive_apps_take(id, bytes.as_mut_ptr(), bytes.len()) }, 0);
    for _ in 0..4 {
        tokio::task::yield_now().await;
    }
    let count = unsafe { skydive_apps_take(id, bytes.as_mut_ptr(), bytes.len()) };
    assert!(count > 0);
    let names = std::str::from_utf8(&bytes[..count as usize]).unwrap();
    assert!(names.contains("Notes") && names.contains("Spotify") && !names.contains("Secret"));
    assert_eq!(unsafe { skydive_apps_take(id, bytes.as_mut_ptr(), bytes.len()) }, -1);
    assert_eq!(CONNECTIONS.load(SeqCst), 2);
    worker.abort();
    let _ = worker.await;
    assert!(!skydive_launch_available());
}
