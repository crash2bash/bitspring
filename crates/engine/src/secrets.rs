//! Passwords and sign-in tokens: kept by the system (the Keychain, Windows' Credential Manager,
//! the desktop's Secret Service, the Android Keystore), never in the app's JSON files, so a
//! backup or a copy of the app's data carries none.
//!
//! The command layer hands in the system's store ([`SecretStore`]); [`Secrets`] remembers what it
//! read or wrote for the run (one trip to the Keychain per secret), and where the system has no
//! store to give (a Linux desktop without Secret Service) it keeps them for this run only: the
//! password is asked for again next time, but it is never written down.
//!
//! Each copy of the app's data is a profile of its own (the Tauri app and the native one on the
//! same computer, a test's folder): its secrets are filed under its own name, so one profile
//! signing out leaves another's sign-in alone.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

/// The name the secrets are filed under (the Keychain item's "where", the credential's target).
pub const SERVICE: &str = "BitSpring";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SecretError {
    /// The system has no store at all (a Linux desktop without Secret Service): nothing can be
    /// in it, so nothing is there to read or forget.
    NoStore(String),
    /// The store is there but can't be used now (locked, access refused, too long for it).
    Unavailable(String),
    /// The store is there but this didn't work.
    Failed(String),
}

impl std::fmt::Display for SecretError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NoStore(e) => write!(f, "no secret store: {e}"),
            Self::Unavailable(e) => write!(f, "the secret store can't be used now: {e}"),
            Self::Failed(e) => write!(f, "{e}"),
        }
    }
}

impl std::error::Error for SecretError {}

/// The system's own store for secrets, by service and account.
pub trait SecretStore: Send + Sync {
    /// `None` when there is none under that name.
    fn get(&self, service: &str, account: &str) -> Result<Option<String>, SecretError>;
    fn set(&self, service: &str, account: &str, secret: &str) -> Result<(), SecretError>;
    /// Nothing under that name is not an error.
    fn delete(&self, service: &str, account: &str) -> Result<(), SecretError>;
}

/// A store in memory: for tests, and for builds with no system store (the CLI).
/// Clones share their contents.
#[derive(Clone, Default)]
pub struct MemoryStore(Arc<Mutex<HashMap<(String, String), String>>>);

impl SecretStore for MemoryStore {
    fn get(&self, service: &str, account: &str) -> Result<Option<String>, SecretError> {
        Ok(self.0.lock().unwrap().get(&(service.to_string(), account.to_string())).cloned())
    }
    fn set(&self, service: &str, account: &str, secret: &str) -> Result<(), SecretError> {
        self.0.lock().unwrap().insert((service.to_string(), account.to_string()), secret.to_string());
        Ok(())
    }
    fn delete(&self, service: &str, account: &str) -> Result<(), SecretError> {
        self.0.lock().unwrap().remove(&(service.to_string(), account.to_string()));
        Ok(())
    }
}

/// What this run knows of one secret.
struct Known {
    /// `None`: there is none.
    value: Option<String>,
    /// The store has it so (else: kept for this run only).
    kept: bool,
}

/// The app's secrets: the system's store, and what was read from it or kept for this run.
pub struct Secrets {
    store: Box<dyn SecretStore>,
    /// Put before each account's name: this copy of the app's data (empty: none).
    profile: String,
    known: Mutex<HashMap<String, Known>>,
    /// One trip to the store at a time: a read can't put back what a change since replaced.
    trips: Mutex<()>,
}

impl Secrets {
    pub fn new(store: impl SecretStore + 'static, profile: &str) -> Self {
        Self { store: Box::new(store), profile: profile.to_string(), known: Mutex::default(), trips: Mutex::default() }
    }

    /// Secrets that last for this run only.
    pub fn in_memory() -> Self {
        Self::new(MemoryStore::default(), "")
    }

    fn name(&self, account: &str) -> String {
        if self.profile.is_empty() { account.to_string() } else { format!("{}:{account}", self.profile) }
    }

    /// The secret, `None` when there surely is none, an error when the store can't say now.
    pub fn find(&self, account: &str) -> Result<Option<String>, SecretError> {
        let _trip = self.trips.lock().unwrap();
        if let Some(known) = self.known.lock().unwrap().get(account) {
            return Ok(known.value.clone());
        }
        match self.store.get(SERVICE, &self.name(account)) {
            Ok(value) => {
                self.known.lock().unwrap().insert(account.to_string(), Known { value: value.clone(), kept: true });
                Ok(value)
            }
            // A system with no store has none.
            Err(SecretError::NoStore(_)) => Ok(None),
            // Not remembered: the store may answer later (an iPhone not yet unlocked since it
            // started, a keyring still locked).
            Err(e) => {
                log::warn!("secret {account}: can't read it: {e}");
                Err(e)
            }
        }
    }

    /// The secret, if it can be had now.
    pub fn get(&self, account: &str) -> Option<String> {
        self.find(account).ok().flatten()
    }

    /// Keep `secret` (empty: none). `Ok(true)`: the system kept it; `Ok(false)`: the system has no
    /// store, it lasts this run; an error: the store refused (locked, too long), and it lasts this
    /// run all the same, but the caller may rather undo what it was for.
    pub fn set(&self, account: &str, secret: &str) -> Result<bool, SecretError> {
        if secret.is_empty() {
            return self.delete(account).map(|()| true);
        }
        let _trip = self.trips.lock().unwrap();
        if self.known.lock().unwrap().get(account).is_some_and(|k| k.kept && k.value.as_deref() == Some(secret)) {
            return Ok(true);
        }
        let result = match self.store.set(SERVICE, &self.name(account), secret) {
            Ok(()) => Ok(true),
            Err(SecretError::NoStore(e)) => {
                log::warn!("secret {account}: no store, kept for this run only: {e}");
                Ok(false)
            }
            Err(e) => {
                log::warn!("secret {account}: not kept, for this run only: {e}");
                Err(e)
            }
        };
        self.known.lock().unwrap().insert(account.to_string(), Known { value: Some(secret.to_string()), kept: result == Ok(true) });
        result
    }

    /// [`set`](Self::set), true only when the system kept it.
    pub fn keep(&self, account: &str, secret: &str) -> bool {
        self.set(account, secret) == Ok(true)
    }

    /// Forget it. Fails when the store is there and didn't (locked, refused): then it isn't gone.
    pub fn delete(&self, account: &str) -> Result<(), SecretError> {
        let _trip = self.trips.lock().unwrap();
        if self.known.lock().unwrap().get(account).is_some_and(|k| k.kept && k.value.is_none()) {
            return Ok(());
        }
        let kept = match self.store.delete(SERVICE, &self.name(account)) {
            Ok(()) => true,
            // Nothing could have been kept, and what this run knew goes now.
            Err(SecretError::NoStore(_)) => false,
            Err(e) => return Err(e),
        };
        self.known.lock().unwrap().insert(account.to_string(), Known { value: None, kept });
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A store that answers every call with this error.
    struct Refusing(SecretError);

    impl SecretStore for Refusing {
        fn get(&self, _: &str, _: &str) -> Result<Option<String>, SecretError> {
            Err(self.0.clone())
        }
        fn set(&self, _: &str, _: &str, _: &str) -> Result<(), SecretError> {
            Err(self.0.clone())
        }
        fn delete(&self, _: &str, _: &str) -> Result<(), SecretError> {
            Err(self.0.clone())
        }
    }

    #[test]
    fn kept_in_the_store_and_read_back_later() {
        let store = MemoryStore::default();
        assert!(Secrets::new(store.clone(), "").keep("smb:nas", "secret"));
        assert_eq!(store.get(SERVICE, "smb:nas").unwrap().as_deref(), Some("secret"));
        // A later run reads it from the store.
        assert_eq!(Secrets::new(store.clone(), "").get("smb:nas").as_deref(), Some("secret"));
    }

    #[test]
    fn each_profile_has_its_own() {
        let store = MemoryStore::default();
        let (a, b) = (Secrets::new(store.clone(), "a1"), Secrets::new(store.clone(), "b2"));
        a.keep("qobuz", "mine");
        assert!(b.delete("qobuz").is_ok());
        assert_eq!(b.get("qobuz"), None);
        assert_eq!(Secrets::new(store.clone(), "a1").get("qobuz").as_deref(), Some("mine"));
        assert_eq!(store.get(SERVICE, "a1:qobuz").unwrap().as_deref(), Some("mine"));
    }

    #[test]
    fn an_empty_secret_is_none() {
        let store = MemoryStore::default();
        let s = Secrets::new(store.clone(), "");
        s.keep("smb:nas", "secret");
        s.keep("smb:nas", "");
        assert_eq!(s.get("smb:nas"), None);
        assert_eq!(store.get(SERVICE, "smb:nas").unwrap(), None);
    }

    #[test]
    fn without_a_store_it_lasts_the_run() {
        let s = Secrets::new(Refusing(SecretError::NoStore("none".into())), "");
        assert_eq!(s.find("qobuz"), Ok(None), "none there: nothing could be");
        assert_eq!(s.set("qobuz", "token"), Ok(false));
        assert_eq!(s.get("qobuz").as_deref(), Some("token"));
        // Forgetting still works: there is nothing written anywhere to be left behind.
        assert!(s.delete("qobuz").is_ok());
        assert_eq!(s.get("qobuz"), None);
    }

    #[test]
    fn a_locked_store_neither_forgets_nor_says_none() {
        let s = Secrets::new(Refusing(SecretError::Unavailable("locked".into())), "");
        assert!(s.find("smb:nas").is_err(), "not known to be none");
        assert!(s.delete("smb:nas").is_err(), "not gone");
        assert!(s.find("smb:nas").is_err(), "still not known after all that");
    }

    #[test]
    fn a_secret_kept_only_for_the_run_is_written_when_set_again() {
        struct LockedOnce(MemoryStore, Mutex<bool>);
        impl SecretStore for LockedOnce {
            fn get(&self, s: &str, a: &str) -> Result<Option<String>, SecretError> {
                self.0.get(s, a)
            }
            fn set(&self, s: &str, a: &str, v: &str) -> Result<(), SecretError> {
                if std::mem::replace(&mut *self.1.lock().unwrap(), false) {
                    return Err(SecretError::Unavailable("locked".into()));
                }
                self.0.set(s, a, v)
            }
            fn delete(&self, s: &str, a: &str) -> Result<(), SecretError> {
                self.0.delete(s, a)
            }
        }
        let store = MemoryStore::default();
        let s = Secrets::new(LockedOnce(store.clone(), Mutex::new(true)), "");
        assert!(s.set("smb:nas", "secret").is_err());
        assert_eq!(s.get("smb:nas").as_deref(), Some("secret"), "this run knows it");
        assert!(s.keep("smb:nas", "secret"), "the store unlocked: written now");
        assert_eq!(store.get(SERVICE, "smb:nas").unwrap().as_deref(), Some("secret"));
    }
}
