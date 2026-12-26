//! The few places where Windows and Unix differ: canonical paths, the home
//! directory, and locating bash.
use std::{
    env, io,
    path::{Path, PathBuf},
    process::Command,
};

/// `fs::canonicalize` without the `\\?\` prefix Windows adds. A verbatim path
/// does not compare equal to the ordinary spelling of the same file, and many
/// tools reject it.
pub fn canonical(path: &Path) -> io::Result<PathBuf> {
    let resolved = path.canonicalize()?;
    #[cfg(windows)]
    {
        let text = resolved.to_string_lossy();
        if let Some(share) = text.strip_prefix(r"\\?\UNC\") {
            return Ok(PathBuf::from(format!(r"\\{share}")));
        }
        if let Some(plain) = text.strip_prefix(r"\\?\") {
            return Ok(PathBuf::from(plain));
        }
    }
    Ok(resolved)
}

pub fn home_dir() -> Option<PathBuf> {
    ["HOME", "USERPROFILE"]
        .into_iter()
        .filter_map(env::var_os)
        .find(|value| !value.is_empty())
        .map(PathBuf::from)
}

/// A shell that understands `bash -c`. On Windows a bare `bash` can resolve to
/// the WSL launcher, so Git for Windows is preferred. `SYN_CODER_BASH` overrides.
pub fn bash() -> Command {
    if let Some(path) = env::var_os("SYN_CODER_BASH").filter(|path| !path.is_empty()) {
        return Command::new(path);
    }
    #[cfg(windows)]
    {
        for (variable, relative) in [
            ("ProgramFiles", r"Git\bin\bash.exe"),
            ("ProgramFiles(x86)", r"Git\bin\bash.exe"),
            ("LocalAppData", r"Programs\Git\bin\bash.exe"),
        ] {
            if let Some(base) = env::var_os(variable) {
                let candidate = PathBuf::from(base).join(relative);
                if candidate.is_file() {
                    return Command::new(candidate);
                }
            }
        }
    }
    Command::new("bash")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn canonical_paths_compare_equal_to_ordinary_ones() {
        let directory = crate::storage::test_dir("canonical");
        let resolved = canonical(&directory).unwrap();
        assert!(!resolved.to_string_lossy().starts_with(r"\\?\"));
        assert!(resolved.join("new.py").starts_with(&resolved));
        std::fs::remove_dir_all(directory).unwrap();
    }
}
