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
pub fn init(dir: Option<&Path>) {
    let profile = dir.map(profile).unwrap_or_default();
    let _ = SHARED.set(Arc::new(Secrets::new(System, &profile)));
}

/// The app's secrets, the same for every part of it.
pub fn shared() -> Arc<Secrets> {
    SHARED.get_or_init(|| Arc::new(Secrets::new(System, ""))).clone()
}

/// This copy of the app's data's name for its secrets: read from the folder, else made and
/// written there (if it can't be written, the secrets last the run: a name made anew next time
/// wouldn't find them).
fn profile(dir: &Path) -> String {
    let file = dir.join("secrets-profile");
    if let Ok(id) = std::fs::read_to_string(&file) {
        let id = id.trim();
        if !id.is_empty() {
            return id.to_string();
        }
    }
    let id: String = hifi_engine::net::http::random_hex().chars().take(12).collect();
    let written = std::fs::create_dir_all(dir).and_then(|()| std::fs::write(&file, &id));
    match written {
        Ok(()) => id,
        Err(e) => {
            log::warn!("secrets: can't write {}: {e}", file.display());
            format!("run-{id}")
        }
    }
}

/// A build without streaming that replaced one with it (the same app: the Play build after the
/// forum one) finds the old sign-ins in `streaming.json`: their tokens go to the system's
/// store, under the names the streaming crate gives them, and out of `saved`. True when there
/// were some and the store kept them all (else `saved` is left as it was).
#[cfg_attr(all(feature = "streaming", not(target_os = "ios")), allow(dead_code))]
pub fn streaming_tokens_out(saved: &mut serde_json::Value, secrets: &Secrets) -> bool {
    let token = |ptr: &str| saved.pointer(ptr).and_then(serde_json::Value::as_str).filter(|t| !t.is_empty()).map(String::from);
    let (qobuz, tidal, access) = (token("/qobuz/token"), token("/tidal/refresh_token"), token("/tidal/access_token"));
    if qobuz.is_none() && tidal.is_none() && access.is_none() {
        return false;
    }
    let mut all = true;
    for (name, token) in [("qobuz", qobuz), ("tidal", tidal)] {
        if let Some(t) = token {
            all &= secrets.set(name, &t);
        }
    }
    if all {
        for (service, field) in [("qobuz", "token"), ("tidal", "refresh_token"), ("tidal", "access_token")] {
            if let Some(account) = saved.get_mut(service).and_then(serde_json::Value::as_object_mut) {
                account.remove(field);
            }
        }
    }
    all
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
    /// errSecNotAvailable: no keychain at all.
    const NO_KEYCHAIN: i32 = -25291;
    /// errSecAuthFailed, errSecInteractionNotAllowed (an iPhone not yet unlocked since it
    /// started), errSecUserCanceled, errSecMissingEntitlement.
    const NO_ACCESS: [i32; 4] = [-25293, -25308, -128, -34018];

    fn error(e: security_framework::base::Error) -> SecretError {
        match e.code() {
            NO_KEYCHAIN => SecretError::NoStore(e.to_string()),
            c if NO_ACCESS.contains(&c) => SecretError::Unavailable(e.to_string()),
            _ => SecretError::Failed(e.to_string()),
        }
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

    /// Added anew rather than changed: what it may be read under is part of the item.
    #[cfg(target_os = "ios")]
    pub fn set(service: &str, account: &str, secret: &str) -> Result<(), SecretError> {
        use security_framework::access_control::{ProtectionMode, SecAccessControl};
        delete(service, account)?;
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

    fn error(e: keyring::Error) -> SecretError {
        match e {
            // On Linux: no Secret Service on this desktop (D-Bus has no one to ask).
            #[cfg(target_os = "linux")]
            keyring::Error::PlatformFailure(_) => SecretError::NoStore(e.to_string()),
            // The keyring locked and not opened, a secret longer than the store takes.
            keyring::Error::NoStorageAccess(_) | keyring::Error::TooLong(..) => SecretError::Unavailable(e.to_string()),
            e => SecretError::Failed(e.to_string()),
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

    /// The service is the app itself here: the preferences are the app's own.
    pub fn get(_service: &str, account: &str) -> Result<Option<String>, SecretError> {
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
        assert_eq!(store.get(SERVICE, "p:qobuz").unwrap().as_deref(), Some("q"));
        assert_eq!(store.get(SERVICE, "p:tidal").unwrap().as_deref(), Some("r"));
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
        let first = profile(&dir);
        assert_eq!(first.len(), 12);
        assert_eq!(profile(&dir), first);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
