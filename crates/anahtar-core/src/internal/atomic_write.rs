//! Verified KDBX saves: temp file, reopen check, backup, atomic replace, restore on failure.

use super::*;

pub fn safe_in_place_write_without_backup_with_credentials<F>(
    credentials: &VaultCredentials,
    options: InPlaceOptions,
    save_as: F,
) -> Result<WriteReport>
where
    F: FnOnce(&Path, &Path) -> Result<WriteReport>,
{
    let target = options.target_path;
    let tmp = temp_in_place_path_for(&target)?;

    if tmp.exists() {
        return Err(AnahtarError::TempOutputExists(tmp));
    }

    let write_result = (|| -> Result<WriteReport> {
        let mut report = save_as(&target, &tmp)?;
        let verified = open_database_with_credentials(&tmp, credentials)?;
        if count_groups(&verified) != report.output_group_count
            || verified.iter_all_entries().count() != report.output_entry_count
        {
            return Err(AnahtarError::VerificationFailed(
                "temporary in-place verification count mismatch".to_string(),
            ));
        }

        replace_target_with_tmp_without_backup(&tmp, &target)?;

        let final_verified = open_database_with_credentials(&target, credentials)?;
        if count_groups(&final_verified) != report.output_group_count
            || final_verified.iter_all_entries().count() != report.output_entry_count
        {
            return Err(AnahtarError::VerificationFailed(
                "final in-place verification count mismatch".to_string(),
            ));
        }

        report.output_path = target.clone();
        report.backup_path = None;
        report.final_target_path = Some(target.clone());
        Ok(report)
    })();

    match write_result {
        Ok(report) => Ok(report),
        Err(err) => {
            let _ = std::fs::remove_file(&tmp);
            Err(err)
        }
    }
}

pub fn safe_in_place_write_with_credentials<F>(
    credentials: &VaultCredentials,
    options: InPlaceOptions,
    save_as: F,
) -> Result<WriteReport>
where
    F: FnOnce(&Path, &Path) -> Result<WriteReport>,
{
    let target = options.target_path;
    let backup = backup_path_for(&target, options.backup_dir.as_deref())?;
    let tmp = temp_in_place_path_for(&target)?;

    if tmp.exists() {
        return Err(AnahtarError::TempOutputExists(tmp));
    }

    if let Some(parent) = backup.parent() {
        std::fs::create_dir_all(parent)?;
    }
    std::fs::copy(&target, &backup)?;

    let write_result = (|| -> Result<WriteReport> {
        let mut report = save_as(&target, &tmp)?;
        let verified = open_database_with_credentials(&tmp, credentials)?;
        if count_groups(&verified) != report.output_group_count
            || verified.iter_all_entries().count() != report.output_entry_count
        {
            return Err(AnahtarError::VerificationFailed(
                "temporary in-place verification count mismatch".to_string(),
            ));
        }

        replace_target_with_tmp(&tmp, &target, &backup)?;

        let final_verified = match open_database_with_credentials(&target, credentials) {
            Ok(db) => db,
            Err(err) => {
                let _ = restore_backup(&backup, &target);
                return Err(err);
            }
        };
        if count_groups(&final_verified) != report.output_group_count
            || final_verified.iter_all_entries().count() != report.output_entry_count
        {
            let _ = restore_backup(&backup, &target);
            return Err(AnahtarError::VerificationFailed(
                "final in-place verification count mismatch; restored target from backup"
                    .to_string(),
            ));
        }

        report.output_path = target.clone();
        report.backup_path = Some(backup.clone());
        report.final_target_path = Some(target.clone());
        Ok(report)
    })();

    match write_result {
        Ok(report) => Ok(report),
        Err(err) => {
            let _ = std::fs::remove_file(&tmp);
            Err(err)
        }
    }
}

pub(super) fn replace_target_with_tmp_without_backup(tmp: &Path, target: &Path) -> Result<()> {
    match std::fs::rename(tmp, target) {
        Ok(()) => Ok(()),
        Err(err) => {
            #[cfg(windows)]
            {
                if target.exists() {
                    std::fs::remove_file(target)?;
                    std::fs::rename(tmp, target)?;
                    return Ok(());
                }
            }
            Err(err.into())
        }
    }
}

pub(super) fn replace_target_with_tmp(tmp: &Path, target: &Path, _backup: &Path) -> Result<()> {
    match std::fs::rename(tmp, target) {
        Ok(()) => Ok(()),
        Err(err) => {
            #[cfg(windows)]
            {
                if target.exists() {
                    std::fs::remove_file(target)?;
                    if let Err(rename_err) = std::fs::rename(tmp, target) {
                        let _ = restore_backup(_backup, target);
                        return Err(rename_err.into());
                    }
                    return Ok(());
                }
            }
            Err(err.into())
        }
    }
}

pub(super) fn restore_backup(backup: &Path, target: &Path) -> std::io::Result<()> {
    std::fs::copy(backup, target).map(|_| ())
}

pub(super) fn save_as_kdbx41_verified<F>(
    db: &mut Database,
    input: &Path,
    output: &Path,
    credentials: &VaultCredentials,
    force: bool,
    verification: SaveAsVerification,
    verify_saved: F,
) -> Result<(usize, usize)>
where
    F: FnOnce(&Database) -> Result<()>,
{
    ensure_input_output_distinct(input, output)?;

    if output.exists() && !force {
        return Err(AnahtarError::OutputExists(output.to_path_buf()));
    }

    db.config.version = DatabaseVersion::KDB4(1);
    let tmp = temp_path_for(output);
    if tmp.exists() {
        return Err(AnahtarError::TempOutputExists(tmp));
    }

    let write_result = (|| -> Result<(usize, usize)> {
        {
            let mut out = File::create(&tmp)?;
            db.save(&mut out, credentials.to_database_key()?)
                .map_err(|_| AnahtarError::SaveDatabase)?;
            out.flush()?;
            out.sync_all()?;
        }

        let verified = open_database_with_credentials(&tmp, credentials)?;
        let output_group_count = count_groups(&verified);
        let output_entry_count = verified.iter_all_entries().count();
        if output_group_count != verification.expected_group_count
            || output_entry_count != verification.expected_entry_count
        {
            return Err(AnahtarError::CountMismatch {
                input_groups: verification.expected_group_count,
                output_groups: output_group_count,
                input_entries: verification.expected_entry_count,
                output_entries: output_entry_count,
            });
        }
        verify_saved(&verified)?;

        if output.exists() && force {
            std::fs::remove_file(output)?;
        }
        std::fs::rename(&tmp, output)?;
        Ok((output_group_count, output_entry_count))
    })();

    match write_result {
        Ok(counts) => Ok(counts),
        Err(err) => {
            let _ = std::fs::remove_file(&tmp);
            Err(err)
        }
    }
}

pub(super) fn backup_path_for(target: &Path, backup_dir: Option<&Path>) -> Result<PathBuf> {
    let backup_dir = backup_dir.map(Path::to_path_buf).unwrap_or_else(|| {
        target
            .parent()
            .unwrap_or_else(|| Path::new("."))
            .join("anahtar-backups")
    });
    let stem = target
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("vault");
    let timestamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|err| {
            AnahtarError::VerificationFailed(format!("system clock before unix epoch: {err}"))
        })?
        .as_secs();

    for suffix in 0..1000 {
        let filename = if suffix == 0 {
            format!("{stem}.{timestamp}.kdbx")
        } else {
            format!("{stem}.{timestamp}.{suffix}.kdbx")
        };
        let candidate = backup_dir.join(filename);
        if !candidate.exists() {
            return Ok(candidate);
        }
    }

    Err(AnahtarError::TempOutputExists(
        backup_dir.join(format!("{stem}.{timestamp}.kdbx")),
    ))
}

pub(super) fn temp_in_place_path_for(target: &Path) -> Result<PathBuf> {
    let file_name = target
        .file_name()
        .and_then(|s| s.to_str())
        .ok_or_else(|| AnahtarError::InvalidGroupPath("vault path has no file name".to_string()))?;
    Ok(target.with_file_name(format!(".{file_name}.anahtar.tmp")))
}

pub(super) fn temp_path_for(output: &Path) -> PathBuf {
    let mut tmp = output.to_path_buf();
    let ext = output
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("kdbx");
    tmp.set_extension(format!("{ext}.tmp"));
    tmp
}
