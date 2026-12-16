use crate::config::{load_config, validate_clear_after};
use anyhow::{Context, Result};
use std::{
    io::{Read, Write},
    os::unix::process::CommandExt,
    process::{Command, Stdio},
    thread,
    time::Duration,
};

pub fn copy_with_clear(value: &str, clear_after: Option<u64>) -> Result<()> {
    let config = load_config()?;
    let seconds = clear_after.unwrap_or(config.clipboard_clear_after_seconds);
    validate_clear_after(seconds)?;
    let mut clipboard = arboard::Clipboard::new()?;
    clipboard.set_text(value.to_string())?;
    println!("Copied to clipboard. Clearing in {seconds} seconds...");
    thread::sleep(Duration::from_secs(seconds));
    let mut clipboard = arboard::Clipboard::new()?;
    if clipboard.get_text().ok().as_deref() == Some(value) {
        clipboard.set_text(String::new())?;
        println!("Clipboard cleared.");
    } else {
        println!("Clipboard changed; not clearing.");
    }
    Ok(())
}

/// Seconds before clearing: the flag, else the config default. 0 keeps the value.
pub fn clear_delay(clear_after: Option<u64>) -> Result<u64> {
    let seconds = match clear_after {
        Some(seconds) => seconds,
        None => load_config()?.clipboard_clear_after_seconds,
    };
    validate_clear_after(seconds)?;
    Ok(seconds)
}

/// Copies now and returns at once; a detached helper clears the clipboard later if it still
/// holds the value. The value reaches the helper over a pipe, never argv or the environment.
pub fn copy_and_clear_later(value: &str, seconds: u64) -> Result<()> {
    arboard::Clipboard::new()?.set_text(value.to_string())?;
    if seconds == 0 {
        return Ok(());
    }
    let mut command = Command::new(std::env::current_exe()?);
    command
        .arg("clipboard-clear")
        .arg("--after")
        .arg(seconds.to_string())
        .current_dir("/")
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    // SAFETY: setsid and fcntl are async-signal-safe. Detach, and keep the caller's
    // descriptors (say, a `$(...)` pipe) out of the helper so the caller is not held open.
    unsafe {
        command.pre_exec(|| {
            libc::setsid();
            for fd in 3..libc::getdtablesize().min(65_536) {
                libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC);
            }
            Ok(())
        });
    }
    let mut child = command.spawn().context("start the clipboard helper")?;
    child
        .stdin
        .take()
        .context("clipboard helper stdin")?
        .write_all(value.as_bytes())?;
    Ok(())
}

/// Hidden `clipboard-clear`: reads the value from stdin, waits, clears it if still there.
pub fn clear_from_stdin(after: u64) -> Result<()> {
    let mut value = String::new();
    std::io::stdin().read_to_string(&mut value)?;
    thread::sleep(Duration::from_secs(after));
    let mut clipboard = arboard::Clipboard::new()?;
    if clipboard.get_text().ok().as_deref() == Some(value.as_str()) {
        clipboard.set_text(String::new())?;
    }
    Ok(())
}
