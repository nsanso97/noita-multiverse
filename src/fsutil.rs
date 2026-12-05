use std::fs;
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

/// A logical tree: each item places `src` (file or dir) at `rel` inside a target dir.
pub type Layout = Vec<(PathBuf, PathBuf)>;

pub fn copy_all(src: &Path, dst: &Path) -> io::Result<()> {
    let meta = fs::symlink_metadata(src)?;
    if meta.is_dir() {
        fs::create_dir_all(dst)?;
        for e in fs::read_dir(src)? {
            let e = e?;
            copy_all(&e.path(), &dst.join(e.file_name()))?;
        }
    } else {
        if let Some(p) = dst.parent() {
            fs::create_dir_all(p)?;
        }
        fs::copy(src, dst)?;
    }
    Ok(())
}

pub fn copy_layout(layout: &Layout, dst: &Path) -> io::Result<()> {
    fs::create_dir_all(dst)?;
    for (rel, src) in layout {
        copy_all(src, &dst.join(rel))?;
    }
    Ok(())
}

/// Layout of a dir's direct children.
pub fn children(dir: &Path, prefix: &Path) -> io::Result<Layout> {
    let mut out = Vec::new();
    if !dir.exists() {
        return Ok(out);
    }
    for e in fs::read_dir(dir)? {
        let e = e?;
        out.push((prefix.join(e.file_name()), e.path()));
    }
    Ok(out)
}

fn walk(rel: &Path, src: &Path, out: &mut Vec<(String, PathBuf)>) -> io::Result<()> {
    let meta = fs::symlink_metadata(src)?;
    if meta.is_dir() {
        for e in fs::read_dir(src)? {
            let e = e?;
            walk(&rel.join(e.file_name()), &e.path(), out)?;
        }
    } else {
        let key = rel.to_string_lossy().replace('\\', "/");
        out.push((key, src.to_path_buf()));
    }
    Ok(())
}

fn files(layout: &Layout) -> io::Result<Vec<(String, PathBuf)>> {
    let mut out = Vec::new();
    for (rel, src) in layout {
        walk(rel, src, &mut out)?;
    }
    out.sort();
    Ok(out)
}

/// Content hash, independent of where the tree lives.
pub fn hash_layout(layout: &Layout) -> io::Result<String> {
    let mut h = blake3::Hasher::new();
    let mut buf = vec![0u8; 1 << 16];
    for (key, path) in files(layout)? {
        h.update(key.as_bytes());
        h.update(&[0]);
        let mut f = fs::File::open(&path)?;
        h.update(&f.metadata()?.len().to_le_bytes());
        loop {
            let n = f.read(&mut buf)?;
            if n == 0 {
                break;
            }
            h.update(&buf[..n]);
        }
    }
    Ok(h.finalize().to_hex()[..16].to_string())
}

pub type Fingerprint = Vec<(String, u64, Option<SystemTime>)>;

pub fn fingerprint(layout: &Layout) -> io::Result<Fingerprint> {
    let mut out = Vec::new();
    for (key, path) in files(layout)? {
        let m = fs::metadata(&path)?;
        out.push((key, m.len(), m.modified().ok()));
    }
    Ok(out)
}

/// Copy while the source may be written to: retry until sizes and mtimes hold still.
pub fn copy_consistent(
    make_layout: &dyn Fn() -> io::Result<Layout>,
    dst: &Path,
    check: bool,
) -> io::Result<()> {
    const RETRIES: u32 = 3;
    for attempt in 0..=RETRIES {
        let layout = make_layout()?;
        let before = fingerprint(&layout)?;
        let res = copy_layout(&layout, dst);
        let after = make_layout().and_then(|l| fingerprint(&l));
        match (res, after) {
            (Ok(()), Ok(after)) if !check || after == before => return Ok(()),
            _ => {
                let _ = fs::remove_dir_all(dst);
                if attempt < RETRIES {
                    std::thread::sleep(Duration::from_secs(3));
                }
            }
        }
    }
    Err(io::Error::other("save kept changing during copy"))
}

/// Replace `target` with `new_dir` (a sibling) via renames.
pub fn swap_in(target: &Path, new_dir: &Path) -> io::Result<()> {
    let old = sibling(target, "mv-old");
    if old.exists() {
        fs::remove_dir_all(&old)?;
    }
    if target.exists() {
        fs::rename(target, &old)?;
    }
    if let Err(e) = fs::rename(new_dir, target) {
        if old.exists() {
            let _ = fs::rename(&old, target);
        }
        return Err(e);
    }
    if old.exists() {
        fs::remove_dir_all(&old)?;
    }
    Ok(())
}

pub fn sibling(path: &Path, tag: &str) -> PathBuf {
    let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    path.with_file_name(format!("{name}.{tag}"))
}

pub fn fresh_dir(path: &Path) -> io::Result<()> {
    if path.exists() {
        fs::remove_dir_all(path)?;
    }
    fs::create_dir_all(path)
}
