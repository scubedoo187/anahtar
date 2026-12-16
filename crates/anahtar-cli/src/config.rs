use crate::cli::{ConfigCommand, ConfigSetCommand};
use anyhow::{Context, Result};
use directories::BaseDirs;
use serde::{Deserialize, Serialize};
use std::{fs, path::PathBuf};

pub const DEFAULT_GENERATOR_LENGTH: usize = 32;
pub const DEFAULT_CLIPBOARD_CLEAR_SECONDS: u64 = 30;
pub const DEFAULT_SESSION_TTL_MINUTES: u32 = 240;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct AnahtarConfig {
    pub vault: Option<PathBuf>,
    pub key_file: Option<PathBuf>,
    pub backup_dir: Option<PathBuf>,
    pub generator_length: usize,
    pub clipboard_clear_after_seconds: u64,
    /// Length of an `anahtar unlock` session.
    pub session_ttl_minutes: u32,
}

impl Default for AnahtarConfig {
    fn default() -> Self {
        Self {
            vault: None,
            key_file: None,
            backup_dir: None,
            generator_length: DEFAULT_GENERATOR_LENGTH,
            clipboard_clear_after_seconds: DEFAULT_CLIPBOARD_CLEAR_SECONDS,
            session_ttl_minutes: DEFAULT_SESSION_TTL_MINUTES,
        }
    }
}

pub fn config_path() -> Result<PathBuf> {
    let base_dirs = BaseDirs::new().context("could not determine platform config directory")?;
    Ok(base_dirs.config_dir().join("anahtar").join("config.toml"))
}

pub fn load_config() -> Result<AnahtarConfig> {
    let path = config_path()?;
    if !path.exists() {
        return Ok(AnahtarConfig::default());
    }
    let content = fs::read_to_string(&path).with_context(|| format!("read {}", path.display()))?;
    let config: AnahtarConfig =
        toml::from_str(&content).with_context(|| format!("parse {}", path.display()))?;
    validate_config(&config)?;
    Ok(config)
}

pub fn save_config(config: &AnahtarConfig) -> Result<()> {
    validate_config(config)?;
    let path = config_path()?;
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    let content = toml::to_string_pretty(config)?;
    fs::write(&path, content).with_context(|| format!("write {}", path.display()))?;
    Ok(())
}

pub fn validate_config(config: &AnahtarConfig) -> Result<()> {
    validate_generator_length(config.generator_length)?;
    validate_clear_after(config.clipboard_clear_after_seconds)?;
    validate_session_ttl(config.session_ttl_minutes)?;
    Ok(())
}

pub fn validate_session_ttl(minutes: u32) -> Result<()> {
    if !(15..=720).contains(&minutes) {
        anyhow::bail!("session length must be between 15 minutes and 12 hours");
    }
    Ok(())
}

/// `4h`, `90m`, or plain minutes (`240`), 15 minutes to 12 hours.
pub fn parse_session_ttl(text: &str) -> Result<u32> {
    let text = text.trim();
    let (number, factor) = match (text.strip_suffix('h'), text.strip_suffix('m')) {
        (Some(hours), _) => (hours, 60),
        (_, Some(minutes)) => (minutes, 1),
        _ => (text, 1),
    };
    let minutes = number
        .parse::<u32>()
        .ok()
        .and_then(|n| n.checked_mul(factor))
        .with_context(|| format!("invalid session length {text:?}; use 4h, 90m, or 240"))?;
    validate_session_ttl(minutes)?;
    Ok(minutes)
}

pub fn validate_generator_length(n: usize) -> Result<()> {
    if !(8..=256).contains(&n) {
        anyhow::bail!("generator length must be between 8 and 256");
    }
    Ok(())
}

pub fn validate_clear_after(seconds: u64) -> Result<()> {
    if seconds > 3600 {
        anyhow::bail!("clipboard clear timeout must be <= 3600 seconds");
    }
    Ok(())
}

pub fn handle_config(command: ConfigCommand) -> Result<()> {
    match command {
        ConfigCommand::Show => {
            let config = load_config()?;
            println!("{}", toml::to_string_pretty(&config)?);
        }
        ConfigCommand::Get { key } => {
            let config = load_config()?;
            match key.as_str() {
                "vault" => println!(
                    "{}",
                    config
                        .vault
                        .as_ref()
                        .map(|p| p.display().to_string())
                        .unwrap_or_default()
                ),
                "key-file" | "key_file" => println!(
                    "{}",
                    config
                        .key_file
                        .as_ref()
                        .map(|p| p.display().to_string())
                        .unwrap_or_default()
                ),
                "backup-dir" | "backup_dir" => println!(
                    "{}",
                    config
                        .backup_dir
                        .as_ref()
                        .map(|p| p.display().to_string())
                        .unwrap_or_default()
                ),
                "generator-length" | "generator_length" => println!("{}", config.generator_length),
                "clipboard-clear-after" | "clipboard_clear_after_seconds" => {
                    println!("{}", config.clipboard_clear_after_seconds)
                }
                "session-ttl" | "session_ttl_minutes" => println!("{}", config.session_ttl_minutes),
                _ => anyhow::bail!("unknown config key: {key}"),
            }
        }
        ConfigCommand::Set { command } => {
            let mut config = load_config()?;
            match command {
                ConfigSetCommand::Vault { path } => {
                    config.vault = Some(canonicalize_existing_file(path, "vault")?)
                }
                ConfigSetCommand::KeyFile { path } => {
                    config.key_file = Some(canonicalize_existing_file(path, "key-file")?)
                }
                ConfigSetCommand::BackupDir { path } => {
                    fs::create_dir_all(&path)
                        .with_context(|| format!("create backup dir {}", path.display()))?;
                    config.backup_dir =
                        Some(path.canonicalize().with_context(|| {
                            format!("canonicalize backup dir {}", path.display())
                        })?)
                }
                ConfigSetCommand::GeneratorLength { n } => {
                    validate_generator_length(n)?;
                    config.generator_length = n;
                }
                ConfigSetCommand::ClipboardClearAfter { seconds } => {
                    validate_clear_after(seconds)?;
                    config.clipboard_clear_after_seconds = seconds;
                }
                ConfigSetCommand::SessionTtl { length } => {
                    config.session_ttl_minutes = parse_session_ttl(&length)?;
                }
            }
            save_config(&config)?;
            println!("Config saved: {}", config_path()?.display());
        }
    }
    Ok(())
}

fn canonicalize_existing_file(path: PathBuf, label: &str) -> Result<PathBuf> {
    if !path.exists() {
        anyhow::bail!("{label} path does not exist: {}", path.display());
    }
    if !path.is_file() {
        anyhow::bail!("{label} path is not a file: {}", path.display());
    }
    path.canonicalize()
        .with_context(|| format!("canonicalize {label} path {}", path.display()))
}

#[cfg(test)]
mod tests {
    use super::{canonicalize_existing_file, parse_session_ttl, AnahtarConfig};
    use std::fs;

    #[test]
    fn session_ttl_accepts_hours_minutes_and_plain_minutes() {
        for (text, minutes) in [
            ("4h", 240),
            ("90m", 90),
            ("240", 240),
            ("15m", 15),
            ("12h", 720),
            (" 1h ", 60),
        ] {
            assert_eq!(parse_session_ttl(text).unwrap(), minutes, "{text}");
        }
        for bad in [
            "14m",
            "13h",
            "721",
            "0",
            "",
            "h",
            "4d",
            "-1h",
            "1.5h",
            "99999999999h",
        ] {
            assert!(parse_session_ttl(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn old_config_files_get_the_default_session_ttl() {
        let config: AnahtarConfig = toml::from_str("generator_length = 20\n").unwrap();
        assert_eq!(config.session_ttl_minutes, 240);
    }

    #[test]
    fn canonicalize_vault_path_requires_existing_file() {
        let dir = tempfile::tempdir().unwrap();
        let missing = dir.path().join("missing.kdbx");
        let err = canonicalize_existing_file(missing, "vault")
            .unwrap_err()
            .to_string();
        assert!(err.contains("vault path does not exist"));

        let err = canonicalize_existing_file(dir.path().to_path_buf(), "vault")
            .unwrap_err()
            .to_string();
        assert!(err.contains("vault path is not a file"));
    }

    #[test]
    fn canonicalize_vault_path_returns_absolute_path() {
        let dir = tempfile::tempdir().unwrap();
        let vault = dir.path().join("vault.kdbx");
        fs::write(&vault, b"not a real vault").unwrap();

        let canonical = canonicalize_existing_file(vault, "vault").unwrap();
        assert!(canonical.is_absolute());
        assert!(canonical.ends_with("vault.kdbx"));
    }
}
