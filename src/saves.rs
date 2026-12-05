use crate::fsutil::{self, Layout};
use serde::{Deserialize, Serialize};
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

const PERSISTENT: &str = "persistent";
const STATS: &str = "stats";
const DATA: &str = "data";
const META: &str = "meta.json";

#[derive(Clone, Copy, PartialEq, Eq, Debug, Serialize, Deserialize)]
pub enum Kind {
    Run,
    Unlocks,
    Ew,
}

impl Kind {
    pub const ALL: [Kind; 3] = [Kind::Run, Kind::Unlocks, Kind::Ew];

    pub fn dir(self) -> &'static str {
        match self {
            Kind::Run => "runs",
            Kind::Unlocks => "unlocks",
            Kind::Ew => "ew",
        }
    }
    pub fn label(self) -> &'static str {
        match self {
            Kind::Run => "Run",
            Kind::Unlocks => "Unlocks",
            Kind::Ew => "Entangled Worlds",
        }
    }
}

/// Where the live game state is.
#[derive(Clone)]
pub struct Live {
    pub save00: PathBuf,
    pub ew_state: Option<PathBuf>,
}

/// Top-level save00 entries that belong to the run: all but unlocks and stats.
fn is_run(name: &str) -> bool {
    name != PERSISTENT && name != STATS
}

impl Live {
    fn run_layout(&self, prefix: &Path) -> io::Result<Layout> {
        Ok(fsutil::children(&self.save00, prefix)?
            .into_iter()
            .filter(|(rel, _)| is_run(&rel.file_name().unwrap_or_default().to_string_lossy()))
            .collect())
    }

    fn ew_dir(&self) -> io::Result<&Path> {
        self.ew_state
            .as_deref()
            .ok_or_else(|| io::Error::other("Entangled Worlds save_state path not set"))
    }

    pub fn layout(&self, kind: Kind) -> io::Result<Layout> {
        match kind {
            Kind::Run => self.run_layout(Path::new("")),
            Kind::Unlocks => fsutil::children(&self.save00.join(PERSISTENT), Path::new("")),
            Kind::Ew => {
                let mut l = self.run_layout(Path::new("run"))?;
                l.extend(fsutil::children(self.ew_dir()?, Path::new("save_state"))?);
                Ok(l)
            }
        }
    }

    /// Guess, unverified: a dead or fresh save00 has no player.xml.
    pub fn has_run(&self) -> bool {
        self.save00.join("player.xml").exists()
    }

    pub fn is_empty(&self, kind: Kind) -> bool {
        match kind {
            Kind::Run | Kind::Ew => !self.has_run(),
            Kind::Unlocks => self.layout(kind).map(|l| l.is_empty()).unwrap_or(true),
        }
    }

    pub fn hash(&self, kind: Kind) -> io::Result<String> {
        fsutil::hash_layout(&self.layout(kind)?)
    }

    /// Write `data` (a stored save's data dir) into the live state.
    pub fn restore(&self, kind: Kind, data: &Path) -> io::Result<()> {
        match kind {
            Kind::Run => self.restore_save00(is_run, fsutil::children(data, Path::new(""))?),
            Kind::Unlocks => {
                self.restore_save00(|n| n == PERSISTENT, vec![(PERSISTENT.into(), data.to_path_buf())])
            }
            Kind::Ew => {
                self.restore_save00(is_run, fsutil::children(&data.join("run"), Path::new(""))?)?;
                let target = self.ew_dir()?;
                let tmp = fsutil::sibling(target, "mv-new");
                fsutil::fresh_dir(&tmp)?;
                fsutil::copy_layout(&fsutil::children(&data.join("save_state"), Path::new(""))?, &tmp)?;
                fsutil::swap_in(target, &tmp)
            }
        }
    }

    /// Build a new save00 from the live entries we keep plus `incoming`, then swap it in.
    /// `replaced(name)` says which top-level live entries are dropped.
    fn restore_save00(&self, replaced: impl Fn(&str) -> bool, incoming: Layout) -> io::Result<()> {
        let tmp = fsutil::sibling(&self.save00, "mv-new");
        fsutil::fresh_dir(&tmp)?;
        let keep: Layout = fsutil::children(&self.save00, Path::new(""))?
            .into_iter()
            .filter(|(rel, _)| !replaced(&rel.to_string_lossy()))
            .collect();
        fsutil::copy_layout(&keep, &tmp)?;
        fsutil::copy_layout(&incoming, &tmp)?;
        fsutil::swap_in(&self.save00, &tmp)
    }
}

#[derive(Serialize, Deserialize, Clone)]
pub struct Meta {
    pub kind: Kind,
    pub created: String,
    pub hash: String,
    #[serde(default)]
    pub note: String,
}

#[derive(Clone)]
pub struct Entry {
    pub name: String,
    pub path: PathBuf,
    pub meta: Meta,
}

impl Entry {
    pub fn data(&self) -> PathBuf {
        self.path.join(DATA)
    }
}

pub struct Store {
    pub root: PathBuf,
}

fn now() -> String {
    chrono::Local::now().format("%Y-%m-%d %H:%M:%S").to_string()
}

pub fn valid_name(name: &str) -> bool {
    let n = name.trim();
    !n.is_empty()
        && n != "."
        && n != ".."
        && !n.chars().any(|c| matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|'))
}

impl Store {
    pub fn named_dir(&self, kind: Kind) -> PathBuf {
        self.root.join(kind.dir())
    }
    pub fn recent_dir(&self, kind: Kind) -> PathBuf {
        self.root.join("recent").join(kind.dir())
    }
    pub fn autosave_dir(&self) -> PathBuf {
        self.root.join("autosave")
    }

    fn read_entry(path: &Path) -> Option<Entry> {
        let meta: Meta = serde_json::from_str(&fs::read_to_string(path.join(META)).ok()?).ok()?;
        Some(Entry {
            name: path.file_name()?.to_string_lossy().into_owned(),
            path: path.to_path_buf(),
            meta,
        })
    }

    /// Newest first.
    pub fn list_in(dir: &Path) -> Vec<Entry> {
        let mut v: Vec<Entry> = fs::read_dir(dir)
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|e| Self::read_entry(&e.path()))
            .collect();
        v.sort_by(|a, b| b.meta.created.cmp(&a.meta.created).then(b.name.cmp(&a.name)));
        v
    }

    pub fn list(&self, kind: Kind) -> Vec<Entry> {
        Self::list_in(&self.named_dir(kind))
    }
    pub fn recent(&self, kind: Kind) -> Vec<Entry> {
        Self::list_in(&self.recent_dir(kind))
    }
    pub fn autosave(&self) -> Option<Entry> {
        Self::read_entry(&self.autosave_dir())
    }

    /// Copy the live state into `dest`, replacing it only once the copy is complete.
    fn capture(&self, live: &Live, kind: Kind, dest: &Path, check: bool, note: &str) -> io::Result<Meta> {
        let tmp = fsutil::sibling(dest, "mv-new");
        fsutil::fresh_dir(&tmp)?;
        let data = tmp.join(DATA);
        fsutil::copy_consistent(&|| live.layout(kind), &data, check)?;
        let hash = fsutil::hash_layout(&fsutil::children(&data, Path::new(""))?)?;
        let meta = Meta { kind, created: now(), hash, note: note.to_string() };
        fs::write(tmp.join(META), serde_json::to_string_pretty(&meta)?)?;
        fsutil::swap_in(dest, &tmp)?;
        Ok(meta)
    }

    pub fn save_named(&self, live: &Live, kind: Kind, name: &str, check: bool) -> io::Result<Meta> {
        let name = name.trim();
        if !valid_name(name) {
            return Err(io::Error::other(format!("invalid name: {name:?}")));
        }
        let dest = self.named_dir(kind).join(name);
        if dest.exists() {
            return Err(io::Error::other(format!("a save named {name:?} already exists")));
        }
        fs::create_dir_all(self.named_dir(kind))?;
        self.capture(live, kind, &dest, check, "")
    }

    /// Back up the live state to Recent unless it is empty or already stored unchanged.
    /// Returns a description of what happened.
    pub fn backup_to_recent(
        &self,
        live: &Live,
        kind: Kind,
        loaded_from: Option<&crate::config::Loaded>,
        limit: usize,
    ) -> io::Result<String> {
        if live.is_empty(kind) {
            return Ok("live state empty, no backup needed".into());
        }
        let hash = live.hash(kind)?;
        let known = self
            .list(kind)
            .into_iter()
            .chain(self.recent(kind).into_iter().take(1))
            .find(|e| e.meta.hash == hash);
        if let Some(e) = known {
            return Ok(format!("live state unchanged from {:?}, no backup needed", e.name));
        }
        let note = match loaded_from {
            Some(l) if l.hash != hash => format!("loaded from {}, then played", l.name),
            Some(l) => format!("loaded from {}", l.name),
            None => String::new(),
        };
        let dir = self.recent_dir(kind);
        fs::create_dir_all(&dir)?;
        let base = chrono::Local::now().format("%Y%m%d-%H%M%S").to_string();
        let stamp = (0..)
            .map(|i| if i == 0 { base.clone() } else { format!("{base}-{i:02}") })
            .find(|s| !dir.join(s).exists())
            .unwrap();
        self.capture(live, kind, &dir.join(&stamp), false, &note)?;
        for old in self.recent(kind).into_iter().skip(limit.max(1)) {
            fs::remove_dir_all(&old.path)?;
        }
        Ok(format!("backed up live {} to Recent ({stamp})", kind.label()))
    }

    pub fn write_autosave(&self, live: &Live, kind: Kind, check: bool) -> io::Result<Meta> {
        fs::create_dir_all(&self.root)?;
        self.capture(live, kind, &self.autosave_dir(), check, "autosave")
    }

    pub fn delete(&self, e: &Entry) -> io::Result<()> {
        fs::remove_dir_all(&e.path)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::Loaded;

    struct Fx {
        root: PathBuf,
        live: Live,
        store: Store,
    }

    fn put(p: &Path, s: &str) {
        fs::create_dir_all(p.parent().unwrap()).unwrap();
        fs::write(p, s).unwrap();
    }

    fn read(p: &Path) -> String {
        fs::read_to_string(p).unwrap()
    }

    fn fx(tag: &str) -> Fx {
        let root = std::env::temp_dir().join(format!("nmv-test-{tag}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let save00 = root.join("game/save00");
        put(&save00.join("player.xml"), "player A");
        put(&save00.join("mod_config.xml"), "mods A");
        put(&save00.join("world/chunk_0"), "world A");
        put(&save00.join("persistent/flags/f1"), "unlock A");
        put(&save00.join("stats/s"), "stats A");
        let ew = root.join("ew/save_state");
        put(&ew.join("state.bin"), "ew A");
        Fx {
            live: Live { save00, ew_state: Some(ew) },
            store: Store { root: root.join("store") },
            root,
        }
    }

    impl Drop for Fx {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.root);
        }
    }

    fn set_run(f: &Fx, tag: &str) {
        put(&f.live.save00.join("player.xml"), &format!("player {tag}"));
        put(&f.live.save00.join("mod_config.xml"), &format!("mods {tag}"));
        put(&f.live.save00.join("world/chunk_0"), &format!("world {tag}"));
    }

    #[test]
    fn run_roundtrip_keeps_unlocks_and_stats() {
        let f = fx("run");
        let meta = f.store.save_named(&f.live, Kind::Run, "a", false).unwrap();
        assert_eq!(meta.hash, f.live.hash(Kind::Run).unwrap());
        let data = f.store.named_dir(Kind::Run).join("a/data");
        assert!(data.join("mod_config.xml").exists());
        assert!(!data.join("persistent").exists());
        assert!(!data.join("stats").exists());

        set_run(&f, "B");
        put(&f.live.save00.join("persistent/flags/f1"), "unlock B");
        put(&f.live.save00.join("stats/s"), "stats B");
        let e = f.store.list(Kind::Run).remove(0);
        f.live.restore(Kind::Run, &e.data()).unwrap();

        let s = &f.live.save00;
        assert_eq!(read(&s.join("player.xml")), "player A");
        assert_eq!(read(&s.join("mod_config.xml")), "mods A");
        assert_eq!(read(&s.join("world/chunk_0")), "world A");
        assert_eq!(read(&s.join("persistent/flags/f1")), "unlock B");
        assert_eq!(read(&s.join("stats/s")), "stats B");
        assert!(!fsutil::sibling(s, "mv-new").exists());
        assert!(!fsutil::sibling(s, "mv-old").exists());
    }

    #[test]
    fn unlocks_roundtrip_keeps_run() {
        let f = fx("unl");
        f.store.save_named(&f.live, Kind::Unlocks, "u", false).unwrap();
        assert!(f.store.named_dir(Kind::Unlocks).join("u/data/flags/f1").exists());
        set_run(&f, "B");
        put(&f.live.save00.join("persistent/flags/f1"), "unlock B");
        put(&f.live.save00.join("persistent/flags/f2"), "extra");
        let e = f.store.list(Kind::Unlocks).remove(0);
        f.live.restore(Kind::Unlocks, &e.data()).unwrap();
        let s = &f.live.save00;
        assert_eq!(read(&s.join("persistent/flags/f1")), "unlock A");
        assert!(!s.join("persistent/flags/f2").exists());
        assert_eq!(read(&s.join("player.xml")), "player B");
    }

    #[test]
    fn ew_roundtrip_restores_state_and_run() {
        let f = fx("ew");
        f.store.save_named(&f.live, Kind::Ew, "e", false).unwrap();
        let data = f.store.named_dir(Kind::Ew).join("e/data");
        assert!(data.join("run/player.xml").exists());
        assert!(data.join("save_state/state.bin").exists());
        set_run(&f, "B");
        let ew = f.live.ew_state.clone().unwrap();
        put(&ew.join("state.bin"), "ew B");
        let e = f.store.list(Kind::Ew).remove(0);
        f.live.restore(Kind::Ew, &e.data()).unwrap();
        assert_eq!(read(&ew.join("state.bin")), "ew A");
        assert_eq!(read(&f.live.save00.join("player.xml")), "player A");
        assert_eq!(read(&f.live.save00.join("persistent/flags/f1")), "unlock A");
    }

    #[test]
    fn recent_skips_known_and_trims() {
        let f = fx("rec");
        f.store.save_named(&f.live, Kind::Run, "a", false).unwrap();
        let msg = f.store.backup_to_recent(&f.live, Kind::Run, None, 2).unwrap();
        assert!(msg.contains("unchanged"), "{msg}");
        assert!(f.store.recent(Kind::Run).is_empty());

        let loaded = Loaded { name: "a".into(), hash: f.live.hash(Kind::Run).unwrap() };
        for i in 0..3 {
            set_run(&f, &format!("R{i}"));
            f.store.backup_to_recent(&f.live, Kind::Run, Some(&loaded), 2).unwrap();
        }
        let rec = f.store.recent(Kind::Run);
        assert_eq!(rec.len(), 2);
        assert_eq!(rec[0].meta.note, "loaded from a, then played");
        assert_eq!(read(&rec[0].data().join("player.xml")), "player R2");

        fs::remove_file(f.live.save00.join("player.xml")).unwrap();
        let msg = f.store.backup_to_recent(&f.live, Kind::Run, None, 2).unwrap();
        assert!(msg.contains("empty"), "{msg}");
    }

    #[test]
    fn autosave_single_slot_and_names() {
        let f = fx("auto");
        f.store.write_autosave(&f.live, Kind::Run, true).unwrap();
        set_run(&f, "B");
        f.store.write_autosave(&f.live, Kind::Run, true).unwrap();
        let a = f.store.autosave().unwrap();
        assert_eq!(read(&a.data().join("player.xml")), "player B");
        assert_eq!(fs::read_dir(&f.store.root).unwrap().count(), 1);

        assert!(f.store.save_named(&f.live, Kind::Run, "../x", false).is_err());
        f.store.save_named(&f.live, Kind::Run, "dup", false).unwrap();
        assert!(f.store.save_named(&f.live, Kind::Run, "dup", false).is_err());
    }
}
