use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};

pub const APP_DIR: &str = "noita-multiverse";
const NOITA_SAVES: &str = "Nolla_Games_Noita";
const COMPAT_SUFFIX: &str =
    "steamapps/compatdata/881100/pfx/drive_c/users/steamuser/AppData/LocalLow/Nolla_Games_Noita";

#[derive(Serialize, Deserialize, Clone)]
#[serde(default)]
pub struct Settings {
    pub data_dir: Option<PathBuf>,
    pub noita_save_root: Option<PathBuf>,
    pub ew_save_state: Option<PathBuf>,
    pub proxy_exe: Option<PathBuf>,
    pub autosave_secs: u64,
    pub recent_limit: usize,
    pub cloud_warned: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            data_dir: None,
            noita_save_root: None,
            ew_save_state: None,
            proxy_exe: None,
            autosave_secs: 300,
            recent_limit: 32,
            cloud_warned: false,
        }
    }
}

/// Last loaded save per kind, to label Recent entries.
#[derive(Serialize, Deserialize, Clone, Default)]
#[serde(default)]
pub struct State {
    pub loaded: HashMap<String, Loaded>,
    pub autosave_hash: Option<String>,
}

#[derive(Serialize, Deserialize, Clone)]
pub struct Loaded {
    pub name: String,
    pub hash: String,
}

/// Fixed location; holds settings.json even when data_dir is overridden.
pub fn default_app_dir() -> PathBuf {
    #[cfg(windows)]
    {
        dirs::home_dir().unwrap_or_default().join("AppData").join("LocalLow").join(APP_DIR)
    }
    #[cfg(not(windows))]
    {
        dirs::data_dir().unwrap_or_else(|| PathBuf::from(".")).join(APP_DIR)
    }
}

fn load_json<T: for<'de> Deserialize<'de> + Default>(p: &Path) -> T {
    fs::read_to_string(p).ok().and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default()
}

fn save_json<T: Serialize>(p: &Path, v: &T) -> std::io::Result<()> {
    if let Some(d) = p.parent() {
        fs::create_dir_all(d)?;
    }
    let tmp = p.with_extension("json.tmp");
    fs::write(&tmp, serde_json::to_string_pretty(v)?)?;
    fs::rename(tmp, p)
}

impl Settings {
    fn path() -> PathBuf {
        default_app_dir().join("settings.json")
    }
    pub fn load() -> Self {
        load_json(&Self::path())
    }
    pub fn save(&self) -> std::io::Result<()> {
        save_json(&Self::path(), self)
    }
    pub fn data_dir(&self) -> PathBuf {
        self.data_dir.clone().unwrap_or_else(default_app_dir)
    }
    pub fn save_root(&self) -> Option<PathBuf> {
        self.noita_save_root.clone().or_else(detect_save_root)
    }
    pub fn ew_state(&self) -> Option<PathBuf> {
        self.ew_save_state.clone().or_else(default_ew_state)
    }
}

impl State {
    pub fn load(data_dir: &Path) -> Self {
        load_json(&data_dir.join("state.json"))
    }
    pub fn save(&self, data_dir: &Path) -> std::io::Result<()> {
        save_json(&data_dir.join("state.json"), self)
    }
}

pub fn detect_save_root() -> Option<PathBuf> {
    #[cfg(windows)]
    {
        let p = dirs::home_dir()?.join("AppData").join("LocalLow").join(NOITA_SAVES);
        p.exists().then_some(p)
    }
    #[cfg(not(windows))]
    {
        let _ = NOITA_SAVES;
        steam_libraries().into_iter().map(|l| l.join(COMPAT_SUFFIX)).find(|p| p.exists())
    }
}

#[cfg(not(windows))]
fn steam_libraries() -> Vec<PathBuf> {
    let home = dirs::home_dir().unwrap_or_default();
    let roots = [
        home.join(".local/share/Steam"),
        home.join(".steam/steam"),
        home.join(".var/app/com.valvesoftware.Steam/.local/share/Steam"),
    ];
    let mut libs: Vec<PathBuf> = Vec::new();
    for root in roots.iter().filter(|r| r.exists()) {
        let mut push = |p: PathBuf| {
            let c = p.canonicalize().unwrap_or(p);
            if !libs.contains(&c) {
                libs.push(c);
            }
        };
        push(root.clone());
        let vdf = fs::read_to_string(root.join("steamapps/libraryfolders.vdf")).unwrap_or_default();
        for line in vdf.lines() {
            let parts: Vec<&str> = line.split('"').collect();
            // "path"		"/some/dir"
            if parts.len() >= 4 && parts[1] == "path" {
                push(PathBuf::from(parts[3]));
            }
        }
    }
    libs
}

/// Entangled Worlds keeps run state in a per-user project dir.
pub fn default_ew_state() -> Option<PathBuf> {
    #[cfg(windows)]
    {
        Some(dirs::config_dir()?.join("entangledworlds").join("data").join("save_state"))
    }
    #[cfg(not(windows))]
    {
        Some(dirs::data_dir()?.join("entangledworlds").join("save_state"))
    }
}
