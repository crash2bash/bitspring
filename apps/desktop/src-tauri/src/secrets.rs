//! The system's own store for the app's secrets (a computer's password on the network, the
//! streaming services' sign-ins, the phone remote's address), for `hifi_engine::secrets`:
//! - Mac and iPhone: the Keychain. On the iPhone an item is readable once the phone has been
//!   unlocked after it started (a track from a share opens with the screen locked) and stays on
//!   this phone: it goes into no backup and to no other phone.
//! - Windows: the Credential Manager. Linux: the Secret Service (GNOME Keyring, KWallet); a
//!   desktop without one keeps them for the run only.
//! - Android: through `Secrets.kt`, sealed with a key the Android Keystore holds and never lets
//!   out, in preferences kept out of backups (`backup_rules.xml`).
//!
//! Filed under this copy of the app's data (`secrets-profile` in its folder, made the first
//! time), so two apps or profiles on one computer don't sign each other out.

use std::path::Path;
use std::sync::{Arc, OnceLock};

use hifi_engine::secrets::{SecretError, SecretStore, Secrets};

static SHARED: OnceLock<Arc<Secrets>> = OnceLock::new();

/// The app's secrets for the data in `dir`. First thing at start, before anything reads one.
/// They last the run only (never reaching the system's store) for data in the system's
/// temporary folder (a test's: the developer's keychain isn't filled with them), or when the
/// profile's name can't be written (one made anew next time wouldn't find them).
pub fn init(dir: Option<&Path>) {
    let secrets = match dir.filter(|d| !d.starts_with(std::env::temp_dir())).map(profile) {
        Some(Some(profile)) => Secrets::new(System, &profile),
        _ => Secrets::new(ForTheRun, ""),
    };
    let _ = SHARED.set(Arc::new(secrets));
}

/// The app's secrets, the same for every part of it.
pub fn shared() -> Arc<Secrets> {
    SHARED.get_or_init(|| Arc::new(Secrets::new(ForTheRun, ""))).clone()
}

/// This copy of the app's data's name for its secrets: read from the folder, else made and
/// written there. None when it can't be written.
fn profile(dir: &Path) -> Option<String> {
    let file = dir.join("secrets-profile");
    if let Ok(id) = std::fs::read_to_string(&file) {
        let id = id.trim();
        if !id.is_empty() {
            return Some(id.to_string());
        }
    }
    let id: String = hifi_engine::net::http::random_hex().chars().take(12).collect();
    match std::fs::create_dir_all(dir).and_then(|()| std::fs::write(&file, &id)) {
        Ok(()) => Some(id),
        Err(e) => {
            log::warn!("secrets: can't write {}: {e}; they last this run", file.display());
            None
        }
    }
}

/// No store: what [`Secrets`] knows lasts the run.
struct ForTheRun;

impl SecretStore for ForTheRun {
    fn get(&self, _: &str, _: &str) -> Result<Option<String>, SecretError> {
        Err(SecretError::NoStore("kept for this run only".into()))
    }
    fn set(&self, _: &str, _: &str, _: &str) -> Result<(), SecretError> {
        Err(SecretError::NoStore("kept for this run only".into()))
    }
    fn delete(&self, _: &str, _: &str) -> Result<(), SecretError> {
        Err(SecretError::NoStore("kept for this run only".into()))
    }
}

/// A build without streaming that replaced one with it (the same app: the Play build after the
/// forum one) finds the old sign-ins in `streaming.json`: their tokens go to the system's
/// store, under the names the streaming crate gives them (`token_name`: the service and the
/// sign-in's key, made here as it would), and out of `saved`. True when there were some and
/// the store kept them all (else `saved` is left as it was: their only copy).
#[cfg_attr(all(feature = "streaming", not(target_os = "ios")), allow(dead_code))]
pub fn streaming_tokens_out(saved: &mut serde_json::Value, secrets: &Secrets) -> bool {
    let token = |saved: &serde_json::Value, ptr: &str| saved.pointer(ptr).and_then(serde_json::Value::as_str).filter(|t| !t.is_empty()).map(String::from);
    let (qobuz, tidal, access) = (token(saved, "/qobuz/token"), token(saved, "/tidal/refresh_token"), token(saved, "/tidal/access_token"));
    if qobuz.is_none() && tidal.is_none() && access.is_none() {
        return false;
    }
    let mut keys = Vec::new();
    let mut all = true;
    for (service, t) in [("qobuz", qobuz), ("tidal", tidal)] {
        let key_field = format!("{service}_key");
        let key = token(saved, &format!("/{key_field}")).unwrap_or_else(token_key);
        if let Some(t) = t {
            all &= secrets.keep(&format!("{service}:{key}"), &t);
        }
        keys.push((key_field, key));
    }
    if all && let Some(obj) = saved.as_object_mut() {
        for (field, key) in keys {
            obj.insert(field, key.into());
        }
        for (service, field) in [("qobuz", "token"), ("tidal", "refresh_token"), ("tidal", "access_token")] {
            if let Some(account) = obj.get_mut(service).and_then(serde_json::Value::as_object_mut) {
                account.remove(field);
            }
        }
    }
    all
}

/// A sign-in's key, as `hifi_streaming::new_token_key` makes one.
fn token_key() -> String {
    hifi_engine::net::http::random_hex().chars().take(12).collect()
}

struct System;

impl SecretStore for System {
    fn get(&self, service: &str, account: &str) -> Result<Option<String>, SecretError> {
        imp::get(service, account)
    }
    fn set(&self, service: &str, account: &str, secret: &str) -> Result<(), SecretError> {
        imp::set(service, account, secret)
    }
    fn delete(&self, service: &str, account: &str) -> Result<(), SecretError> {
        imp::delete(service, account)
    }
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
mod imp {
    use hifi_engine::secrets::SecretError;
    use security_framework::passwords::{self, PasswordOptions};

    // Security.framework's OSStatus codes.
    const ITEM_NOT_FOUND: i32 = -25300;
    /// errSecNotAvailable, errSecAuthFailed, errSecInteractionNotAllowed (an iPhone not yet
    /// unlocked since it started), errSecUserCanceled, errSecMissingEntitlement: all may pass,
    /// so none is taken for a Keychain that isn't there.
    const NO_ACCESS: [i32; 5] = [-25291, -25293, -25308, -128, -34018];

    fn error(e: security_framework::base::Error) -> SecretError {
        if NO_ACCESS.contains(&e.code()) { SecretError::Unavailable(e.to_string()) } else { SecretError::Failed(e.to_string()) }
    }

    pub fn get(service: &str, account: &str) -> Result<Option<String>, SecretError> {
        match passwords::generic_password(PasswordOptions::new_generic_password(service, account)) {
            Ok(bytes) => String::from_utf8(bytes).map(Some).map_err(|_| SecretError::Failed("not text".into())),
            Err(e) if e.code() == ITEM_NOT_FOUND => Ok(None),
            Err(e) => Err(error(e)),
        }
    }

    #[cfg(target_os = "macos")]
    pub fn set(service: &str, account: &str, secret: &str) -> Result<(), SecretError> {
        passwords::set_generic_password(service, account, secret.as_bytes()).map_err(error)
    }

    /// An item there already gets the new value in place (it was made readable after the first
    /// unlock, below): a change that fails leaves the old one. A new item is made so.
    #[cfg(target_os = "ios")]
    pub fn set(service: &str, account: &str, secret: &str) -> Result<(), SecretError> {
        use security_framework::access_control::{ProtectionMode, SecAccessControl};
        if get(service, account)?.is_some() {
            // Found by service and account: the add finds it there and changes only its value.
            return passwords::set_generic_password(service, account, secret.as_bytes()).map_err(error);
        }
        let mut options = PasswordOptions::new_generic_password(service, account);
        let after_first_unlock = SecAccessControl::create_with_protection(Some(ProtectionMode::AccessibleAfterFirstUnlockThisDeviceOnly), 0).map_err(error)?;
        options.set_access_control(after_first_unlock);
        passwords::set_generic_password_options(secret.as_bytes(), options).map_err(error)
    }

    pub fn delete(service: &str, account: &str) -> Result<(), SecretError> {
        match passwords::delete_generic_password(service, account) {
            Err(e) if e.code() != ITEM_NOT_FOUND => Err(error(e)),
            _ => Ok(()),
        }
    }
}

#[cfg(any(windows, target_os = "linux"))]
mod imp {
    use hifi_engine::secrets::SecretError;

    /// D-Bus's answers when no one provides the Secret Service on this desktop, or there is no
    /// session bus at all (no desktop): the store isn't there. Any other failure may pass.
    /// (Matched in the error as written and as debugged: D-Bus's own name for it is only in the
    /// latter.)
    #[cfg(target_os = "linux")]
    const NO_SECRET_SERVICE: [&str; 5] = [
        "org.freedesktop.DBus.Error.ServiceUnknown",
        "org.freedesktop.DBus.Error.NameHasNoOwner",
        "org.freedesktop.DBus.Error.NotSupported",
        "was not provided by any .service files",
        "DBUS_SESSION_BUS_ADDRESS",
    ];

    fn error(e: keyring::Error) -> SecretError {
        let text = e.to_string();
        match e {
            #[cfg(target_os = "linux")]
            keyring::Error::PlatformFailure(ref inner) if NO_SECRET_SERVICE.iter().any(|n| text.contains(n) || format!("{inner:?}").contains(n)) => {
                SecretError::NoStore(text)
            }
            // The keyring locked and not opened, D-Bus not answering now, a secret longer than
            // the store takes.
            keyring::Error::PlatformFailure(_) | keyring::Error::NoStorageAccess(_) | keyring::Error::TooLong(..) => SecretError::Unavailable(text),
            _ => SecretError::Failed(text),
        }
    }

    fn entry(service: &str, account: &str) -> Result<keyring::Entry, SecretError> {
        keyring::Entry::new(service, account).map_err(error)
    }

    pub fn get(service: &str, account: &str) -> Result<Option<String>, SecretError> {
        match entry(service, account)?.get_secret() {
            Ok(bytes) => String::from_utf8(bytes).map(Some).map_err(|_| SecretError::Failed("not text".into())),
            Err(keyring::Error::NoEntry) => Ok(None),
            Err(e) => Err(error(e)),
        }
    }

    /// As bytes, UTF-8: a password Windows would keep as UTF-16, half as long at most (a long
    /// sign-in token wouldn't fit its 2560 bytes).
    pub fn set(service: &str, account: &str, secret: &str) -> Result<(), SecretError> {
        entry(service, account)?.set_secret(secret.as_bytes()).map_err(error)
    }

    pub fn delete(service: &str, account: &str) -> Result<(), SecretError> {
        match entry(service, account)?.delete_credential() {
            Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
            Err(e) => Err(error(e)),
        }
    }
}

#[cfg(target_os = "android")]
mod imp {
    use hifi_engine::secrets::SecretError;
    use jni::objects::{JClass, JObject, JString, JValue};
    use jni::JNIEnv;

    const CLASS: &str = "dev.local.hifi.core.Secrets";

    fn class<'a>(env: &mut JNIEnv<'a>, context: &JObject) -> jni::errors::Result<JClass<'a>> {
        crate::android_media::app_class(env, context, CLASS)
    }

    fn unavailable() -> SecretError {
        SecretError::Unavailable("the Android Keystore didn't answer".into())
    }

    /// An app without `Secrets.kt` (the old Tauri Android shell): no store, they last the run.
    fn check_class() -> Result<(), SecretError> {
        match crate::android_media::with_env(|env, ctx| class(env, ctx).map(drop)) {
            Some(()) => Ok(()),
            None => Err(SecretError::NoStore(format!("{CLASS} not in this app"))),
        }
    }

    /// The service is the app itself here: the preferences are the app's own.
    pub fn get(_service: &str, account: &str) -> Result<Option<String>, SecretError> {
        check_class()?;
        crate::android_media::with_env(|env, ctx| {
            let class = class(env, ctx)?;
            let name = env.new_string(account)?;
            let v = env.call_static_method(class, "get", "(Landroid/content/Context;Ljava/lang/String;)Ljava/lang/String;", &[JValue::Object(ctx), JValue::Object(&name)])?.l()?;
            if v.is_null() {
                return Ok(None);
            }
            Ok(Some(env.get_string(&JString::from(v))?.into()))
        })
        .ok_or_else(unavailable)
    }

    pub fn set(_service: &str, account: &str, secret: &str) -> Result<(), SecretError> {
        check_class()?;
        let kept = crate::android_media::with_env(|env, ctx| {
            let class = class(env, ctx)?;
            let (name, secret) = (env.new_string(account)?, env.new_string(secret)?);
            env.call_static_method(
                class,
                "set",
                "(Landroid/content/Context;Ljava/lang/String;Ljava/lang/String;)Z",
                &[JValue::Object(ctx), JValue::Object(&name), JValue::Object(&secret)],
            )?
            .z()
        });
        if kept == Some(true) { Ok(()) } else { Err(unavailable()) }
    }

    pub fn delete(_service: &str, account: &str) -> Result<(), SecretError> {
        check_class()?;
        let gone = crate::android_media::with_env(|env, ctx| {
            let class = class(env, ctx)?;
            let name = env.new_string(account)?;
            env.call_static_method(class, "delete", "(Landroid/content/Context;Ljava/lang/String;)Z", &[JValue::Object(ctx), JValue::Object(&name)])?.z()
        });
        if gone == Some(true) { Ok(()) } else { Err(SecretError::Failed("the app's preferences weren't written".into())) }
    }
}

/// Anywhere else: no store, the secrets last the run.
#[cfg(not(any(target_os = "macos", target_os = "ios", windows, target_os = "linux", target_os = "android")))]
mod imp {
    use hifi_engine::secrets::SecretError;

    fn none() -> SecretError {
        SecretError::NoStore("no secret store on this system".into())
    }
    pub fn get(_: &str, _: &str) -> Result<Option<String>, SecretError> {
        Err(none())
    }
    pub fn set(_: &str, _: &str, _: &str) -> Result<(), SecretError> {
        Err(none())
    }
    pub fn delete(_: &str, _: &str) -> Result<(), SecretError> {
        Err(none())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use hifi_engine::secrets::{MemoryStore, SERVICE};

    #[test]
    fn a_build_without_streaming_moves_the_old_tokens_too() {
        let mut saved = serde_json::json!({
            "qobuz": {"app_id": "1", "token": "q", "user_id": 7},
            "tidal": {"access_token": "a", "refresh_token": "r", "expires_at": 1, "user_id": 8, "country": "DE", "unique_key": "k"},
            "quality": "max"
        });
        let store = MemoryStore::default();
        assert!(streaming_tokens_out(&mut saved, &Secrets::new(store.clone(), "p")));
        let (qk, tk) = (saved["qobuz_key"].as_str().unwrap().to_string(), saved["tidal_key"].as_str().unwrap().to_string());
        assert_eq!(store.get(SERVICE, &format!("p:qobuz:{qk}")).unwrap().as_deref(), Some("q"));
        assert_eq!(store.get(SERVICE, &format!("p:tidal:{tk}")).unwrap().as_deref(), Some("r"));
        let text = saved.to_string();
        assert!(!text.contains("token"), "{text}");
        assert_eq!(saved["tidal"]["user_id"], 8);
        // Nothing left to move: the file needn't be written again.
        assert!(!streaming_tokens_out(&mut saved, &Secrets::new(store, "p")));
    }

    #[test]
    fn a_profile_is_made_once_and_found_again() {
        let dir = std::env::temp_dir().join(format!("bitspring-secrets-profile-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let first = profile(&dir).unwrap();
        assert_eq!(first.len(), 12);
        assert_eq!(profile(&dir).as_deref(), Some(first.as_str()));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[cfg(feature = "streaming")]
    #[test]
    fn the_names_are_the_streaming_crates() {
        assert_eq!(format!("qobuz:{}", "k1"), hifi_streaming::token_name(hifi_streaming::Service::Qobuz, "k1"));
        assert_eq!(format!("tidal:{}", "k1"), hifi_streaming::token_name(hifi_streaming::Service::Tidal, "k1"));
    }
}
