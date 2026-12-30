// Only the active paired screenshot session may consume a launch request.
// No caller-supplied bundle IDs, arguments, environment, or process controls.
mod quick_launch {
    use std::sync::Mutex;
    use std::time::{Duration, Instant};

    use tokio::sync::Notify;
    static WAKE: Notify = Notify::const_new();

    struct Request {
        picked: Option<Instant>,
        finished: Option<Instant>,
        id: u64,
        bundle: &'static str,
        created: Instant,
        status: i32,
    }
    static SLOT: Mutex<(bool, u64, Option<Request>)> = Mutex::new((false, 0, None));

    pub(super) struct Owner;
    impl Owner {
        pub(super) fn register() -> Option<Self> {
            let mut slot = SLOT.lock().ok()?;
            if slot.0 { return None; }
            slot.0 = true;
            Some(Self)
        }

        pub(super) fn next(&self) -> Option<(u64, &'static str)> {
            let mut slot = SLOT.lock().ok()?;
            let r = slot.2.as_mut()?;
            if r.status != 0 { return None; }
            if r.created.elapsed() > Duration::from_millis(1200) {
                r.status = -1;
                return None;
            }
            r.picked = Some(Instant::now());
            r.status = 2;
            Some((r.id, r.bundle))
        }
    }
    impl Drop for Owner {
        fn drop(&mut self) {
            if let Ok(mut slot) = SLOT.lock() {
                slot.0 = false;
                slot.2 = None;
            }
            if let Ok(mut apps) = APPS.lock() { apps.1 = None; }
        }
    }

    /// Start a fixed launch, returning zero when no session can accept it.
    #[unsafe(no_mangle)]
    pub extern "C" fn skydive_launch_begin(target: u32) -> u64 {
        let bundle = match target {
            1 => "com.apple.mobiletimer",
            2 => "com.spotify.client",
            3 => "com.apple.Maps",
            _ => return 0,
        };
        let Ok(mut slot) = SLOT.lock() else { return 0 };
        if !slot.0 || slot.2.is_some() { return 0; }
        slot.1 = slot.1.wrapping_add(1).max(1);
        slot.2 = Some(Request { id: slot.1, bundle, created: Instant::now(), status: 0, picked: None, finished: None });
        WAKE.notify_one();
        slot.1
    }

    /// Zero pending, one accepted, negative unavailable/connection/rejection/timeout.
    #[unsafe(no_mangle)]
    pub extern "C" fn skydive_launch_poll(id: u64, clear: bool) -> i32 {
        let Ok(mut slot) = SLOT.lock() else { return -1 };
        let Some(r) = slot.2.as_ref().filter(|r| r.id == id) else { return -1 };
        let status = r.status;
        if clear { slot.2 = None; }
        if status == 2 { 0 } else { status }
    }

    pub(super) fn finish(id: u64, status: i32) {
        if let Ok(mut slot) = SLOT.lock() {
            if let Some(r) = slot.2.as_mut().filter(|r| r.id == id) {
                r.finished = Some(Instant::now());
                r.status = status;
            }
        }
    }

    /// Only advertise the app service when this phone exposes it.
    #[unsafe(no_mangle)]
    pub extern "C" fn skydive_launch_available() -> bool {
        SLOT.lock().is_ok_and(|slot| slot.0)
    }

    /// Monotonic queue or service time. No app identifiers are recorded.
    #[unsafe(no_mangle)]
    pub extern "C" fn skydive_launch_ms(id: u64, service: bool) -> i32 {
        let Ok(slot) = SLOT.lock() else { return -1 };
        let Some(r) = slot.2.as_ref().filter(|r| r.id == id) else { return -1 };
        let Some(picked) = r.picked else { return -1 };
        let elapsed = if service {
            r.finished.unwrap_or_else(Instant::now).duration_since(picked)
        } else { picked.duration_since(r.created) };
        elapsed.as_millis().min(i32::MAX as u128) as i32
    }

    // One listing at a time. Only display names leave this module: no bundle
    // identifiers, versions, paths or icons.
    struct Listing { id: u64, status: i32, created: Instant, names: String }
    static APPS: Mutex<(u64, Option<Listing>)> = Mutex::new((0, None));
    const MAX_NAMES: usize = 4096;

    /// Ask for the names of the visible apps. Zero means no session can answer.
    #[unsafe(no_mangle)]
    pub extern "C" fn skydive_apps_begin() -> u64 {
        if !skydive_launch_available() { return 0; }
        let Ok(mut apps) = APPS.lock() else { return 0 };
        apps.0 = apps.0.wrapping_add(1).max(1);
        apps.1 = Some(Listing { id: apps.0, status: 0, created: Instant::now(), names: String::new() });
        WAKE.notify_one();
        apps.0
    }

    /// Zero pending, negative unavailable, otherwise the UTF-8 length copied.
    /// Names are separated by line feeds and the request is then forgotten.
    ///
    /// # Safety
    /// `bytes` must be valid for `capacity` writes.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn skydive_apps_take(id: u64, bytes: *mut u8, capacity: usize) -> i64 {
        let Ok(mut apps) = APPS.lock() else { return -1 };
        let Some(list) = apps.1.as_ref().filter(|list| list.id == id) else { return -1 };
        if list.status == 0 { return 0; }
        let done = apps.1.take().unwrap();
        if done.status != 1 || done.names.is_empty() || bytes.is_null() || done.names.len() > capacity { return -1; }
        unsafe { std::ptr::copy_nonoverlapping(done.names.as_ptr(), bytes, done.names.len()) };
        done.names.len() as i64
    }

    fn wanted_apps() -> Option<u64> {
        let mut apps = APPS.lock().ok()?;
        let list = apps.1.as_mut().filter(|list| list.status == 0)?;
        if list.created.elapsed() > Duration::from_millis(1500) {
            list.status = -1;
            return None;
        }
        Some(list.id)
    }

    fn finish_apps(id: u64, names: Option<String>) {
        if let Ok(mut apps) = APPS.lock() {
            if let Some(list) = apps.1.as_mut().filter(|list| list.id == id) {
                list.status = if names.is_some() { 1 } else { -1 };
                list.names = names.unwrap_or_default();
            }
        }
    }

    // Apps the user installed come first, so a long list loses system apps.
    fn visible_names(mut entries: Vec<(bool, String)>) -> String {
        for (_, name) in &mut entries {
            *name = name.chars().map(|c| if c.is_control() { ' ' } else { c }).collect::<String>()
                .split_whitespace().collect::<Vec<_>>().join(" ").chars().take(60).collect();
        }
        entries.retain(|(_, name)| !name.is_empty() && name != "Skydive");
        entries.sort_by_key(|(system, name)| (*system, name.to_lowercase()));
        let mut seen = std::collections::HashSet::new();
        let mut names = String::new();
        for (_, name) in entries {
            if !seen.insert(name.to_lowercase()) { continue; }
            if names.len() + name.len() + 1 > MAX_NAMES { break; }
            if !names.is_empty() { names.push('\n'); }
            names.push_str(&name);
        }
        names
    }

    pub(super) async fn serve(mut adapter: super::tcp::handle::AdapterHandle,
                              mut handshake: super::RsdHandshake) {
        use idevice::{RsdService, core_device::AppServiceClient};
        use tokio::time::timeout;
        if super::require_prepared_service(&handshake, &AppServiceClient::rsd_service_name()).is_err() {
            return std::future::pending().await;
        }
        let Some(owner) = Owner::register() else { return std::future::pending().await };
        let mut client = None;
        loop {
            // Prewarm when first polled. Never replay a possibly delivered
            // command. Discard an interrupted XPC stream before the next use.
            if client.is_none() {
                client = timeout(Duration::from_millis(850),
                    AppServiceClient::connect_rsd(&mut adapter, &mut handshake)).await.ok().and_then(Result::ok);
            }
            WAKE.notified().await;
            if let Some(id) = wanted_apps() {
                let listed = match client.as_mut() {
                    Some(active) => timeout(Duration::from_millis(1400),
                        active.list_apps(false, true, false, false, true)).await.ok().and_then(Result::ok),
                    None => None,
                };
                // An interrupted reply must not be read as the next answer.
                if listed.is_none() { client = None; }
                finish_apps(id, listed.map(|apps| visible_names(apps.into_iter()
                    .filter(|app| !app.is_hidden && !app.is_internal && !app.is_app_clip)
                    .map(|app| (app.is_first_party, app.name)).collect())));
                // A launch may be waiting. It reconnects on the next turn if needed.
                WAKE.notify_one();
                continue;
            }
            let Some((id, bundle)) = owner.next() else { continue };
            let Some(active) = client.as_mut() else {
                finish(id, -2);
                continue;
            };
            let result = timeout(Duration::from_millis(2500),
                active.launch_application(bundle, &[], false, false, None, None, None)).await;
            let status = match result {
                Ok(Ok(_)) => 1,
                Ok(Err(_)) => -3,
                Err(_) => -4,
            };
            if status != 1 { client = None; }
            finish(id, status);
        }
    }

    #[cfg(test)]
    #[test]
    fn scoped_requests() {
        assert_eq!(skydive_launch_begin(1), 0);
        let owner = Owner::register().unwrap();
        assert!(Owner::register().is_none());
        assert!(skydive_launch_available());
        let rt = tokio::runtime::Builder::new_current_thread().enable_time().build().unwrap();
        rt.block_on(async {
            let id = skydive_launch_begin(3);
            tokio::time::timeout(Duration::from_millis(50), WAKE.notified()).await.unwrap();
            assert_eq!(owner.next(), Some((id, "com.apple.Maps")));
            finish(id, 1);
            assert!(skydive_launch_ms(id, false) >= 0 && skydive_launch_ms(id, true) >= 0);
            skydive_launch_poll(id, true);
        });
        assert_eq!(skydive_launch_begin(4), 0);
        let first = skydive_launch_begin(1);
        assert_ne!(first, 0);
        assert_eq!(skydive_launch_begin(2), 0);
        assert_eq!(owner.next(), Some((first, "com.apple.mobiletimer")));
        assert_eq!(owner.next(), None);
        skydive_launch_poll(first, true);
        let second = skydive_launch_begin(2);
        finish(first, 1);
        assert_eq!(skydive_launch_poll(second, false), 0);
        assert_eq!(owner.next(), Some((second, "com.spotify.client")));
        finish(second, 1);
        assert_eq!(skydive_launch_poll(second, false), 1);
        // App names: private list, cleaned, sorted and bounded.
        let listed = visible_names(vec![(true, "Mail".into()), (false, "  Wave\nSénégal ".into()),
            (false, "wave sénégal".into()), (false, "Skydive".into()), (false, "".into()), (false, "Bank".into())]);
        assert_eq!(listed, "Bank\nWave Sénégal\nMail");
        let long = visible_names((0..500).map(|i| (false, format!("Application {i:03}"))).collect());
        assert!(long.len() <= MAX_NAMES && long.ends_with(char::is_numeric));
        let mut out = [0u8; MAX_NAMES];
        let request = skydive_apps_begin();
        assert_ne!(request, 0);
        assert_eq!(wanted_apps(), Some(request));
        assert_eq!(unsafe { skydive_apps_take(request, out.as_mut_ptr(), out.len()) }, 0);
        finish_apps(request + 1, Some("Other".into()));
        finish_apps(request, Some("Été".into()));
        assert_eq!(wanted_apps(), None);
        assert_eq!(unsafe { skydive_apps_take(request, out.as_mut_ptr(), out.len()) }, 5);
        assert_eq!(&out[..5], "Été".as_bytes());
        assert_eq!(unsafe { skydive_apps_take(request, out.as_mut_ptr(), out.len()) }, -1);
        let failed = skydive_apps_begin();
        finish_apps(failed, None);
        assert_eq!(unsafe { skydive_apps_take(failed, out.as_mut_ptr(), out.len()) }, -1);
        drop(owner);
        assert_eq!(skydive_apps_begin(), 0);
        assert!(!skydive_launch_available());
        assert_eq!(skydive_launch_poll(second, false), -1);
    }
}
