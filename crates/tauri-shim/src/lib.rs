//! A stand-in for the few parts of Tauri's API that BitSpring's command layer
//! (`apps/desktop/src-tauri/src`) uses, so the same source files compile into a library
//! without Tauri or a web view, for the native apps (Jetpack Compose on Android, later SwiftUI).
//! `crates/app-native` builds that library and calls this crate `tauri`. See the README.
//!
//! Only what the command layer really uses is here, under the same names and paths as in
//! Tauri 2: whatever else the compiler asks for belongs behind `#[cfg(not(native_shell))]` in
//! the command layer, not here.

// The macros' output names `::tauri::...`, which is this crate wherever it is used.
extern crate self as tauri;

use std::any::{Any, TypeId};
use std::collections::HashMap;
use std::fmt;
use std::ops::Deref;
use std::path::PathBuf;
use std::sync::{Arc, RwLock};

use serde::Serialize;

pub use bitspring_tauri_shim_macros::{command, command_names, generate_handler};
pub use http;
pub use url::Url;

/// What Tauri's calls return.
pub type Result<T> = std::result::Result<T, Error>;

#[derive(Debug)]
pub enum Error {
    /// The native shell gave no such folder (`document_dir`, `download_dir`).
    UnknownPath(&'static str),
    /// A `spawn_blocking` closure panicked.
    JoinError(String),
    /// An event payload that doesn't turn into JSON.
    Json(serde_json::Error),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::UnknownPath(which) => write!(f, "unknown path: {which}"),
            Error::JoinError(message) => write!(f, "task failed: {message}"),
            Error::Json(e) => write!(f, "{e}"),
        }
    }
}

impl std::error::Error for Error {}

/// The app's name and version (`AppHandle::package_info`).
#[derive(Debug, Clone)]
pub struct PackageInfo {
    pub name: String,
    /// Tauri keeps a `semver::Version`; the command layer only ever prints it.
    pub version: String,
}

/// The folders `Manager::path()` answers with. The native shell names them: they are the
/// platform's own (Android's `Context.getFilesDir()` and so on).
#[derive(Debug, Clone, Default)]
pub struct PathResolver {
    pub app_data_dir: PathBuf,
    pub app_cache_dir: PathBuf,
    pub app_local_data_dir: PathBuf,
    pub document_dir: Option<PathBuf>,
    pub download_dir: Option<PathBuf>,
}

impl PathResolver {
    pub fn app_data_dir(&self) -> Result<PathBuf> {
        Ok(self.app_data_dir.clone())
    }

    pub fn app_cache_dir(&self) -> Result<PathBuf> {
        Ok(self.app_cache_dir.clone())
    }

    pub fn app_local_data_dir(&self) -> Result<PathBuf> {
        Ok(self.app_local_data_dir.clone())
    }

    pub fn document_dir(&self) -> Result<PathBuf> {
        self.document_dir.clone().ok_or(Error::UnknownPath("document_dir"))
    }

    pub fn download_dir(&self) -> Result<PathBuf> {
        self.download_dir.clone().ok_or(Error::UnknownPath("download_dir"))
    }
}

/// Where `Emitter::emit` sends events: the event's name and its payload as JSON.
pub type EventSink = Box<dyn Fn(&str, &str) + Send + Sync>;

struct Inner {
    package: PackageInfo,
    paths: PathResolver,
    /// Managed state lives as long as the process, as in Tauri (nothing is ever unmanaged):
    /// leaked once at `manage`, so a `State` can hand out a plain reference.
    states: RwLock<HashMap<TypeId, &'static (dyn Any + Send + Sync)>>,
    events: EventSink,
}

/// The running app: its folders, its managed state and where its events go. Cheap to clone.
#[derive(Clone)]
pub struct AppHandle(Arc<Inner>);

impl AppHandle {
    /// Not in Tauri, which makes the app itself: the native shell's door (`native.rs`) does.
    pub fn new(package: PackageInfo, paths: PathResolver, events: EventSink) -> Self {
        AppHandle(Arc::new(Inner { package, paths, states: RwLock::new(HashMap::new()), events }))
    }

    pub fn package_info(&self) -> &PackageInfo {
        &self.0.package
    }

    /// Run `f` on the main thread, later (Apple platforms: on the main dispatch queue, which
    /// the app's run loop drains, as Tauri's event loop would). Elsewhere nothing in the
    /// command layer needs the main thread: `f` runs at once, here.
    pub fn run_on_main_thread<F: FnOnce() + Send + 'static>(&self, f: F) -> Result<()> {
        #[cfg(target_vendor = "apple")]
        main_queue::run(Box::new(f));
        #[cfg(not(target_vendor = "apple"))]
        f();
        Ok(())
    }
}

#[cfg(target_vendor = "apple")]
mod main_queue {
    use std::ffi::c_void;

    #[repr(C)]
    struct DispatchQueue {
        _private: [u8; 0],
    }

    unsafe extern "C" {
        // libdispatch, part of libSystem: the main queue is this object's address.
        static _dispatch_main_q: DispatchQueue;
        fn dispatch_async_f(queue: *const DispatchQueue, context: *mut c_void, work: extern "C" fn(*mut c_void));
    }

    type Job = Box<dyn FnOnce() + Send>;

    extern "C" fn trampoline(context: *mut c_void) {
        // SAFETY: `context` is the box `run` leaked, handed back exactly once.
        let job = unsafe { Box::from_raw(context as *mut Job) };
        // A panic must not unwind into libdispatch (C): it is reported by the panic hook and
        // stops here.
        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(job));
    }

    pub fn run(job: Job) {
        let context = Box::into_raw(Box::new(job)) as *mut c_void;
        // SAFETY: the main queue lives for the whole process; `trampoline` frees `context`.
        unsafe { dispatch_async_f(&raw const _dispatch_main_q, context, trampoline) };
    }
}

/// A managed value, as a command or `Manager::state` gets it.
pub struct State<'r, T: Send + Sync + 'static>(&'r T);

impl<'r, T: Send + Sync + 'static> State<'r, T> {
    pub fn inner(&self) -> &'r T {
        self.0
    }
}

impl<T: Send + Sync + 'static> Deref for State<'_, T> {
    type Target = T;
    fn deref(&self) -> &T {
        self.0
    }
}

impl<T: Send + Sync + 'static> Clone for State<'_, T> {
    fn clone(&self) -> Self {
        *self
    }
}

impl<T: Send + Sync + 'static> Copy for State<'_, T> {}

impl<T: Send + Sync + 'static + fmt::Debug> fmt::Debug for State<'_, T> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_tuple("State").field(self.0).finish()
    }
}

/// Managed state and the app's folders, as in Tauri.
pub trait Manager {
    fn app_handle(&self) -> &AppHandle;

    /// Keep `state` for `state::<T>()`. False (and `state` dropped) when a `T` is managed
    /// already: the first one stays, as in Tauri.
    fn manage<T: Send + Sync + 'static>(&self, state: T) -> bool {
        let mut states = self.app_handle().0.states.write().unwrap_or_else(|p| p.into_inner());
        if states.contains_key(&TypeId::of::<T>()) {
            return false;
        }
        let kept: &'static T = Box::leak(Box::new(state));
        states.insert(TypeId::of::<T>(), kept);
        true
    }

    /// The managed `T`. Panics when there is none, as Tauri does.
    fn state<T: Send + Sync + 'static>(&self) -> State<'_, T> {
        self.try_state::<T>()
            .unwrap_or_else(|| panic!("state() called before manage() for {}", std::any::type_name::<T>()))
    }

    fn try_state<T: Send + Sync + 'static>(&self) -> Option<State<'_, T>> {
        let states = self.app_handle().0.states.read().unwrap_or_else(|p| p.into_inner());
        let kept: &'static (dyn Any + Send + Sync) = *states.get(&TypeId::of::<T>())?;
        kept.downcast_ref::<T>().map(State)
    }

    fn path(&self) -> &PathResolver {
        &self.app_handle().0.paths
    }

    fn package_info(&self) -> &PackageInfo {
        &self.app_handle().0.package
    }
}

impl Manager for AppHandle {
    fn app_handle(&self) -> &AppHandle {
        self
    }
}

/// Events to the UI: the native shell's callback gets each one, on the thread that sends it.
pub trait Emitter {
    fn emit<S: Serialize + Clone>(&self, event: &str, payload: S) -> Result<()>;
}

impl Emitter for AppHandle {
    fn emit<S: Serialize + Clone>(&self, event: &str, payload: S) -> Result<()> {
        let json = serde_json::to_string(&payload).map_err(Error::Json)?;
        (self.0.events)(event, &json);
        Ok(())
    }
}

/// `tauri::async_runtime`: what the commands use to get work off the thread that called them.
/// Here every call already runs on a thread of the native shell's own that waits for the
/// answer, so the work simply runs there.
pub mod async_runtime {
    use std::future::Future;
    use std::pin::Pin;
    use std::sync::Arc;
    use std::task::{Context, Poll, Wake, Waker};

    /// What `spawn_blocking` gives back: awaited, the closure's result, or an error when it
    /// panicked (as Tauri's `JoinHandle` gives).
    pub struct JoinHandle<T>(Option<crate::Result<T>>);

    // Never pinned through: the result is only moved out.
    impl<T> Unpin for JoinHandle<T> {}

    impl<T> Future for JoinHandle<T> {
        type Output = crate::Result<T>;
        fn poll(self: Pin<&mut Self>, _: &mut Context<'_>) -> Poll<Self::Output> {
            Poll::Ready(self.get_mut().0.take().expect("JoinHandle polled after it finished"))
        }
    }

    /// Run `f` now, on this thread.
    pub fn spawn_blocking<F, R>(f: F) -> JoinHandle<R>
    where
        F: FnOnce() -> R + Send + 'static,
        R: Send + 'static,
    {
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(f)).map_err(|p| crate::Error::JoinError(panic_text(&*p)));
        JoinHandle(Some(result))
    }

    pub(crate) fn panic_text(payload: &(dyn std::any::Any + Send)) -> String {
        payload
            .downcast_ref::<&str>()
            .map(|s| s.to_string())
            .or_else(|| payload.downcast_ref::<String>().cloned())
            .unwrap_or_else(|| "panicked".into())
    }

    struct Unpark(std::thread::Thread);

    impl Wake for Unpark {
        fn wake(self: Arc<Self>) {
            self.0.unpark();
        }
    }

    /// Drive `future` to its end on this thread.
    pub fn block_on<F: Future>(future: F) -> F::Output {
        let mut future = std::pin::pin!(future);
        let waker = Waker::from(Arc::new(Unpark(std::thread::current())));
        let mut cx = Context::from_waker(&waker);
        loop {
            if let Poll::Ready(out) = future.as_mut().poll(&mut cx) {
                return out;
            }
            std::thread::park();
        }
    }
}

/// What the macros' output uses. Not part of the API.
#[doc(hidden)]
pub mod __private {
    use serde::de::{DeserializeOwned, Deserializer, Visitor};
    use serde::Serialize;
    pub use serde_json::Value;

    use crate::{AppHandle, Manager, State};

    /// The error JSON for a call that never reached the command: the shape of the engine's
    /// `UserError::Other`, which the UI already words.
    pub fn error(message: impl Into<String>) -> Value {
        serde_json::json!({ "code": "other", "message": message.into() })
    }

    /// One argument of one call.
    pub struct CommandItem<'a> {
        pub app: &'a AppHandle,
        pub command: &'static str,
        /// The argument's JSON key (its name in camelCase).
        pub key: &'static str,
        pub args: &'a Value,
    }

    /// How a command's argument is made: handed over (`AppHandle`, `State`), or read from the
    /// JSON arguments (anything serde can read).
    pub trait CommandArg<'a>: Sized {
        fn from_command(item: CommandItem<'a>) -> Result<Self, Value>;
    }

    impl<'a> CommandArg<'a> for AppHandle {
        fn from_command(item: CommandItem<'a>) -> Result<Self, Value> {
            Ok(item.app.clone())
        }
    }

    impl<'a, T: Send + Sync + 'static> CommandArg<'a> for State<'a, T> {
        fn from_command(item: CommandItem<'a>) -> Result<Self, Value> {
            item.app.try_state::<T>().ok_or_else(|| {
                error(format!("state not managed for field `{}` on command `{}`", item.key, item.command))
            })
        }
    }

    impl<'a, D: DeserializeOwned> CommandArg<'a> for D {
        fn from_command(item: CommandItem<'a>) -> Result<Self, Value> {
            let value = match item.args {
                Value::Object(map) => map.get(item.key),
                Value::Null => None,
                _ => return Err(error(format!("invalid args for command `{}`: not a JSON object", item.command))),
            };
            match value {
                Some(v) => D::deserialize(v)
                    .map_err(|e| error(format!("invalid args `{}` for command `{}`: {e}", item.key, item.command))),
                // As in Tauri: a missing key is `None` for an `Option`, and an error otherwise.
                None => D::deserialize(Missing)
                    .map_err(|_| error(format!("command {} missing required key {}", item.command, item.key))),
            }
        }
    }

    /// A key that isn't there: only an `Option` can be read from it.
    struct Missing;

    impl<'de> Deserializer<'de> for Missing {
        type Error = serde::de::value::Error;

        fn deserialize_any<V: Visitor<'de>>(self, _: V) -> Result<V::Value, Self::Error> {
            Err(serde::de::Error::custom("missing"))
        }

        fn deserialize_option<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value, Self::Error> {
            visitor.visit_none()
        }

        serde::forward_to_deserialize_any! {
            bool i8 i16 i32 i64 i128 u8 u16 u32 u64 u128 f32 f64 char str string bytes byte_buf
            unit unit_struct newtype_struct seq tuple tuple_struct map struct enum identifier
            ignored_any
        }
    }

    fn to_json<T: Serialize>(value: T) -> Result<Value, Value> {
        serde_json::to_value(value).map_err(|e| error(format!("the answer doesn't turn into JSON: {e}")))
    }

    // A command answers with a `Result` or with a plain value, often through a type alias
    // (`CmdResult<T>`), so its syntax can't tell which. The type can: the macro calls
    // `(&ret).__tauri_kind()`, which method lookup finds on `ResultKind` first (no auto-ref
    // needed) when `ret` is a `Result`, and on `SerializeKind` (one auto-ref further) for
    // anything else. Tauri's own macro picks its "kind" tags the same way.

    pub struct ResultTag;
    pub struct SerializeTag;

    pub trait ResultKind {
        #[inline(always)]
        fn __tauri_kind(&self) -> ResultTag {
            ResultTag
        }
    }

    impl<T: Serialize, E: Serialize> ResultKind for Result<T, E> {}

    pub trait SerializeKind {
        #[inline(always)]
        fn __tauri_kind(&self) -> SerializeTag {
            SerializeTag
        }
    }

    impl<T: Serialize + ?Sized> SerializeKind for &T {}

    impl ResultTag {
        /// `Ok(v)` → `Ok(v as JSON)`, `Err(e)` → `Err(e as JSON)`.
        pub fn into_json<T: Serialize, E: Serialize>(self, result: Result<T, E>) -> Result<Value, Value> {
            match result {
                Ok(v) => to_json(v),
                Err(e) => Err(to_json(e).unwrap_or_else(|e| e)),
            }
        }
    }

    impl SerializeTag {
        pub fn into_json<T: Serialize>(self, value: T) -> Result<Value, Value> {
            to_json(value)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};
    use std::sync::Mutex;

    type CmdResult<T> = std::result::Result<T, String>;

    struct Counter(Mutex<u32>);

    #[command]
    fn add(counter: State<'_, Counter>, by_how_much: u32, note: Option<String>) -> u32 {
        let mut c = counter.inner().0.lock().unwrap();
        *c += by_how_much;
        let _ = note;
        *c
    }

    #[command]
    fn checked(value: i64) -> CmdResult<i64> {
        if value < 0 { Err("negative".into()) } else { Ok(value * 2) }
    }

    #[command(async)]
    async fn later(app: AppHandle, name: String) -> std::result::Result<String, String> {
        let version = app.package_info().version.clone();
        async_runtime::spawn_blocking(move || format!("{name} {version}")).await.map_err(|e| e.to_string())
    }

    #[command]
    fn nothing() {}

    fn app(events: Arc<Mutex<Vec<(String, String)>>>) -> AppHandle {
        let package = PackageInfo { name: "Test".into(), version: "1.2.3".into() };
        AppHandle::new(
            package,
            PathResolver::default(),
            Box::new(move |name, payload| events.lock().unwrap().push((name.into(), payload.into()))),
        )
    }

    #[test]
    fn commands_read_arguments_by_camel_case_name_and_answer_in_json() {
        let events = Arc::new(Mutex::new(Vec::new()));
        let app = app(events.clone());
        assert!(app.manage(Counter(Mutex::new(1))));
        assert!(!app.manage(Counter(Mutex::new(100))), "the first one stays");
        let handler = generate_handler![add, checked, later, nothing];
        assert_eq!(handler(&app, "add", json!({ "byHowMuch": 2 })), Some(Ok(json!(3))));
        assert_eq!(handler(&app, "checked", json!({ "value": 4 })), Some(Ok(json!(8))));
        assert_eq!(handler(&app, "checked", json!({ "value": -1 })), Some(Err(json!("negative"))));
        assert_eq!(handler(&app, "later", json!({ "name": "v" })), Some(Ok(json!("v 1.2.3"))));
        assert_eq!(handler(&app, "nothing", Value::Null), Some(Ok(Value::Null)));
        assert_eq!(handler(&app, "missing", json!({})), None);
        let Some(Err(e)) = handler(&app, "add", json!({})) else { panic!() };
        assert_eq!(e["code"], "other");
        assert_eq!(e["message"], "command add missing required key byHowMuch");
        let Some(Err(e)) = handler(&app, "add", json!({ "byHowMuch": "two" })) else { panic!() };
        assert!(e["message"].as_str().unwrap().starts_with("invalid args `byHowMuch` for command `add`"));
        assert_eq!(command_names![add, self::checked], &["add", "checked"]);
        app.emit("tick", json!({ "n": 1 })).unwrap();
        app.emit("bare", ()).unwrap();
        assert_eq!(*events.lock().unwrap(), vec![("tick".into(), r#"{"n":1}"#.into()), ("bare".into(), "null".into())]);
    }

    #[test]
    fn a_panic_in_spawn_blocking_is_an_error() {
        let r = async_runtime::block_on(async_runtime::spawn_blocking(|| -> u32 { panic!("boom") }));
        assert!(matches!(r, Err(Error::JoinError(m)) if m == "boom"));
    }
}
