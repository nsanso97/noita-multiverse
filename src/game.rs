use std::io;
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

pub const NOITA: &str = "noita.exe";
const STEAM_URL: &str = "steam://rungameid/881100";

#[derive(Clone, Copy, Default, PartialEq, Eq, Debug)]
pub struct Running {
    pub noita: bool,
    pub proxy: bool,
}

fn proxy_name(proxy_exe: Option<&Path>) -> Option<String> {
    Some(proxy_exe?.file_name()?.to_string_lossy().to_lowercase())
}

pub fn status(proxy_exe: Option<&Path>) -> Running {
    let procs = processes();
    let proxy = proxy_name(proxy_exe);
    Running {
        noita: procs.iter().any(|(_, n)| name_matches(n, NOITA)),
        proxy: proxy.is_some_and(|p| procs.iter().any(|(_, n)| name_matches(n, &p))),
    }
}

/// Linux truncates /proc comm to 15 bytes.
fn name_matches(found: &str, want: &str) -> bool {
    let found = found.to_lowercase();
    found == want || (found.len() == 15 && want.starts_with(&found))
}

fn pids(name: &str) -> Vec<u32> {
    processes().into_iter().filter(|(_, n)| name_matches(n, name)).map(|(p, _)| p).collect()
}

#[cfg(not(windows))]
fn processes() -> Vec<(u32, String)> {
    std::fs::read_dir("/proc")
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| {
            let pid: u32 = e.file_name().to_str()?.parse().ok()?;
            let comm = std::fs::read_to_string(e.path().join("comm")).ok()?;
            Some((pid, comm.trim().to_string()))
        })
        .collect()
}

#[cfg(windows)]
fn hidden(cmd: &mut Command) -> &mut Command {
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    cmd.creation_flags(CREATE_NO_WINDOW)
}

#[cfg(windows)]
fn processes() -> Vec<(u32, String)> {
    let out = hidden(&mut Command::new("tasklist")).args(["/FO", "CSV", "/NH"]).output();
    let Ok(out) = out else { return Vec::new() };
    String::from_utf8_lossy(&out.stdout)
        .lines()
        .filter_map(|l| {
            let f: Vec<&str> = l.split("\",\"").collect();
            let name = f.first()?.trim_start_matches('"').to_string();
            let pid = f.get(1)?.parse().ok()?;
            Some((pid, name))
        })
        .collect()
}

fn signal(pid: u32, force: bool) {
    #[cfg(not(windows))]
    let _ = Command::new("kill")
        .args([if force { "-KILL" } else { "-TERM" }, &pid.to_string()])
        .stderr(Stdio::null())
        .status();
    #[cfg(windows)]
    {
        let pid = pid.to_string();
        let mut args = vec!["/PID", pid.as_str()];
        if force {
            args.push("/F");
        }
        let _ = hidden(&mut Command::new("taskkill")).args(args).stdout(Stdio::null()).status();
    }
}

/// Ask nicely, then force after `grace`. Returns once no process with `name` remains.
pub fn close(name: &str, grace: Duration) -> io::Result<()> {
    let start = Instant::now();
    let mut forced = false;
    for pid in pids(name) {
        signal(pid, false);
    }
    loop {
        let left = pids(name);
        if left.is_empty() {
            return Ok(());
        }
        if !forced && start.elapsed() >= grace {
            left.iter().for_each(|&p| signal(p, true));
            forced = true;
        }
        if start.elapsed() >= grace * 3 {
            return Err(io::Error::other(format!("{name} did not exit")));
        }
        std::thread::sleep(Duration::from_millis(250));
    }
}

pub fn close_proxy(proxy_exe: Option<&Path>, grace: Duration) -> io::Result<()> {
    match proxy_name(proxy_exe) {
        Some(n) => close(&n, grace),
        None => Ok(()),
    }
}

pub fn launch_steam() -> io::Result<()> {
    #[cfg(not(windows))]
    let mut cmd = {
        let mut c = Command::new("xdg-open");
        c.arg(STEAM_URL);
        c
    };
    #[cfg(windows)]
    let mut cmd = {
        let mut c = Command::new("cmd");
        hidden(&mut c).args(["/C", "start", "", STEAM_URL]);
        c
    };
    detach(&mut cmd)
}

pub fn launch_proxy(exe: &Path) -> io::Result<()> {
    let mut cmd = Command::new(exe);
    if let Some(dir) = exe.parent() {
        cmd.current_dir(dir);
    }
    detach(&mut cmd)
}

/// Spawn and reap in the background so no zombie is left.
fn detach(cmd: &mut Command) -> io::Result<()> {
    let mut child = cmd.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn()?;
    std::thread::spawn(move || child.wait());
    Ok(())
}
