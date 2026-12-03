//! Start the core on a data folder, run one command and print its answer: real JSON for the
//! native UI's contract tests, and a quick look at what a command says.
//!
//! ```text
//! cargo run -p bitspring-native --example invoke -- <data_dir> <command> ['<json args>']
//! cargo run -p bitspring-native --example invoke -- /tmp/bs library_add_folder '{"path":"/music"}'
//! ```
//!
//! The answer goes to stdout (pretty JSON); an error goes there too, as the UI would get it,
//! and the exit code is then 1. Events sent meanwhile go to stderr. The folder keeps what the
//! commands save (settings, library index, playlists): the same folder again carries on from
//! there. A command that plays (play_file, channel_test, abx_start) plays for real.

use std::path::PathBuf;
use std::process::ExitCode;

use bitspring_native::native::{self, Config};

fn main() -> ExitCode {
    let mut args = std::env::args().skip(1);
    let (Some(dir), Some(command)) = (args.next(), args.next()) else {
        eprintln!("usage: invoke <data_dir> <command> ['<json args>']");
        return ExitCode::from(2);
    };
    let json = args.next().unwrap_or_default();
    let dir = std::path::absolute(PathBuf::from(dir)).expect("a usable folder");
    let config = Config {
        data_dir: dir.clone(),
        cache_dir: dir.join("cache"),
        local_data_dir: dir.join("local"),
        document_dir: Some(dir.join("documents")),
        download_dir: Some(dir.join("downloads")),
        version: env!("CARGO_PKG_VERSION").into(),
    };
    if let Err(e) = native::start(config, Box::new(|name, payload| eprintln!("event {name} {payload}"))) {
        eprintln!("the core didn't start: {e}");
        return ExitCode::FAILURE;
    }
    let answer = native::invoke(&command, &json);
    let (text, code) = match answer {
        Ok(a) => (a, ExitCode::SUCCESS),
        Err(e) => (e, ExitCode::FAILURE),
    };
    let pretty = serde_json::from_str::<serde_json::Value>(&text).and_then(|v| serde_json::to_string_pretty(&v)).unwrap_or(text);
    println!("{pretty}");
    native::shutdown();
    code
}
