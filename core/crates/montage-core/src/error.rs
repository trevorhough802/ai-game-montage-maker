use std::path::PathBuf;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("I/O error at {path}: {source}")]
    Io {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("JSON error: {0}")]
    Json(#[from] serde_json::Error),
    #[error("invalid preset: {0}")]
    InvalidPreset(String),
    #[error("invalid project: {0}")]
    InvalidProject(String),
    #[error("unsupported project schema version {found} (this build reads up to {supported})")]
    UnsupportedSchema { found: u32, supported: u32 },
    #[error("media error: {0}")]
    Media(String),
    #[error("not found: {0}")]
    NotFound(String),
    #[error("{0}")]
    Other(String),
}

impl Error {
    pub fn io(path: impl Into<PathBuf>, source: std::io::Error) -> Self {
        Error::Io {
            path: path.into(),
            source,
        }
    }
}

pub type Result<T> = std::result::Result<T, Error>;
