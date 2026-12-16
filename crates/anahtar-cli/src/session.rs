//! `anahtar unlock|lock` and the session process (plans/cli-install-and-agent-access.md,
//! "Phase 2"). The session holds the opened vault and answers the agent protocol v1 on
//! its own socket without approval, until it expires or is locked.

use crate::agent::{failure_json, FIELDS};
use anahtar_core::{
    audit_database, list_entries, list_groups, open_database_with_credentials,
    recycle_bin_group_id, search_entries, show_entry_by_selector, totp_code_by_selector,
    EntrySelector, VaultCredentials,
};
use anyhow::{Context, Result};
use keepass::Database;
use serde_json::{json, Value};
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::fs::{DirBuilderExt, MetadataExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use zeroize::Zeroize;

const MAX_REQUEST: u64 = 16 * 1024;
const REQUEST_TIMEOUT: Duration = Duration::from_secs(10);
/// Test-only: session length in seconds, so expiry can be checked without waiting 15 minutes.
pub const TEST_TTL_ENV: &str = "ANAHTAR_SESSION_TTL_SECS_FOR_TESTS";

static STOP: AtomicBool = AtomicBool::new(false);

pub fn socket_path() -> PathBuf {
    if let Some(path) = std::env::var_os("ANAHTAR_SESSION_SOCKET").filter(|path| !path.is_empty()) {
        return PathBuf::from(path);
    }
    crate::config::config_path()
        .map(|path| path.with_file_name("session.sock"))
        .unwrap_or_default()
}

pub fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|elapsed| elapsed.as_secs())
        .unwrap_or(0)
}

/// Zeroes the master password when dropped.
struct Credentials(VaultCredentials);

impl Drop for Credentials {
    fn drop(&mut self) {
        self.0.password.zeroize();
    }
}

// MARK: - unlock / lock

pub fn unlock(vault: &Path, key_file: Option<PathBuf>, ttl_secs: u64) -> Result<()> {
    let vault = vault
        .canonicalize()
        .with_context(|| format!("vault not found: {}", vault.display()))?;
    let credentials = Credentials(VaultCredentials {
        password: crate::prompts::prompt_password()?,
        key_file,
    });
    drop(open_database_with_credentials(&vault, &credentials.0)?);

    let socket = std::path::absolute(socket_path())?;
    let replaced = lock_session(&socket);
    let expires_at = now_secs() + ttl_secs;
    let mut command = Command::new(std::env::current_exe()?);
    command
        .arg("session-serve")
        .arg("--vault")
        .arg(&vault)
        .arg("--expires-at")
        .arg(expires_at.to_string())
        .arg("--socket")
        .arg(&socket)
        .current_dir("/")
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    if let Some(key_file) = &credentials.0.key_file {
        command.arg("--key-file").arg(key_file);
    }
    // SAFETY: setsid and fcntl are async-signal-safe. Detach from this terminal, and keep
    // descriptors inherited from our caller (say, a `$(...)` pipe) out of the session.
    unsafe {
        command.pre_exec(|| {
            libc::setsid();
            for fd in 3..libc::getdtablesize().min(65_536) {
                libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC);
            }
            Ok(())
        });
    }
    let mut child = command.spawn().context("start the session process")?;
    // The password goes over a pipe, never argv or the environment.
    child
        .stdin
        .take()
        .context("session stdin")?
        .write_all(credentials.0.password.as_bytes())?;
    drop(credentials);

    let deadline = Instant::now() + Duration::from_secs(60);
    while request(&socket, &json!({"v": 1, "op": "status"})).is_err() {
        if let Some(status) = child.try_wait()? {
            anyhow::bail!("the session could not start ({status})");
        }
        if Instant::now() > deadline {
            anyhow::bail!("the session did not start within 60 seconds");
        }
        std::thread::sleep(Duration::from_millis(100));
    }

    if replaced {
        println!("Ended the previous session.");
    }
    println!(
        "Unlocked {} until {} ({} from now).",
        vault_name(&vault),
        local_time(expires_at),
        format_duration(ttl_secs)
    );
    println!(
        "Until then any program running as you can read items from this vault without asking. Run `anahtar lock` when you are done."
    );
    Ok(())
}

pub fn lock() -> Result<()> {
    if lock_session(&socket_path()) {
        println!("Session ended.");
    } else {
        println!("No session was running.");
    }
    Ok(())
}

fn lock_session(socket: &Path) -> bool {
    request(socket, &json!({"v": 1, "op": "lock"})).is_ok_and(|response| response["ok"] == true)
}

fn request(socket: &Path, request: &Value) -> std::io::Result<Value> {
    let mut stream = UnixStream::connect(socket)?;
    stream.set_read_timeout(Some(REQUEST_TIMEOUT))?;
    writeln!(stream, "{request}")?;
    let mut line = String::new();
    BufReader::new(stream.take(64 << 20)).read_line(&mut line)?;
    serde_json::from_str(&line).map_err(std::io::Error::other)
}

/// The read-only vault commands (list, search, show, groups, audit, totp) ask the session
/// first. None when no session is open for this vault: the caller asks for the password.
pub fn query<T: serde::de::DeserializeOwned>(vault: &Path, query: Value) -> Result<Option<T>> {
    let Ok(vault) = vault.canonicalize() else {
        return Ok(None);
    };
    let mut query = query;
    query["v"] = json!(1);
    query["op"] = json!("query");
    query["vault"] = json!(vault);
    let Ok(response) = request(&socket_path(), &query) else {
        return Ok(None);
    };
    if response["ok"] == true {
        return Ok(Some(serde_json::from_value(response["result"].clone())?));
    }
    match response["error"]["kind"].as_str() {
        // Another vault's session, or a session started by an older anahtar.
        Some("wrong_vault" | "bad_request") => Ok(None),
        _ => anyhow::bail!(
            "{}",
            response["error"]["message"]
                .as_str()
                .unwrap_or("session error")
        ),
    }
}

fn vault_name(vault: &Path) -> String {
    vault
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_default()
}

pub fn format_duration(secs: u64) -> String {
    let minutes = secs.div_ceil(60);
    match (minutes / 60, minutes % 60) {
        (0, m) => format!("{m}m"),
        (h, 0) => format!("{h}h"),
        (h, m) => format!("{h}h {m}m"),
    }
}

fn local_time(unix: u64) -> String {
    let time = unix as libc::time_t;
    // SAFETY: localtime_r writes only into `tm`.
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    if unsafe { libc::localtime_r(&time, &mut tm) }.is_null() {
        return format!("{unix} (unix time)");
    }
    format!("{:02}:{:02}", tm.tm_hour, tm.tm_min)
}

// MARK: - session process

extern "C" fn on_signal(_: libc::c_int) {
    STOP.store(true, Ordering::SeqCst);
}

/// Hidden `session-serve`: reads the password from stdin, opens the vault, serves.
pub fn serve_main(
    vault: PathBuf,
    key_file: Option<PathBuf>,
    expires_at: u64,
    socket: &Path,
) -> Result<()> {
    let mut password = Vec::new();
    std::io::stdin().read_to_end(&mut password)?;
    let password = String::from_utf8(password).map_err(|error| {
        error.into_bytes().zeroize();
        anyhow::anyhow!("password is not UTF-8")
    })?;
    let credentials = Credentials(VaultCredentials { password, key_file });
    // SAFETY: the handler only stores to an atomic.
    unsafe {
        let handler = on_signal as extern "C" fn(libc::c_int) as libc::sighandler_t;
        libc::signal(libc::SIGTERM, handler);
        libc::signal(libc::SIGINT, handler);
        libc::signal(libc::SIGHUP, libc::SIG_IGN);
    }
    let mut session = Session::open(vault, credentials, expires_at)?;
    serve(socket, &mut session)
}

fn reopen_failed() -> (Value, bool) {
    (
        failure_json(
            "locked",
            "The vault could not be reopened, so the session ended. Run `anahtar unlock`.",
        ),
        true,
    )
}

struct Session {
    vault: PathBuf,
    credentials: Credentials,
    db: Database,
    stamp: Option<(SystemTime, u64)>,
    expires_at: u64,
}

fn file_stamp(path: &Path) -> Option<(SystemTime, u64)> {
    let metadata = fs::metadata(path).ok()?;
    Some((metadata.modified().ok()?, metadata.len()))
}

impl Session {
    fn open(vault: PathBuf, credentials: Credentials, expires_at: u64) -> Result<Self> {
        let stamp = file_stamp(&vault);
        let db = open_database_with_credentials(&vault, &credentials.0)?;
        Ok(Self {
            vault,
            credentials,
            db,
            stamp,
            expires_at,
        })
    }

    /// Reopens the vault when its file changed (for example after an `anahtar edit`).
    fn refresh(&mut self) -> Result<()> {
        let stamp = file_stamp(&self.vault);
        if stamp != self.stamp {
            self.db = open_database_with_credentials(&self.vault, &self.credentials.0)?;
            self.stamp = stamp;
        }
        Ok(())
    }

    /// Returns the response and whether the session must end.
    fn handle(&mut self, request: &Value) -> (Value, bool) {
        match request["op"].as_str() {
            Some("status") => {
                let vault = vault_name(&self.vault);
                (
                    json!({"v": 1, "ok": true,
                        "status": {"unlocked": true, "vault": vault},
                        "session": {"vault": vault, "expires_at": self.expires_at}}),
                    false,
                )
            }
            Some("lock") => (json!({"v": 1, "ok": true}), true),
            Some("read") => {
                if self.refresh().is_err() {
                    return reopen_failed();
                }
                (self.read(request["ref"].as_str().unwrap_or("")), false)
            }
            Some("query") => {
                if request["vault"].as_str().map(Path::new) != Some(self.vault.as_path()) {
                    return (
                        failure_json("wrong_vault", "The session is for another vault."),
                        false,
                    );
                }
                if self.refresh().is_err() {
                    return reopen_failed();
                }
                (self.query(request), false)
            }
            _ => (failure_json("bad_request", "Unknown operation."), false),
        }
    }

    fn query(&self, request: &Value) -> Value {
        let selector = || {
            serde_json::from_value::<EntrySelector>(request["selector"].clone())
                .map_err(|error| error.to_string())
        };
        let result = match request["query"].as_str() {
            Some("list") => Ok(json!(list_entries(&self.db))),
            Some("search") => Ok(json!(search_entries(
                &self.db,
                request["q"].as_str().unwrap_or("")
            ))),
            Some("groups") => Ok(json!(list_groups(&self.db))),
            Some("audit") => Ok(json!(audit_database(&self.db))),
            Some("show") => selector().and_then(|selector| {
                show_entry_by_selector(&self.db, &selector, request["reveal"] == true)
                    .map(|detail| json!(detail))
                    .map_err(|error| error.to_string())
            }),
            Some("totp") => selector().and_then(|selector| {
                totp_code_by_selector(&self.db, &selector)
                    .map(|code| json!(code))
                    .map_err(|error| error.to_string())
            }),
            _ => return failure_json("bad_request", "Unknown query."),
        };
        match result {
            Ok(result) => json!({"v": 1, "ok": true, "result": result}),
            Err(message) => failure_json("error", &message),
        }
    }

    fn read(&self, raw: &str) -> Value {
        let Some((target, field)) = parse_ref(raw) else {
            return failure_json(
                "bad_request",
                "Invalid reference. Use anahtar://<folder>/<title>/<field> or anahtar://<id>/<field>.",
            );
        };
        let by_id = matches!(target, Target::Id(_));
        let id = match resolve(&target, &records(&self.db, by_id)) {
            Resolution::Found(id) => id,
            Resolution::NotFound => {
                return failure_json("not_found", &format!("No item matches {raw}."))
            }
            Resolution::Ambiguous(candidates) => {
                let mut failure =
                    failure_json("ambiguous", "More than one item matches; use an id.");
                failure["error"]["candidates"] = candidates;
                return failure;
            }
        };
        match field_value(&self.db, &id, field) {
            Some(value) if !value.is_empty() => {
                json!({"v": 1, "ok": true, "value": value, "entry_id": id, "field": field})
            }
            _ => failure_json("not_found", &format!("The item has no {field}.")),
        }
    }
}

fn field_value(db: &Database, id: &str, field: &str) -> Option<String> {
    let selector = EntrySelector::Id(id.to_string());
    if field == "totp" {
        return totp_code_by_selector(db, &selector)
            .ok()
            .map(|code| code.code);
    }
    let detail = show_entry_by_selector(db, &selector, field == "password").ok()?;
    match field {
        "password" => detail.password,
        "username" => detail.username,
        "url" => detail.url,
        _ => detail.notes,
    }
}

/// Binds the socket with 0600 inside a 0700 directory, replacing a stale file.
fn bind(socket: &Path) -> Result<UnixListener> {
    if let Some(dir) = socket.parent() {
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(dir)?;
        if std::env::var_os("ANAHTAR_SESSION_SOCKET").is_none() {
            fs::set_permissions(dir, fs::Permissions::from_mode(0o700))?;
        }
    }
    let _ = fs::remove_file(socket);
    // SAFETY: umask only changes this process's file creation mask.
    let previous = unsafe { libc::umask(0o077) };
    let listener = UnixListener::bind(socket);
    unsafe { libc::umask(previous) };
    let listener = listener.with_context(|| format!("bind {}", socket.display()))?;
    fs::set_permissions(socket, fs::Permissions::from_mode(0o600))?;
    Ok(listener)
}

/// Removes the socket on exit, unless a newer session has already bound the same path.
struct SocketFile {
    path: PathBuf,
    inode: u64,
}

impl SocketFile {
    fn remove(&self) {
        if fs::symlink_metadata(&self.path).is_ok_and(|metadata| metadata.ino() == self.inode) {
            let _ = fs::remove_file(&self.path);
        }
    }
}

impl Drop for SocketFile {
    fn drop(&mut self) {
        self.remove();
    }
}

fn serve(socket: &Path, session: &mut Session) -> Result<()> {
    let listener = bind(socket)?;
    let socket_file = SocketFile {
        path: socket.to_path_buf(),
        inode: fs::symlink_metadata(socket)?.ino(),
    };
    listener.set_nonblocking(true)?;
    // shortcut: polls every 250 ms for expiry and signals; use kqueue if wakeups matter.
    while !STOP.load(Ordering::SeqCst) && now_secs() < session.expires_at {
        let stream = match listener.accept() {
            Ok((stream, _)) => stream,
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                std::thread::sleep(Duration::from_millis(250));
                continue;
            }
            Err(error) => return Err(error.into()),
        };
        let Some((response, stop)) = answer(&stream, session) else {
            continue;
        };
        if stop {
            // Remove before replying so a replacing `unlock` never races our cleanup.
            socket_file.remove();
        }
        let mut stream = stream;
        let _ = writeln!(stream, "{response}");
        if stop {
            break;
        }
    }
    Ok(())
}

/// Reads one request; `None` for other users' connections and empty probes.
fn answer(stream: &UnixStream, session: &mut Session) -> Option<(Value, bool)> {
    stream.set_nonblocking(false).ok()?;
    // SAFETY: geteuid has no preconditions.
    if !peer_allowed(peer_uid(stream), unsafe { libc::geteuid() }) {
        return None;
    }
    stream.set_read_timeout(Some(REQUEST_TIMEOUT)).ok()?;
    stream.set_write_timeout(Some(REQUEST_TIMEOUT)).ok()?;
    let mut line = String::new();
    BufReader::new(stream.take(MAX_REQUEST))
        .read_line(&mut line)
        .ok()?;
    if line.is_empty() {
        return None;
    }
    if !line.ends_with('\n') && line.len() as u64 >= MAX_REQUEST {
        return Some((failure_json("bad_request", "Request too large."), false));
    }
    Some(match serde_json::from_str::<Value>(&line) {
        Ok(request) => session.handle(&request),
        Err(_) => (failure_json("bad_request", "Unreadable request."), false),
    })
}

fn peer_allowed(peer: Option<u32>, me: u32) -> bool {
    peer == Some(me)
}

#[cfg(not(any(target_os = "linux", target_os = "android")))]
fn peer_uid(stream: &UnixStream) -> Option<u32> {
    use std::os::fd::AsRawFd;
    let (mut uid, mut gid) = (0, 0);
    // SAFETY: getpeereid writes two ids for a valid socket fd.
    (unsafe { libc::getpeereid(stream.as_raw_fd(), &mut uid, &mut gid) } == 0).then_some(uid)
}

#[cfg(any(target_os = "linux", target_os = "android"))]
fn peer_uid(stream: &UnixStream) -> Option<u32> {
    use std::os::fd::AsRawFd;
    // SAFETY: SO_PEERCRED fills a ucred of the given length.
    let mut cred: libc::ucred = unsafe { std::mem::zeroed() };
    let mut len = std::mem::size_of::<libc::ucred>() as libc::socklen_t;
    let rc = unsafe {
        libc::getsockopt(
            stream.as_raw_fd(),
            libc::SOL_SOCKET,
            libc::SO_PEERCRED,
            &mut cred as *mut libc::ucred as *mut libc::c_void,
            &mut len,
        )
    };
    (rc == 0).then_some(cred.uid)
}

// MARK: - references (mirror of Swift AgentSecretRef / AgentEntryResolver)

#[derive(Debug, PartialEq)]
enum Target {
    Id(String),
    /// `group == None`: only a title was given, so it matches in any folder.
    Path {
        group: Option<String>,
        title: String,
    },
}

fn parse_ref(raw: &str) -> Option<(Target, &'static str)> {
    let rest = raw.strip_prefix("anahtar://")?;
    let segments: Vec<String> = rest
        .split('/')
        .map(|segment| percent_decode(segment).unwrap_or_default())
        .collect();
    if segments.len() < 2 || segments.iter().any(String::is_empty) {
        return None;
    }
    let (field, names) = segments.split_last()?;
    let field = *FIELDS.iter().find(|known| *known == field)?;
    if let [name] = names {
        // Swift's UUID(uuidString:) accepts only the 36-character hyphenated form.
        if let Some(uuid) = (name.len() == 36)
            .then(|| uuid::Uuid::parse_str(name).ok())
            .flatten()
        {
            return Some((Target::Id(uuid.hyphenated().to_string()), field));
        }
    }
    let (title, folders) = names.split_last()?;
    let group = (!folders.is_empty()).then(|| folders.join("/"));
    Some((
        Target::Path {
            group,
            title: title.clone(),
        },
        field,
    ))
}

/// Like Foundation's `removingPercentEncoding`: `None` for bad escapes or non-UTF-8.
fn percent_decode(segment: &str) -> Option<String> {
    let bytes = segment.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'%' {
            let hex = segment.get(index + 1..index + 3)?;
            if !hex.bytes().all(|byte| byte.is_ascii_hexdigit()) {
                return None;
            }
            out.push(u8::from_str_radix(hex, 16).ok()?);
            index += 3;
        } else {
            out.push(bytes[index]);
            index += 1;
        }
    }
    String::from_utf8(out).ok()
}

#[derive(Debug)]
struct Record {
    id: String,
    /// Folder path without the root group, e.g. `General/Web`; empty for the root.
    group: String,
    title: String,
}

#[derive(Debug, PartialEq)]
enum Resolution {
    Found(String),
    NotFound,
    Ambiguous(Value),
}

fn normalize_group(path: &str, root: &str) -> String {
    let trimmed = path.trim_matches('/');
    if trimmed == root {
        return String::new();
    }
    trimmed
        .strip_prefix(&format!("{root}/"))
        .unwrap_or(trimmed)
        .to_string()
}

/// Recycle-bin items are listed only for id references, as in the app.
fn records(db: &Database, include_recycle_bin: bool) -> Vec<Record> {
    let root = db.root().name.clone();
    let bin = recycle_bin_group_id(db).and_then(|id| {
        list_groups(db)
            .into_iter()
            .find(|group| group.id == id)
            .map(|group| normalize_group(&group.path, &root))
    });
    list_entries(db)
        .into_iter()
        .map(|entry| Record {
            id: entry.id,
            group: normalize_group(&entry.group_path, &root),
            title: entry.title.unwrap_or_default(),
        })
        .filter(|record| {
            include_recycle_bin
                || !bin.as_ref().is_some_and(|bin| {
                    record.group == *bin || record.group.starts_with(&format!("{bin}/"))
                })
        })
        .collect()
}

fn resolve(target: &Target, records: &[Record]) -> Resolution {
    let matches: Vec<&Record> = records
        .iter()
        .filter(|record| match target {
            Target::Id(id) => record.id.to_lowercase() == *id,
            Target::Path { group, title } => {
                record.title == *title && group.as_ref().is_none_or(|group| record.group == *group)
            }
        })
        .collect();
    match matches.as_slice() {
        [] => Resolution::NotFound,
        [record] => Resolution::Found(record.id.clone()),
        _ => Resolution::Ambiguous(
            matches
                .iter()
                .map(|record| {
                    let path = if record.group.is_empty() {
                        record.title.clone()
                    } else {
                        format!("{}/{}", record.group, record.title)
                    };
                    json!({"id": record.id, "path": path})
                })
                .collect(),
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use anahtar_core::{
        add_entry_save_as_with_credentials, add_group_save_as_with_credentials,
        create_password_vault, trash_entry_save_as_with_credentials, AddEntryRequest,
        SaveAsOptions,
    };

    fn path(group: Option<&str>, title: &str) -> Target {
        Target::Path {
            group: group.map(str::to_string),
            title: title.to_string(),
        }
    }

    #[test]
    fn refs_parse_like_the_app() {
        let id = "78155276-E381-4DEB-B806-EE7FC8F27DBC";
        assert_eq!(
            parse_ref(&format!("anahtar://{id}/password")),
            Some((Target::Id(id.to_lowercase()), "password"))
        );
        assert_eq!(
            parse_ref("anahtar://General/Web/Github Test/username"),
            Some((path(Some("General/Web"), "Github Test"), "username"))
        );
        assert_eq!(
            parse_ref("anahtar://Github Test/url"),
            Some((path(None, "Github Test"), "url"))
        );
        assert_eq!(
            parse_ref("anahtar://Web/A%2FB/notes"),
            Some((path(Some("Web"), "A/B"), "notes"))
        );
        // Simple (unhyphenated) uuids are titles in Swift too.
        assert_eq!(
            parse_ref("anahtar://78155276e3814debb806ee7fc8f27dbc/totp"),
            Some((path(None, "78155276e3814debb806ee7fc8f27dbc"), "totp"))
        );
        for bad in [
            "anahtar://password",
            "anahtar://Web//password",
            "anahtar://Web/GitHub/secret",
            "anahtar://Web/%ZZ/password",
            "anahtar://Web/%FF/password",
            "anahtar://Web/%2/password",
            "https://Web/GitHub/password",
        ] {
            assert_eq!(parse_ref(bad), None, "{bad}");
        }
    }

    fn record(id: &str, group: &str, title: &str) -> Record {
        Record {
            id: id.to_string(),
            group: group.to_string(),
            title: title.to_string(),
        }
    }

    #[test]
    fn resolver_matches_swift_rules() {
        let records = [
            record("a", "General/Web", "Duplicate Title"),
            record("b", "General/Email", "Duplicate Title"),
            record("c", "General/Web", "Github Test"),
            record("d", "", "Top"),
        ];
        assert_eq!(
            resolve(&path(None, "Github Test"), &records),
            Resolution::Found("c".into())
        );
        assert_eq!(
            resolve(&path(Some("General/Email"), "Duplicate Title"), &records),
            Resolution::Found("b".into())
        );
        assert_eq!(
            resolve(&path(Some("Web"), "Github Test"), &records),
            Resolution::NotFound
        );
        assert_eq!(
            resolve(&path(None, "github test"), &records),
            Resolution::NotFound
        );
        assert_eq!(
            resolve(&Target::Id("d".into()), &records),
            Resolution::Found("d".into())
        );
        assert_eq!(
            resolve(&path(None, "Duplicate Title"), &records),
            Resolution::Ambiguous(json!([
                {"id": "a", "path": "General/Web/Duplicate Title"},
                {"id": "b", "path": "General/Email/Duplicate Title"},
            ]))
        );
        assert_eq!(normalize_group("Root", "Root"), "");
        assert_eq!(normalize_group("/Root/General/Web", "Root"), "General/Web");
        assert_eq!(normalize_group("Other/X", "Root"), "Other/X");
    }

    #[test]
    fn peers_with_another_uid_are_rejected() {
        assert!(peer_allowed(Some(501), 501));
        assert!(!peer_allowed(Some(0), 501));
        assert!(!peer_allowed(None, 501));
        let (left, _right) = UnixStream::pair().unwrap();
        assert_eq!(peer_uid(&left), Some(unsafe { libc::geteuid() }));
    }

    #[test]
    fn durations_read_naturally() {
        assert_eq!(format_duration(4 * 3600), "4h");
        assert_eq!(format_duration(90 * 60), "1h 30m");
        assert_eq!(format_duration(59), "1m");
        assert_eq!(format_duration(0), "0m");
    }

    /// A small real vault: GitHub with a password, Empty without one, Old in the recycle bin.
    fn test_vault(dir: &Path) -> (PathBuf, String) {
        let vault = dir.join("v.kdbx");
        let scratch = dir.join("next.kdbx");
        create_password_vault(&vault, "pw").unwrap();
        let credentials = VaultCredentials::password_only("pw");
        let save = || SaveAsOptions {
            output_path: scratch.clone(),
            force: true,
        };
        let add = |title: &str, password: Option<&str>| {
            add_entry_save_as_with_credentials(
                &vault,
                &credentials,
                save(),
                AddEntryRequest {
                    group_path: "Web".to_string(),
                    title: title.to_string(),
                    username: Some("user".to_string()),
                    password: password.map(str::to_string),
                    url: None,
                    notes: None,
                    password_generator_options: None,
                },
            )
            .unwrap();
            fs::rename(&scratch, &vault).unwrap();
        };
        add_group_save_as_with_credentials(&vault, &credentials, save(), "Web").unwrap();
        fs::rename(&scratch, &vault).unwrap();
        add("GitHub", Some("gh-pass"));
        add("Empty", None);
        add("Old", Some("old-pass"));
        let id_of = |title: &str| {
            let db = open_database_with_credentials(&vault, &credentials).unwrap();
            list_entries(&db)
                .into_iter()
                .find(|entry| entry.title.as_deref() == Some(title))
                .unwrap()
                .id
        };
        trash_entry_save_as_with_credentials(&vault, &credentials, save(), &id_of("Old")).unwrap();
        fs::rename(&scratch, &vault).unwrap();
        let id = id_of("GitHub");
        (vault, id)
    }

    fn session(vault: PathBuf, expires_at: u64) -> Session {
        Session::open(
            vault,
            Credentials(VaultCredentials::password_only("pw")),
            expires_at,
        )
        .unwrap()
    }

    #[test]
    fn query_serves_the_read_only_commands_for_its_vault_only() {
        let dir = tempfile::tempdir().unwrap();
        let (vault, id) = test_vault(dir.path());
        let mut session = session(vault.clone(), 4_000_000_000);
        let query = |session: &mut Session, query: Value| {
            let mut request = query;
            request["op"] = json!("query");
            request["vault"] = json!(vault);
            session.handle(&request).0
        };
        let list = query(&mut session, json!({"query": "list"}));
        let titles: Vec<_> = list["result"]
            .as_array()
            .unwrap()
            .iter()
            .map(|entry| entry["title"].as_str().unwrap())
            .collect();
        assert!(titles.contains(&"GitHub") && titles.contains(&"Empty"));
        let selector = json!(EntrySelector::Id(id.clone()));
        let hidden = query(&mut session, json!({"query": "show", "selector": selector}));
        assert_eq!(hidden["result"]["title"], "GitHub");
        assert!(hidden["result"].get("password").is_none());
        let shown = query(
            &mut session,
            json!({"query": "show", "selector": selector, "reveal": true}),
        );
        assert_eq!(shown["result"]["password"], "gh-pass");
        let missing = json!(EntrySelector::Title("Nope".into()));
        assert_eq!(
            query(&mut session, json!({"query": "show", "selector": missing}))["error"]["kind"],
            "error"
        );
        assert_eq!(
            query(&mut session, json!({"query": "rm"}))["error"]["kind"],
            "bad_request"
        );
        let other = session
            .handle(&json!({"op": "query", "query": "list", "vault": "/elsewhere.kdbx"}))
            .0;
        assert_eq!(other["error"]["kind"], "wrong_vault");
    }

    #[test]
    fn protocol_answers_status_read_and_lock() {
        let dir = tempfile::tempdir().unwrap();
        let (vault, id) = test_vault(dir.path());
        let mut session = session(vault, 4_000_000_000);
        let read = |session: &mut Session, reference: &str| {
            session
                .handle(&json!({"v": 1, "op": "read", "ref": reference}))
                .0
        };

        let (status, stop) = session.handle(&json!({"v": 1, "op": "status"}));
        assert!(!stop);
        assert_eq!(
            status["session"],
            json!({"vault": "v.kdbx", "expires_at": 4_000_000_000u64})
        );
        assert_eq!(status["status"]["unlocked"], true);

        let value = read(&mut session, "anahtar://GitHub/password");
        assert_eq!(value["value"], "gh-pass");
        assert_eq!(value["entry_id"], id.as_str());
        assert_eq!(
            read(&mut session, "anahtar://Web/GitHub/username")["value"],
            "user"
        );
        assert_eq!(
            read(&mut session, &format!("anahtar://{id}/password"))["value"],
            "gh-pass"
        );
        for (reference, kind) in [
            ("anahtar://Web/Empty/password", "not_found"),
            ("anahtar://GitHub/notes", "not_found"),
            ("anahtar://GitHub/totp", "not_found"),
            ("anahtar://Nope/password", "not_found"),
            ("anahtar://Old/password", "not_found"),
            ("anahtar://GitHub/secret", "bad_request"),
        ] {
            assert_eq!(
                read(&mut session, reference)["error"]["kind"],
                kind,
                "{reference}"
            );
        }
        let db = open_database_with_credentials(&session.vault, &session.credentials.0).unwrap();
        let old = records(&db, true)
            .into_iter()
            .find(|record| record.title == "Old")
            .unwrap();
        assert!(!records(&db, false).iter().any(|record| record.id == old.id));
        assert_eq!(
            read(&mut session, &format!("anahtar://{}/password", old.id))["value"],
            "old-pass"
        );
        assert_eq!(
            session.handle(&json!({"v": 1, "op": "dance"})).0["error"]["kind"],
            "bad_request"
        );
        assert_eq!(
            session.handle(&json!({"v": 1, "op": "lock"})),
            (json!({"v": 1, "ok": true}), true)
        );
    }

    #[test]
    fn session_reopens_changed_vault_and_ends_when_it_cannot() {
        let dir = tempfile::tempdir().unwrap();
        let (vault, _) = test_vault(dir.path());
        let mut session = session(vault.clone(), 4_000_000_000);
        let read = |session: &mut Session| {
            session.handle(&json!({"v": 1, "op": "read", "ref": "anahtar://Web/Empty/password"}))
        };
        assert_eq!(read(&mut session).0["error"]["kind"], "not_found");

        // Another vault with a different password replaces the file.
        std::thread::sleep(Duration::from_millis(20));
        fs::remove_file(&vault).unwrap();
        create_password_vault(&vault, "other").unwrap();
        let (response, stop) = read(&mut session);
        assert_eq!(response["error"]["kind"], "locked");
        assert!(stop);
    }

    #[test]
    fn serve_exits_at_expiry_and_removes_its_socket() {
        let dir = tempfile::tempdir().unwrap();
        let (vault, _) = test_vault(dir.path());
        let socket = dir.path().join("s/session.sock");
        let mut session = session(vault, now_secs() + 2);
        let path = socket.clone();
        let server = std::thread::spawn(move || serve(&path, &mut session).unwrap());
        let deadline = Instant::now() + Duration::from_secs(5);
        while request(&socket, &json!({"v": 1, "op": "status"})).is_err() {
            assert!(Instant::now() < deadline, "session never answered");
            std::thread::sleep(Duration::from_millis(50));
        }
        let mode = |path: &Path| fs::metadata(path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode(&socket), 0o600);
        assert_eq!(mode(socket.parent().unwrap()), 0o700);
        // An empty probe connection is ignored, not fatal.
        drop(UnixStream::connect(&socket).unwrap());
        server.join().unwrap();
        assert!(!socket.exists());
    }
}
