//! Passwords and sign-in tokens: kept by the system (the Keychain, Windows' Credential Manager,
//! the desktop's Secret Service, the Android Keystore), never in the app's JSON files, so a
//! backup or a copy of the app's data carries none.
//!
//! The command layer hands in the system's store ([`SecretStore`]); [`Secrets`] remembers what it
//! read or wrote for the run (one trip to the Keychain per secret), and where the system has no
//! store to give (a Linux desktop without Secret Service) it keeps them for this run only: the
//! password is asked for again next time, but it is never written down.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

/// The name the secrets are filed under (the Keychain item's "where", the credential's target).
pub const SERVICE: &str = "BitSpring";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SecretError {
    /// The system has nowhere to keep it (no Secret Service, access refused, too long for it).
    Unavailable(String),
    /// The store is there but this didn't work.
    Failed(String),
}

impl std::fmt::Display for SecretError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Unavailable(e) => write!(f, "no secret store: {e}"),
            Self::Failed(e) => write!(f, "{e}"),
        }
    }
}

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

/// The app's secrets: the system's store, and what was read from it or kept for this run.
pub struct Secrets {
    store: Box<dyn SecretStore>,
    /// By account: what the store holds as far as this run knows (`None`: nothing).
    known: Mutex<HashMap<String, Option<String>>>,
}

impl Secrets {
    pub fn new(store: impl SecretStore + 'static) -> Self {
        Self { store: Box::new(store), known: Mutex::default() }
    }

    /// Secrets that last for this run only.
    pub fn in_memory() -> Self {
        Self::new(MemoryStore::default())
    }

    pub fn get(&self, account: &str) -> Option<String> {
        if let Some(known) = self.known.lock().unwrap().get(account) {
            return known.clone();
        }
        match self.store.get(SERVICE, account) {
            Ok(v) => {
                self.known.lock().unwrap().insert(account.to_string(), v.clone());
                v
            }
            // Not remembered: the store may answer later (an iPhone not yet unlocked since it
            // started, a keyring still opening).
            Err(e) => {
                log::warn!("secret {account}: can't read it: {e}");
                None
            }
        }
    }

    /// Keep `secret` (empty: none). Whether the system kept it: if not, it lasts this run.
    pub fn set(&self, account: &str, secret: &str) -> bool {
        if secret.is_empty() {
            return self.delete(account).is_ok();
        }
        if self.known.lock().unwrap().get(account).is_some_and(|k| k.as_deref() == Some(secret)) {
            return true;
        }
        self.known.lock().unwrap().insert(account.to_string(), Some(secret.to_string()));
        match self.store.set(SERVICE, account, secret) {
            Ok(()) => true,
            Err(e) => {
                log::warn!("secret {account}: kept for this run only: {e}");
                false
            }
        }
    }

    /// Forget it. Fails only when the store is there and wouldn't: then it isn't gone.
    pub fn delete(&self, account: &str) -> Result<(), SecretError> {
        if self.known.lock().unwrap().get(account).is_some_and(Option::is_none) {
            return Ok(());
        }
        match self.store.delete(SERVICE, account) {
            Ok(()) => {}
            Err(SecretError::Unavailable(e)) => log::warn!("secret {account}: no store to forget it in: {e}"),
            Err(e) => return Err(e),
        }
        self.known.lock().unwrap().insert(account.to_string(), None);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A system with no store at all.
    struct Nowhere;

    impl SecretStore for Nowhere {
        fn get(&self, _: &str, _: &str) -> Result<Option<String>, SecretError> {
            Err(SecretError::Unavailable("none".into()))
        }
        fn set(&self, _: &str, _: &str, _: &str) -> Result<(), SecretError> {
            Err(SecretError::Unavailable("none".into()))
        }
        fn delete(&self, _: &str, _: &str) -> Result<(), SecretError> {
            Err(SecretError::Unavailable("none".into()))
        }
    }

    #[test]
    fn kept_in_the_store_and_read_back_later() {
        let store = MemoryStore::default();
        assert!(Secrets::new(store.clone()).set("smb:nas", "secret"));
        assert_eq!(store.get(SERVICE, "smb:nas").unwrap().as_deref(), Some("secret"));
        // A later run reads it from the store.
        assert_eq!(Secrets::new(store.clone()).get("smb:nas").as_deref(), Some("secret"));
    }

    #[test]
    fn an_empty_secret_is_none() {
        let store = MemoryStore::default();
        let s = Secrets::new(store.clone());
        s.set("smb:nas", "secret");
        s.set("smb:nas", "");
        assert_eq!(s.get("smb:nas"), None);
        assert_eq!(store.get(SERVICE, "smb:nas").unwrap(), None);
    }

    #[test]
    fn without_a_store_it_lasts_the_run() {
        let s = Secrets::new(Nowhere);
        assert!(!s.set("qobuz", "token"));
        assert_eq!(s.get("qobuz").as_deref(), Some("token"));
        // Forgetting still works: there is nothing written anywhere to be left behind.
        assert!(s.delete("qobuz").is_ok());
        assert_eq!(s.get("qobuz"), None);
    }
}
