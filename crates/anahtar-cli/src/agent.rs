//! `anahtar status|read|run`: ask the running, unlocked Anahtar app for a value over its
//! Unix socket (plans/cli-install-and-agent-access.md, "Agent protocol (v1)"). The user
//! approves each read in the app; this side never sees the master password. When an
//! `anahtar unlock` session runs, the same protocol goes to its socket without approval.

use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

pub const EXIT_CODES_HELP: &str = "Exit codes:
  0  ok
  1  error
  2  usage error (bad arguments or reference)
  3  Anahtar app is not running
  4  vault is locked (with --via session: no session is running)
  5  request denied (or not answered within 2 minutes)
  6  item or field not found
  7  reference matches more than one item (use anahtar://<id>/<field>)
  8  another request is waiting for approval
  9  command-line requests are turned off in Anahtar settings

References: anahtar://<folder path>/<title>/<field>, anahtar://<title>/<field>, or
anahtar://<item id>/<field>. Fields: password, username, url, notes, totp.

While a session started by `anahtar unlock` runs, read and run use it without asking;
otherwise they ask the Anahtar app for approval. --via app|session picks one.";

const MASK: &[u8] = b"<concealed by anahtar>";
pub(crate) const FIELDS: [&str; 5] = ["password", "username", "url", "notes", "totp"];
/// Approval may take 120 s in the app; leave room for the vault read after it.
const RESPONSE_TIMEOUT: Duration = Duration::from_secs(150);

#[derive(Debug, Clone, PartialEq)]
pub struct Failure {
    pub kind: String,
    pub message: String,
    pub candidates: Vec<Value>,
}

impl Failure {
    fn new(kind: &str, message: impl Into<String>) -> Self {
        Self {
            kind: kind.to_string(),
            message: message.into(),
            candidates: Vec::new(),
        }
    }

    pub fn exit_code(&self) -> i32 {
        match self.kind.as_str() {
            "usage" => 2,
            "app_not_running" => 3,
            "locked" => 4,
            "denied" => 5,
            "not_found" => 6,
            "ambiguous" => 7,
            "busy" => 8,
            "disabled" => 9,
            _ => 1,
        }
    }

    fn report(&self, json_output: bool) -> i32 {
        if json_output {
            println!(
                "{}",
                json!({"ok": false, "error": {"kind": self.kind, "message": self.message, "candidates": self.candidates}})
            );
        } else {
            eprintln!("anahtar: {}", self.message);
            for candidate in &self.candidates {
                eprintln!(
                    "  anahtar://{}/<field>  ({})",
                    candidate["id"].as_str().unwrap_or(""),
                    candidate["path"].as_str().unwrap_or("")
                );
            }
        }
        self.exit_code()
    }
}

pub(crate) fn failure_json(kind: &str, message: &str) -> Value {
    json!({"v": 1, "ok": false, "error": {"kind": kind, "message": message}})
}

/// Where `read` and `run` get values from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, clap::ValueEnum)]
pub enum Via {
    App,
    Session,
}

pub struct Client {
    pub socket: PathBuf,
    pub app_running: fn() -> bool,
    /// Talks to an `anahtar unlock` session instead of the app.
    pub session: bool,
}

impl Client {
    pub fn from_env() -> Self {
        Self {
            socket: socket_path(),
            app_running,
            session: false,
        }
    }

    pub fn session_from_env() -> Self {
        Self {
            socket: crate::session::socket_path(),
            app_running,
            session: true,
        }
    }

    /// The session when one answers (or is forced), else the app.
    pub fn choose(via: Option<Via>) -> Self {
        let session = Self::session_from_env();
        match via {
            Some(Via::Session) => session,
            Some(Via::App) => Self::from_env(),
            None if UnixStream::connect(&session.socket).is_ok() => session,
            None => Self::from_env(),
        }
    }

    fn connect(&self, wait: Option<f64>) -> Result<UnixStream, Failure> {
        let deadline = Instant::now() + Duration::from_secs_f64(wait.unwrap_or(0.0).max(0.0));
        loop {
            match UnixStream::connect(&self.socket) {
                Ok(stream) => return Ok(stream),
                Err(_) if Instant::now() < deadline => {
                    std::thread::sleep(Duration::from_millis(500))
                }
                Err(_) => return Err(self.missing_socket()),
            }
        }
    }

    fn missing_socket(&self) -> Failure {
        if self.session {
            return Failure::new(
                "locked",
                "No Anahtar session is running. Start one with `anahtar unlock`.",
            );
        }
        if !(self.app_running)() {
            return Failure::new(
                "app_not_running",
                "Anahtar is not running. Open the Anahtar app and unlock your vault.",
            );
        }
        if disabled_marker(&self.socket).exists() {
            return Failure::new(
                "disabled",
                "Command-line requests are turned off in Anahtar settings.",
            );
        }
        Failure::new(
            "locked",
            "Anahtar is locked. Unlock your vault in the app and try again.",
        )
    }

    pub fn request(&self, request: &Value, wait: Option<f64>) -> Result<Value, Failure> {
        let mut stream = self.connect(wait)?;
        let io_error = |error: std::io::Error| {
            Failure::new("error", format!("Could not talk to Anahtar: {error}"))
        };
        stream
            .set_read_timeout(Some(RESPONSE_TIMEOUT))
            .map_err(io_error)?;
        let mut line = request.to_string();
        line.push('\n');
        stream.write_all(line.as_bytes()).map_err(io_error)?;
        let mut response = String::new();
        BufReader::new(stream.take(1 << 20))
            .read_line(&mut response)
            .map_err(io_error)?;
        let response: Value = serde_json::from_str(&response)
            .map_err(|_| Failure::new("error", "Anahtar sent an unreadable response."))?;
        if response["ok"].as_bool() == Some(true) {
            return Ok(response);
        }
        let error = &response["error"];
        Err(Failure {
            kind: error["kind"].as_str().unwrap_or("error").to_string(),
            message: error["message"]
                .as_str()
                .unwrap_or("Anahtar refused the request.")
                .to_string(),
            candidates: error["candidates"].as_array().cloned().unwrap_or_default(),
        })
    }

    pub fn read(
        &self,
        reference: &str,
        purpose: &str,
        wait: Option<f64>,
    ) -> Result<Value, Failure> {
        validate_ref(reference)?;
        self.request(
            &json!({
                "v": 1,
                "op": "read",
                "ref": reference,
                "client": {"name": "anahtar", "version": env!("CARGO_PKG_VERSION"), "purpose": purpose},
            }),
            wait,
        )
    }
}

pub fn socket_path() -> PathBuf {
    if let Some(path) = std::env::var_os("ANAHTAR_AGENT_SOCKET").filter(|path| !path.is_empty()) {
        return PathBuf::from(path);
    }
    let home = std::env::var_os("HOME").unwrap_or_default();
    Path::new(&home).join("Library/Application Support/Anahtar/agent.sock")
}

fn disabled_marker(socket: &Path) -> PathBuf {
    let mut marker = socket.as_os_str().to_owned();
    marker.push(".disabled");
    PathBuf::from(marker)
}

/// Rust has no NSRunningApplication; look for an `Anahtar` executable in the process list.
fn app_running() -> bool {
    Command::new("/bin/ps")
        .args(["-axo", "comm="])
        .output()
        .map(|output| {
            String::from_utf8_lossy(&output.stdout).lines().any(|line| {
                Path::new(line.trim())
                    .file_name()
                    .is_some_and(|name| name == "Anahtar")
            })
        })
        .unwrap_or(false)
}

/// Syntax only; the app resolves the item because it has the entry list.
pub fn validate_ref(reference: &str) -> Result<(), Failure> {
    let usage = || {
        Failure::new(
            "usage",
            format!("Invalid reference {reference:?}. Use anahtar://<folder>/<title>/<field> or anahtar://<id>/<field>; fields: {}.", FIELDS.join(", ")),
        )
    };
    let rest = reference.strip_prefix("anahtar://").ok_or_else(usage)?;
    let segments: Vec<&str> = rest.split('/').collect();
    if segments.len() < 2 || segments.iter().any(|segment| segment.is_empty()) {
        return Err(usage());
    }
    if !FIELDS.contains(segments.last().unwrap()) {
        return Err(usage());
    }
    Ok(())
}

/// Shows the session and the app; 0 when either can serve, else the app's exit code.
pub fn status(app: &Client, session: &Client, json_output: bool, wait: Option<f64>) -> i32 {
    let request = json!({"v": 1, "op": "status"});
    let session_status = session
        .request(&request, None)
        .ok()
        .map(|response| response["session"].clone());
    let app_result = app.request(&request, if session_status.is_some() { None } else { wait });
    if json_output {
        let (app_status, error) = match &app_result {
            Ok(response) => (response["status"].clone(), Value::Null),
            Err(failure) => (
                Value::Null,
                json!({"kind": failure.kind, "message": failure.message}),
            ),
        };
        let mut out = json!({
            "ok": session_status.is_some() || app_result.is_ok(),
            "status": app_status,
            "session": session_status.clone().unwrap_or(Value::Null),
        });
        if !error.is_null() {
            out["error"] = error;
        }
        println!("{out}");
    } else {
        if let Some(session) = &session_status {
            let left = session["expires_at"]
                .as_u64()
                .unwrap_or(0)
                .saturating_sub(crate::session::now_secs());
            println!(
                "Session: {} unlocked, {} left (no approval needed; `anahtar lock` ends it)",
                session["vault"].as_str().unwrap_or("vault"),
                crate::session::format_duration(left)
            );
        }
        match &app_result {
            Ok(response) => {
                let vault = response["status"]["vault"].as_str().unwrap_or("vault");
                println!("Anahtar is unlocked: {vault}");
            }
            Err(failure) if session_status.is_some() => println!("App: {}", failure.message),
            Err(_) => {}
        }
    }
    match app_result {
        _ if session_status.is_some() => 0,
        Ok(_) => 0,
        Err(failure) if json_output => failure.exit_code(),
        Err(failure) => failure.report(false),
    }
}

pub fn read(client: &Client, reference: &str, json_output: bool, wait: Option<f64>) -> i32 {
    match client.read(reference, "read", wait) {
        Ok(response) => {
            if json_output {
                println!(
                    "{}",
                    json!({"ok": true, "value": response["value"], "entry_id": response["entry_id"], "field": response["field"]})
                );
            } else {
                println!("{}", response["value"].as_str().unwrap_or(""));
            }
            0
        }
        Err(failure) => failure.report(json_output),
    }
}

/// Like `read`, but the value goes to the clipboard; a detached helper clears it later.
pub fn copy(
    client: &Client,
    reference: &str,
    clear_after: Option<u64>,
    json_output: bool,
    wait: Option<f64>,
) -> i32 {
    let seconds = match crate::clipboard::clear_delay(clear_after) {
        Ok(seconds) => seconds,
        Err(error) => return Failure::new("usage", error.to_string()).report(json_output),
    };
    let response = match client.read(reference, "copy", wait) {
        Ok(response) => response,
        Err(failure) => return failure.report(json_output),
    };
    let value = response["value"].as_str().unwrap_or("");
    if let Err(error) = crate::clipboard::copy_and_clear_later(value, seconds) {
        return Failure::new("error", format!("could not use the clipboard: {error}"))
            .report(json_output);
    }
    if json_output {
        println!(
            "{}",
            json!({"ok": true, "entry_id": response["entry_id"], "field": response["field"], "clear_after": seconds})
        );
    } else if seconds == 0 {
        println!(
            "Copied {} to the clipboard.",
            response["field"].as_str().unwrap_or("value")
        );
    } else {
        println!(
            "Copied {} to the clipboard; it clears in {seconds} seconds.",
            response["field"].as_str().unwrap_or("value")
        );
    }
    0
}

pub struct RunOptions<'a> {
    pub env: &'a [String],
    pub command: &'a [String],
    pub json_output: bool,
    pub wait: Option<f64>,
    pub no_mask: bool,
}

pub fn run(client: &Client, options: RunOptions) -> i32 {
    let pairs = match parse_env_pairs(options.env) {
        Ok(pairs) => pairs,
        Err(failure) => return failure.report(options.json_output),
    };
    // One read per distinct ref; the first --wait covers unlock, later reads need no wait.
    let mut values: BTreeMap<&str, String> = BTreeMap::new();
    let mut wait = options.wait;
    for (_, reference) in &pairs {
        if values.contains_key(reference.as_str()) {
            continue;
        }
        match client.read(reference, "run", wait.take()) {
            Ok(response) => {
                values.insert(
                    reference,
                    response["value"].as_str().unwrap_or("").to_string(),
                );
            }
            Err(failure) => return failure.report(options.json_output),
        }
    }
    let env: Vec<(String, String)> = pairs
        .iter()
        .map(|(name, reference)| (name.clone(), values[reference.as_str()].clone()))
        .collect();
    let secrets: Vec<String> = if options.no_mask {
        Vec::new()
    } else {
        values.into_values().collect()
    };
    match run_child(
        options.command,
        &env,
        &secrets,
        std::io::stdout(),
        std::io::stderr(),
    ) {
        Ok(code) => code,
        Err(error) => Failure::new(
            "error",
            format!("Could not start {:?}: {error}", options.command[0]),
        )
        .report(options.json_output),
    }
}

fn parse_env_pairs(env: &[String]) -> Result<Vec<(String, String)>, Failure> {
    env.iter()
        .map(|pair| {
            let (name, reference) = pair.split_once('=').ok_or_else(|| {
                Failure::new(
                    "usage",
                    format!("--env needs NAME=anahtar://…, got {pair:?}."),
                )
            })?;
            let valid_name = !name.is_empty()
                && !name.starts_with(|c: char| c.is_ascii_digit())
                && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_');
            if !valid_name {
                return Err(Failure::new(
                    "usage",
                    format!("{name:?} is not a valid environment variable name."),
                ));
            }
            validate_ref(reference)?;
            Ok((name.to_string(), reference.to_string()))
        })
        .collect()
}

/// Spawns the child with `env` set and copies its output through a [`Masker`] unless
/// `secrets` is empty. Returns the child's exit code (128 + signal when killed).
pub fn run_child<O, E>(
    command: &[String],
    env: &[(String, String)],
    secrets: &[String],
    out: O,
    err: E,
) -> std::io::Result<i32>
where
    O: Write + Send + 'static,
    E: Write + Send + 'static,
{
    let mask = !secrets.is_empty();
    let piped = || {
        if mask {
            Stdio::piped()
        } else {
            Stdio::inherit()
        }
    };
    let mut child = Command::new(&command[0])
        .args(&command[1..])
        .envs(env.iter().map(|(name, value)| (name, value)))
        .stdin(Stdio::inherit())
        .stdout(piped())
        .stderr(piped())
        .spawn()?;
    let mut copies = Vec::new();
    if let Some(stdout) = child.stdout.take() {
        copies.push(spawn_masked_copy(stdout, out, secrets));
    }
    if let Some(stderr) = child.stderr.take() {
        copies.push(spawn_masked_copy(stderr, err, secrets));
    }
    let status = child.wait()?;
    for copy in copies {
        let _ = copy.join();
    }
    use std::os::unix::process::ExitStatusExt;
    Ok(status
        .code()
        .unwrap_or_else(|| 128 + status.signal().unwrap_or(0)))
}

fn spawn_masked_copy<R, W>(
    mut reader: R,
    mut writer: W,
    secrets: &[String],
) -> std::thread::JoinHandle<()>
where
    R: Read + Send + 'static,
    W: Write + Send + 'static,
{
    let mut masker = Masker::new(secrets);
    std::thread::spawn(move || {
        let mut chunk = [0u8; 8192];
        loop {
            let read = match reader.read(&mut chunk) {
                Ok(0) | Err(_) => break,
                Ok(read) => read,
            };
            if writer.write_all(&masker.push(&chunk[..read])).is_err() {
                break;
            }
            let _ = writer.flush();
        }
        let _ = writer.write_all(&masker.finish());
        let _ = writer.flush();
    })
}

/// Streaming replace of every secret with `<concealed by anahtar>`. Bytes that could still
/// be the start of a secret are held back until the next chunk, so values split across
/// reads are masked too.
pub struct Masker {
    secrets: Vec<Vec<u8>>,
    pending: Vec<u8>,
}

impl Masker {
    pub fn new(secrets: &[String]) -> Self {
        let mut secrets: Vec<Vec<u8>> = secrets
            .iter()
            .filter(|secret| !secret.is_empty())
            .map(|secret| secret.as_bytes().to_vec())
            .collect();
        secrets.sort_by_key(|secret| std::cmp::Reverse(secret.len()));
        Self {
            secrets,
            pending: Vec::new(),
        }
    }

    pub fn push(&mut self, chunk: &[u8]) -> Vec<u8> {
        self.pending.extend_from_slice(chunk);
        self.drain(false)
    }

    pub fn finish(&mut self) -> Vec<u8> {
        self.drain(true)
    }

    fn drain(&mut self, eof: bool) -> Vec<u8> {
        let buffer = std::mem::take(&mut self.pending);
        let mut out = Vec::with_capacity(buffer.len());
        let mut index = 0;
        while index < buffer.len() {
            let rest = &buffer[index..];
            if !eof
                && self
                    .secrets
                    .iter()
                    .any(|secret| secret.len() > rest.len() && secret.starts_with(rest))
            {
                break; // a secret may continue in the next chunk
            }
            if let Some(secret) = self.secrets.iter().find(|secret| rest.starts_with(secret)) {
                out.extend_from_slice(MASK);
                index += secret.len();
            } else {
                out.push(buffer[index]);
                index += 1;
            }
        }
        self.pending = buffer[index..].to_vec();
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::net::UnixListener;
    use std::sync::{Arc, Mutex};

    /// Answers each connection with the next scripted response and records the requests.
    fn fake_app(dir: &Path, responses: Vec<Value>) -> (Client, Arc<Mutex<Vec<Value>>>) {
        let socket = dir.join("agent.sock");
        let listener = UnixListener::bind(&socket).unwrap();
        let seen = Arc::new(Mutex::new(Vec::new()));
        let recorded = Arc::clone(&seen);
        std::thread::spawn(move || {
            for response in responses {
                let (stream, _) = listener.accept().unwrap();
                let mut line = String::new();
                BufReader::new(&stream).read_line(&mut line).unwrap();
                recorded
                    .lock()
                    .unwrap()
                    .push(serde_json::from_str(&line).unwrap());
                let mut stream = stream;
                writeln!(stream, "{response}").unwrap();
            }
        });
        (client(socket, || true), seen)
    }

    fn client(socket: PathBuf, app_running: fn() -> bool) -> Client {
        Client {
            socket,
            app_running,
            session: false,
        }
    }

    fn error(kind: &str) -> Value {
        json!({"v": 1, "ok": false, "error": {"kind": kind, "message": kind}})
    }

    fn value(value: &str) -> Value {
        json!({"v": 1, "ok": true, "value": value, "entry_id": "id-1", "field": "password"})
    }

    #[test]
    fn status_and_read_round_trip() {
        let dir = tempfile::tempdir().unwrap();
        let (client, seen) = fake_app(
            dir.path(),
            vec![
                json!({"v": 1, "ok": true, "status": {"unlocked": true, "vault": "phase3.kdbx"}}),
                value("github-pass"),
            ],
        );
        let no_session = Client {
            session: true,
            ..client_at(dir.path().join("none.sock"))
        };
        assert_eq!(status(&client, &no_session, true, None), 0);
        let response = client
            .read("anahtar://General/Web/Github Test/password", "read", None)
            .unwrap();
        assert_eq!(response["value"], "github-pass");
        let seen = seen.lock().unwrap();
        assert_eq!(seen[0], json!({"v": 1, "op": "status"}));
        assert_eq!(seen[1]["ref"], "anahtar://General/Web/Github Test/password");
        assert_eq!(seen[1]["client"]["purpose"], "read");
    }

    #[test]
    fn app_errors_map_to_exit_codes() {
        let kinds = [
            "denied",
            "locked",
            "not_found",
            "ambiguous",
            "busy",
            "disabled",
            "bad_request",
        ];
        let dir = tempfile::tempdir().unwrap();
        let (client, _) = fake_app(dir.path(), kinds.iter().map(|kind| error(kind)).collect());
        let codes: Vec<i32> = kinds
            .iter()
            .map(|_| read(&client, "anahtar://Web/GitHub/password", false, None))
            .collect();
        assert_eq!(codes, [5, 4, 6, 7, 8, 9, 1]);
    }

    #[test]
    fn ambiguous_keeps_candidates() {
        let dir = tempfile::tempdir().unwrap();
        let candidates = json!([{"id": "a", "path": "General/Web/Duplicate Title"}, {"id": "b", "path": "General/Email/Duplicate Title"}]);
        let (client, _) = fake_app(
            dir.path(),
            vec![
                json!({"v": 1, "ok": false, "error": {"kind": "ambiguous", "message": "many", "candidates": candidates}}),
            ],
        );
        let failure = client
            .read("anahtar://Duplicate Title/password", "read", None)
            .unwrap_err();
        assert_eq!(failure.exit_code(), 7);
        assert_eq!(failure.candidates.len(), 2);
    }

    fn client_at(socket: PathBuf) -> Client {
        client(socket, || false)
    }

    #[test]
    fn status_is_ok_when_only_the_session_serves() {
        let dir = tempfile::tempdir().unwrap();
        let (session, _) = fake_app(
            dir.path(),
            vec![
                json!({"v": 1, "ok": true, "status": {"unlocked": true, "vault": "v.kdbx"},
                "session": {"vault": "v.kdbx", "expires_at": 4_000_000_000u64}}),
            ],
        );
        let session = Client {
            session: true,
            ..session
        };
        let app = client_at(dir.path().join("app.sock"));
        assert_eq!(status(&app, &session, true, None), 0);
        let none = Client {
            session: true,
            ..client_at(dir.path().join("none.sock"))
        };
        assert_eq!(status(&app, &none, true, None), 3);
        // A forced but missing session is "locked" with a hint to unlock.
        let failure = none.request(&json!({}), None).unwrap_err();
        assert_eq!(failure.exit_code(), 4);
        assert!(failure.message.contains("anahtar unlock"));
    }

    #[test]
    fn missing_socket_depends_on_app_and_setting() {
        let dir = tempfile::tempdir().unwrap();
        let socket = dir.path().join("agent.sock");
        let not_running = client(socket.clone(), || false);
        assert_eq!(
            not_running
                .request(&json!({}), None)
                .unwrap_err()
                .exit_code(),
            3
        );
        let locked = client(socket.clone(), || true);
        assert_eq!(locked.request(&json!({}), None).unwrap_err().exit_code(), 4);
        std::fs::write(disabled_marker(&socket), b"").unwrap();
        assert_eq!(locked.request(&json!({}), None).unwrap_err().exit_code(), 9);
        assert_eq!(
            not_running
                .request(&json!({}), None)
                .unwrap_err()
                .exit_code(),
            3
        );
    }

    #[test]
    fn wait_polls_until_the_socket_appears() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().to_path_buf();
        let started = Instant::now();
        let server = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(700));
            fake_app(&path, vec![value("late")])
        });
        let waiting = client(dir.path().join("agent.sock"), || true);
        let response = waiting
            .read("anahtar://Web/GitHub/password", "read", Some(5.0))
            .unwrap();
        assert_eq!(response["value"], "late");
        assert!(started.elapsed() >= Duration::from_millis(700));
        drop(server.join());
    }

    #[test]
    fn refs_are_validated_before_connecting() {
        for good in [
            "anahtar://Web/GitHub/password",
            "anahtar://GitHub/totp",
            "anahtar://3f2504e0-4f89-11d3-9a0c-0305e82c3301/url",
        ] {
            assert!(validate_ref(good).is_ok(), "{good}");
        }
        for bad in [
            "",
            "anahtar://",
            "anahtar://password",
            "anahtar://Web/GitHub/secret",
            "https://a/password",
            "anahtar://Web//password",
        ] {
            assert_eq!(validate_ref(bad).unwrap_err().exit_code(), 2, "{bad}");
        }
        let dir = tempfile::tempdir().unwrap();
        let offline = client(dir.path().join("agent.sock"), || false);
        assert_eq!(read(&offline, "nope", false, None), 2);
        let bad_env = ["1BAD=anahtar://Web/GitHub/password".to_string()];
        let command = ["true".to_string()];
        let options = RunOptions {
            env: &bad_env,
            command: &command,
            json_output: false,
            wait: None,
            no_mask: false,
        };
        assert_eq!(run(&offline, options), 2);
    }

    #[test]
    fn masker_handles_split_and_overlapping_secrets() {
        let secrets = vec!["github-pass".to_string(), "git".to_string(), String::new()];
        let input = b"token=github-pass; short=git; gi";
        let mut whole = Masker::new(&secrets);
        let mut expected = whole.push(input);
        expected.extend(whole.finish());
        assert_eq!(
            String::from_utf8(expected.clone()).unwrap(),
            "token=<concealed by anahtar>; short=<concealed by anahtar>; gi"
        );
        let mut split = Masker::new(&secrets);
        let mut output = Vec::new();
        for byte in input {
            output.extend(split.push(std::slice::from_ref(byte)));
        }
        output.extend(split.finish());
        assert_eq!(output, expected);
    }

    #[derive(Clone, Default)]
    struct Sink(Arc<Mutex<Vec<u8>>>);

    impl Write for Sink {
        fn write(&mut self, data: &[u8]) -> std::io::Result<usize> {
            self.0.lock().unwrap().extend_from_slice(data);
            Ok(data.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    #[test]
    fn run_child_masks_output_and_returns_exit_code() {
        let out = Sink::default();
        let err = Sink::default();
        let command: Vec<String> = [
            "/bin/sh",
            "-c",
            "printf 'got %s\\n' \"$TOKEN\"; printf '%s' \"$TOKEN\" >&2; exit 3",
        ]
        .iter()
        .map(|part| part.to_string())
        .collect();
        let env = [("TOKEN".to_string(), "github-pass".to_string())];
        let code = run_child(
            &command,
            &env,
            &["github-pass".to_string()],
            out.clone(),
            err.clone(),
        )
        .unwrap();
        assert_eq!(code, 3);
        assert_eq!(
            String::from_utf8(out.0.lock().unwrap().clone()).unwrap(),
            "got <concealed by anahtar>\n"
        );
        assert_eq!(
            String::from_utf8(err.0.lock().unwrap().clone()).unwrap(),
            "<concealed by anahtar>"
        );
    }

    #[test]
    fn run_fetches_each_ref_once() {
        let dir = tempfile::tempdir().unwrap();
        let (client, seen) = fake_app(dir.path(), vec![value("v1"), value("v2")]);
        let env: Vec<String> = [
            "A=anahtar://Web/GitHub/password",
            "B=anahtar://Web/GitHub/password",
            "C=anahtar://Web/GitHub/username",
        ]
        .iter()
        .map(|pair| pair.to_string())
        .collect();
        let command: Vec<String> = [
            "/bin/sh",
            "-c",
            "test \"$A\" = v1 && test \"$B\" = v1 && test \"$C\" = v2",
        ]
        .iter()
        .map(|part| part.to_string())
        .collect();
        let options = RunOptions {
            env: &env,
            command: &command,
            json_output: false,
            wait: None,
            no_mask: false,
        };
        assert_eq!(run(&client, options), 0);
        assert_eq!(seen.lock().unwrap().len(), 2);
        assert!(seen
            .lock()
            .unwrap()
            .iter()
            .all(|request| request["client"]["purpose"] == "run"));
    }

    #[test]
    fn run_stops_before_spawning_when_denied() {
        let dir = tempfile::tempdir().unwrap();
        let marker = dir.path().join("spawned");
        let (client, _) = fake_app(dir.path(), vec![error("denied")]);
        let env = ["A=anahtar://Web/GitHub/password".to_string()];
        let command: Vec<String> =
            ["/usr/bin/touch".to_string(), marker.display().to_string()].to_vec();
        let options = RunOptions {
            env: &env,
            command: &command,
            json_output: false,
            wait: None,
            no_mask: false,
        };
        assert_eq!(run(&client, options), 5);
        assert!(!marker.exists());
    }
}
