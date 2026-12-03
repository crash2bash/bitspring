//! The three native methods of `dev.local.hifi.core.Native`, and the way back for events.
//!
//! Nothing here may unwind into Java: every entry point runs its work under `catch_unwind`
//! and turns whatever went wrong into a `CoreException` (a Rust panic crossing JNI would abort
//! the process). This is for the glue's own panics: a command that panics is caught in the
//! command layer (`native::invoke`), which then ends the process on purpose, because a lock the
//! command held would stay poisoned.

use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::PathBuf;
use std::sync::OnceLock;

use bitspring_native::native;
use hifi_engine::UserError;
use jni::JNIEnv;
use jni::JavaVM;
use jni::objects::{GlobalRef, JByteArray, JClass, JObject, JStaticMethodID, JString, JValue};
use jni::signature::{Primitive, ReturnType};
use jni::sys::jbyteArray;

const NATIVE: &str = "dev/local/hifi/core/Native";
const CORE_EXCEPTION: &str = "dev/local/hifi/core/CoreException";

/// An error as the UI gets every other one: `{"code":"other","message":...}`.
fn other(message: impl std::fmt::Display) -> String {
    serde_json::to_string(&UserError::other(message)).unwrap_or_default()
}

/// Throw `CoreException(error)` to the Java caller, unless a Java exception is already on its
/// way there (an OutOfMemoryError from a JNI call says more than anything we'd make of it).
fn throw(env: &mut JNIEnv, error: &str) {
    if env.exception_check().unwrap_or(true) {
        return;
    }
    let _ = env.throw_new(CORE_EXCEPTION, error);
}

/// A Java string as Rust's, or None for null.
fn string(env: &mut JNIEnv, s: &JString) -> Result<Option<String>, String> {
    if s.is_null() {
        return Ok(None);
    }
    env.get_string(s).map(|s| Some(s.into())).map_err(|e| other(format!("a string from Java: {e}")))
}

fn required(env: &mut JNIEnv, s: &JString, what: &str) -> Result<String, String> {
    string(env, s)?.ok_or_else(|| other(format!("{what} is missing")))
}

// ---------------------------------------------------------------------------------------------
// Events
// ---------------------------------------------------------------------------------------------

/// What a Rust thread needs to call `Native.onEvent`, found once in `start`: a thread Java
/// didn't create can't find app classes by name (its `FindClass` asks the system's class
/// loader), so the class is kept here as a global reference.
struct Events {
    vm: JavaVM,
    class: GlobalRef,
    on_event: JStaticMethodID,
}

static EVENTS: OnceLock<Events> = OnceLock::new();

/// Hand one event to `Native.onEvent(name, payload)`, on whatever thread the core sends it
/// from. The thread is attached to the VM for good on its first event (the queue thread and
/// the scanner send many; attaching and detaching each time would cost more than the call).
/// No lock of ours is held here, and a Kotlin exception is cleared so it can't land on a Rust
/// thread's next JNI call.
fn deliver(name: &str, payload: &str) {
    let Some(events) = EVENTS.get() else { return };
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let Ok(mut env) = events.vm.attach_current_thread_permanently() else { return };
        // A frame of our own: a thread that never returns to Java never frees its locals.
        let _ = env.with_local_frame(4, |env| -> jni::errors::Result<()> {
            let name = env.new_string(name)?;
            let payload = env.new_string(payload)?;
            let class = <&JClass>::from(events.class.as_obj());
            // SAFETY: the method id is `onEvent` of this very class, looked up with the
            // signature `(Ljava/lang/String;Ljava/lang/String;)V`, and these are its arguments.
            unsafe {
                env.call_static_method_unchecked(
                    class,
                    events.on_event,
                    ReturnType::Primitive(Primitive::Void),
                    &[JValue::Object(&name).as_jni(), JValue::Object(&payload).as_jni()],
                )
            }?;
            Ok(())
        });
        if env.exception_check().unwrap_or(false) {
            let _ = env.exception_describe();
            let _ = env.exception_clear();
        }
    }));
}

// ---------------------------------------------------------------------------------------------
// Start
// ---------------------------------------------------------------------------------------------

/// The app's Context, held for the life of the process: `ndk-context` hands it to the engine
/// (AAudio, the USB driver) and to android_media.rs (media notification, folder picker) and
/// never gives it back.
static CONTEXT: OnceLock<GlobalRef> = OnceLock::new();

/// What Tauri's Android runtime did before the app's code ran: tell `ndk-context` where the VM
/// and the app's Context are. The Application, not the Context Kotlin passed: an Activity held
/// for good would leak, and die with its screen. Once per process (`ndk-context` allows no
/// second time); later calls find it done.
fn init_android_context(env: &mut JNIEnv, context: &JObject) -> Result<(), String> {
    if CONTEXT.get().is_some() {
        return Ok(());
    }
    if context.is_null() {
        return Err(other("the Context is missing"));
    }
    let app = env
        .call_method(context, "getApplicationContext", "()Landroid/content/Context;", &[])
        .and_then(|v| v.l())
        .map_err(|e| other(format!("getApplicationContext: {e}")))?;
    // (An app under test may have no Application object: the Context it was given will do.)
    let app = if app.is_null() { context } else { &app };
    let global = env.new_global_ref(app).map_err(|e| other(format!("a reference to the Context: {e}")))?;
    let vm = env.get_java_vm().map_err(|e| other(format!("the Java VM: {e}")))?;
    // `start` is called once, from one thread; a race between two first calls would still
    // only let one of them through here.
    if CONTEXT.set(global).is_ok() {
        let context = CONTEXT.get().map(|g| g.as_obj().as_raw()).unwrap_or(std::ptr::null_mut());
        // SAFETY: the VM pointer is the process's own, and the Context is a global reference
        // that is never deleted (it lives in CONTEXT until the process ends). This runs before
        // anything reads the context: the core is started after it.
        unsafe { ndk_context::initialize_android_context(vm.get_java_vm_pointer().cast(), context.cast()) };
    }
    Ok(())
}

/// Find `Native.onEvent` while on a thread Java made (its class loader sees the app's classes).
fn init_events(env: &mut JNIEnv) -> Result<(), String> {
    if EVENTS.get().is_some() {
        return Ok(());
    }
    let class = env.find_class(NATIVE).map_err(|e| other(format!("{NATIVE}: {e}")))?;
    let on_event = env
        .get_static_method_id(&class, "onEvent", "(Ljava/lang/String;Ljava/lang/String;)V")
        .map_err(|e| other(format!("{NATIVE}.onEvent: {e}")))?;
    let class = env.new_global_ref(&class).map_err(|e| other(format!("a reference to {NATIVE}: {e}")))?;
    let vm = env.get_java_vm().map_err(|e| other(format!("the Java VM: {e}")))?;
    let _ = EVENTS.set(Events { vm, class, on_event });
    Ok(())
}

#[allow(clippy::too_many_arguments)]
fn start(
    env: &mut JNIEnv,
    context: &JObject,
    data_dir: &JString,
    cache_dir: &JString,
    local_data_dir: &JString,
    document_dir: &JString,
    download_dir: &JString,
    version: &JString,
) -> Result<(), String> {
    let config = native::Config {
        data_dir: PathBuf::from(required(env, data_dir, "dataDir")?),
        cache_dir: PathBuf::from(required(env, cache_dir, "cacheDir")?),
        local_data_dir: PathBuf::from(required(env, local_data_dir, "localDataDir")?),
        document_dir: string(env, document_dir)?.map(PathBuf::from),
        download_dir: string(env, download_dir)?.map(PathBuf::from),
        version: required(env, version, "version")?,
    };
    init_android_context(env, context)?;
    // Before the core starts: start-up already sends events.
    init_events(env)?;
    native::start(config, Box::new(deliver))
}

/// `Native.start(context, dataDir, cacheDir, localDataDir, documentDir?, downloadDir?, version)`.
#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub extern "system" fn Java_dev_local_hifi_core_Native_start<'l>(
    mut env: JNIEnv<'l>,
    _class: JClass<'l>,
    context: JObject<'l>,
    data_dir: JString<'l>,
    cache_dir: JString<'l>,
    local_data_dir: JString<'l>,
    document_dir: JString<'l>,
    download_dir: JString<'l>,
    version: JString<'l>,
) {
    let result = catch_unwind(AssertUnwindSafe(|| {
        start(&mut env, &context, &data_dir, &cache_dir, &local_data_dir, &document_dir, &download_dir, &version)
    }));
    match result {
        Ok(Ok(())) => {}
        Ok(Err(error)) => throw(&mut env, &error),
        Err(_) => throw(&mut env, &other("the core failed to start")),
    }
}

// ---------------------------------------------------------------------------------------------
// Invoke, shut down
// ---------------------------------------------------------------------------------------------

/// `Native.invoke(command, argsJson): ByteArray`: the answer as UTF-8 JSON. Bytes, not a Java
/// string: a library answer runs to megabytes, and Java's modified UTF-8 makes every emoji in a
/// title a slow special case. Called from many threads at once; each call is on its own.
#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_local_hifi_core_Native_invoke<'l>(
    mut env: JNIEnv<'l>,
    _class: JClass<'l>,
    command: JString<'l>,
    args_json: JString<'l>,
) -> jbyteArray {
    let result = catch_unwind(AssertUnwindSafe(|| -> Result<JByteArray<'l>, String> {
        let command = required(&mut env, &command, "the command")?;
        let args = string(&mut env, &args_json)?.unwrap_or_default();
        let answer = native::invoke(&command, &args)?;
        env.byte_array_from_slice(answer.as_bytes()).map_err(|e| other(format!("the answer of {command}: {e}")))
    }));
    match result {
        Ok(Ok(bytes)) => bytes.into_raw(),
        Ok(Err(error)) => {
            throw(&mut env, &error);
            std::ptr::null_mut()
        }
        Err(_) => {
            throw(&mut env, &other("the call failed"));
            std::ptr::null_mut()
        }
    }
}

/// `Native.shutdown()`: the process is ending; the DAC goes back to the system.
#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_local_hifi_core_Native_shutdown<'l>(_env: JNIEnv<'l>, _class: JClass<'l>) {
    let _ = catch_unwind(native::shutdown);
}
