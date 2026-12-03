use anyhow::{bail, Context, Result};
use std::ffi::OsStr;
use std::io::{Read, Write};
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

pub const SAFE_PATH: &str = "/usr/local/bin:/usr/bin";
pub const XDG_OPEN: &str = "/usr/bin/xdg-open";
pub const ENGINE: &str = "/usr/bin/linux-wallpaperengine";
pub const KERERU: &str = "/usr/bin/kereru";
const MIN_KB: u64 = 4 * 1024 * 1024;

pub fn flag(name: &str) -> Option<bool> {
    match std::env::var(name).ok()?.as_str() {
        "1" => Some(true),
        "0" => Some(false),
        _ => None,
    }
}

pub fn euid() -> u32 {
    unsafe { libc::geteuid() }
}

fn xdg_dir(var: &str, fallback: &str) -> Option<PathBuf> {
    std::env::var_os(var)
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .or_else(|| home().map(|h| h.join(fallback)))
}

pub fn home() -> Option<PathBuf> {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
}

pub fn config_home() -> Option<PathBuf> {
    xdg_dir("XDG_CONFIG_HOME", ".config")
}

pub fn cache_home() -> Option<PathBuf> {
    xdg_dir("XDG_CACHE_HOME", ".cache")
}

pub fn state_home() -> Option<PathBuf> {
    xdg_dir("XDG_STATE_HOME", ".local/state")
}

pub fn data_home() -> Option<PathBuf> {
    xdg_dir("XDG_DATA_HOME", ".local/share")
}

pub fn runtime_dir() -> Option<PathBuf> {
    let dir = PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR")?);
    let meta = std::fs::symlink_metadata(&dir).ok()?;
    let private = meta.is_dir() && meta.uid() == euid() && meta.mode() & 0o077 == 0;
    (dir.is_absolute() && private).then_some(dir)
}

pub fn read_limited(path: &Path, limit: u64) -> Option<String> {
    let f = std::fs::File::open(path).ok()?;
    if !f.metadata().ok()?.is_file() {
        return None;
    }
    let mut buf = Vec::new();
    f.take(limit).read_to_end(&mut buf).ok()?;
    Some(String::from_utf8_lossy(&buf).into_owned())
}

pub fn private_dir(dir: &Path) -> Result<()> {
    if std::fs::symlink_metadata(dir).is_err() {
        std::fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(dir)
            .with_context(|| format!("couldn't create {}", dir.display()))?;
    }
    let meta = std::fs::symlink_metadata(dir)?;
    if meta.file_type().is_symlink() || !meta.is_dir() || meta.uid() != euid() {
        bail!("{} is not a folder owned by you", dir.display());
    }
    Ok(())
}

pub fn write_private(path: &Path, data: &[u8]) -> Result<()> {
    let dir = path.parent().context("bad path")?;
    private_dir(dir)?;
    let name = path.file_name().context("bad path")?.to_string_lossy();
    let tmp = dir.join(format!(".{name}.{}.tmp", std::process::id()));
    let _ = std::fs::remove_file(&tmp);
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW)
        .open(&tmp)
        .with_context(|| format!("couldn't write {}", tmp.display()))?;
    let written = f.write_all(data).and_then(|_| f.sync_all());
    drop(f);
    if let Err(e) = written.and_then(|_| std::fs::rename(&tmp, path)) {
        let _ = std::fs::remove_file(&tmp);
        return Err(e.into());
    }
    Ok(())
}

pub fn open_private_log(path: &Path) -> Result<std::fs::File> {
    let dir = path.parent().context("bad path")?;
    private_dir(dir)?;
    let _ = std::fs::remove_file(path);
    std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW)
        .open(path)
        .with_context(|| format!("couldn't open {}", path.display()))
}

pub fn spawn_detached<I, S>(bin: &str, args: I) -> bool
where
    I: IntoIterator<Item = S>,
    S: AsRef<OsStr>,
{
    let child = Command::new(bin)
        .env("PATH", SAFE_PATH)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn();
    match child {
        Ok(mut c) => {
            std::thread::spawn(move || {
                let _ = c.wait();
            });
            true
        }
        Err(_) => false,
    }
}

extern "C" {
    fn signal(sig: i32, handler: usize) -> usize;
}

pub fn reset_sigpipe() {
    unsafe {
        signal(13, 0);
    }
}

pub fn self_exe() -> String {
    if Path::new(KERERU).is_file() {
        return KERERU.to_string();
    }
    std::env::current_exe()
        .ok()
        .filter(|p| p.is_file())
        .map(|p| p.to_string_lossy().into_owned())
        .unwrap_or_default()
}

pub fn open_url(url: &str) {
    let desktop = std::env::var("XDG_CURRENT_DESKTOP").unwrap_or_default();
    let mut c = Command::new(XDG_OPEN);
    c.env("PATH", SAFE_PATH)
        .arg(url)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .process_group(0);
    if !xdg_knows(&desktop) {
        c.env("XDG_CURRENT_DESKTOP", "X-Generic");
    }
    if let Ok(mut child) = c.spawn() {
        let pid = child.id() as i32;
        std::thread::spawn(move || {
            let start = std::time::Instant::now();
            while start.elapsed() < std::time::Duration::from_secs(20) {
                if child.try_wait().ok().flatten().is_some() {
                    return;
                }
                std::thread::sleep(std::time::Duration::from_millis(250));
            }
            unsafe {
                libc::kill(-pid, libc::SIGKILL);
            }
            let _ = child.wait();
        });
    }
}

pub fn xdg_knows(desktop: &str) -> bool {
    matches!(
        desktop,
        "Cinnamon"
            | "X-Cinnamon"
            | "ENLIGHTENMENT"
            | "KDE"
            | "DEEPIN"
            | "Deepin"
            | "deepin"
            | "LXDE"
            | "LXQt"
            | "MATE"
            | "XFCE"
            | "X-Generic"
    ) || desktop.starts_with("GNOME")
}

pub fn on_battery() -> bool {
    on_battery_in(Path::new("/sys/class/power_supply"))
}

pub fn on_battery_in(root: &Path) -> bool {
    let Ok(entries) = std::fs::read_dir(root) else {
        return false;
    };
    let mut battery = false;
    for e in entries.flatten() {
        let p = e.path();
        let read = |f: &str| {
            std::fs::read_to_string(p.join(f))
                .map(|s| s.trim().to_string())
                .unwrap_or_default()
        };
        match read("type").as_str() {
            "Mains" | "USB" if read("online") == "1" => return false,
            "Battery" if read("scope") != "Device" && read("status") == "Discharging" => {
                battery = true;
            }
            _ => {}
        }
    }
    battery
}

fn hypr_socket() -> Option<PathBuf> {
    let sig = std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE")?;
    let p = runtime_dir()?.join("hypr").join(sig).join(".socket.sock");
    p.exists().then_some(p)
}

pub fn hypr_event_matters(line: &str) -> bool {
    let name = line.split_once(">>").map_or(line, |(n, _)| n);
    !matches!(
        name,
        "activewindow"
            | "activewindowv2"
            | "windowtitle"
            | "windowtitlev2"
            | "activelayout"
            | "submap"
            | "screencast"
            | "bell"
            | "urgent"
            | "pin"
            | "lockgroups"
            | "ignoregrouplock"
            | ""
    )
}

pub fn hypr_watch(mut changed: impl FnMut() -> bool) {
    use std::io::BufRead;
    let Some(dir) = hypr_socket().and_then(|p| p.parent().map(Path::to_path_buf)) else {
        return;
    };
    let Ok(s) = std::os::unix::net::UnixStream::connect(dir.join(".socket2.sock")) else {
        return;
    };
    for line in std::io::BufReader::new(s).split(b'\n') {
        let Ok(line) = line else { return };
        if line.len() > 64 << 10 {
            continue;
        }
        if hypr_event_matters(&String::from_utf8_lossy(&line)) && !changed() {
            return;
        }
    }
}

pub fn kde() -> bool {
    std::env::var("XDG_CURRENT_DESKTOP")
        .unwrap_or_default()
        .split(':')
        .any(|d| d.eq_ignore_ascii_case("kde"))
        && Path::new("/usr/bin/plasma-apply-colorscheme").exists()
}

pub fn hyprland() -> bool {
    hypr_socket().is_some()
}

fn hypr_query(cmd: &str) -> Option<String> {
    let mut s = std::os::unix::net::UnixStream::connect(hypr_socket()?).ok()?;
    let t = Some(std::time::Duration::from_millis(500));
    s.set_read_timeout(t).ok()?;
    s.set_write_timeout(t).ok()?;
    s.write_all(cmd.as_bytes()).ok()?;
    let mut out = String::new();
    s.take(4 << 20).read_to_string(&mut out).ok()?;
    Some(out)
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Covered {
    pub fullscreen: bool,
    pub windows: bool,
}

pub fn covered_in(monitors: &str, clients: &str) -> Option<Covered> {
    let monitors: serde_json::Value = serde_json::from_str(monitors).ok()?;
    let clients: serde_json::Value = serde_json::from_str(clients).ok()?;
    let mut shown = Vec::new();
    for m in monitors.as_array()? {
        if m["disabled"].as_bool() == Some(true) {
            continue;
        }
        for k in ["activeWorkspace", "specialWorkspace"] {
            if let Some(id) = m[k]["id"].as_i64().filter(|id| *id != 0) {
                shown.push(id);
            }
        }
    }
    let mut out = Covered::default();
    for c in clients.as_array()? {
        let visible = c["mapped"].as_bool() != Some(false)
            && c["hidden"].as_bool() != Some(true)
            && c["workspace"]["id"]
                .as_i64()
                .is_some_and(|id| shown.contains(&id));
        if visible {
            out.windows = true;
            out.fullscreen |= c["fullscreen"].as_i64().unwrap_or(0) >= 2;
        }
    }
    Some(out)
}

pub fn hypr_covered() -> Option<Covered> {
    covered_in(&hypr_query("j/monitors")?, &hypr_query("j/clients")?)
}

pub fn layer_pids_in(layers: &str) -> Vec<i32> {
    let Ok(v) = serde_json::from_str::<serde_json::Value>(layers) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for m in v.as_object().into_iter().flat_map(|o| o.values()) {
        for list in m["levels"].as_object().into_iter().flat_map(|o| o.values()) {
            for l in list.as_array().into_iter().flatten() {
                if let Some(p) = l["pid"].as_i64().and_then(|p| i32::try_from(p).ok()) {
                    if p > 1 && !out.contains(&p) {
                        out.push(p);
                    }
                }
            }
        }
    }
    out
}

pub fn hypr_layer_pids() -> Option<Vec<i32>> {
    Some(layer_pids_in(&hypr_query("j/layers")?))
}

pub fn mem_total_kb(meminfo: &str) -> Option<u64> {
    meminfo
        .lines()
        .find_map(|l| l.strip_prefix("MemTotal:"))
        .and_then(|v| v.split_whitespace().next())
        .and_then(|v| v.parse().ok())
}

pub fn software_gl(get: impl Fn(&str) -> Option<String>) -> bool {
    if get("LIBGL_ALWAYS_SOFTWARE").is_some_and(|v| !v.is_empty() && v != "0") {
        return true;
    }
    if get("GALLIUM_DRIVER").is_some_and(|v| v == "llvmpipe" || v == "softpipe") {
        return true;
    }
    get("SLINT_BACKEND").is_some_and(|v| v.contains("software"))
}

fn render_node() -> bool {
    std::fs::read_dir("/dev/dri")
        .map(|d| {
            d.flatten()
                .any(|e| e.file_name().to_string_lossy().starts_with("renderD"))
        })
        .unwrap_or(false)
}

pub fn low_end() -> bool {
    if let Some(forced) = flag("KERERU_LOW_END") {
        return forced;
    }
    if software_gl(|k| std::env::var(k).ok()) {
        return true;
    }
    let mem = std::fs::read_to_string("/proc/meminfo")
        .ok()
        .and_then(|m| mem_total_kb(&m));
    if mem.is_some_and(|kb| kb < MIN_KB) {
        return true;
    }
    !render_node()
}

fn font_dirs() -> Vec<PathBuf> {
    let mut dirs = vec![
        PathBuf::from("/usr/share/fonts"),
        PathBuf::from("/usr/local/share/fonts"),
    ];
    if let Some(data) = data_home() {
        dirs.push(data.join("fonts"));
    }
    if let Some(h) = home() {
        dirs.push(h.join(".fonts"));
    }
    dirs
}

pub fn symbols_font() -> bool {
    if let Some(forced) = flag("KERERU_SYMBOLS") {
        return forced;
    }
    let is_symbols = |p: &Path| {
        p.file_name()
            .map(|n| n.to_string_lossy().starts_with("MaterialSymbolsRounded"))
            .unwrap_or(false)
    };
    for dir in font_dirs() {
        let Ok(entries) = std::fs::read_dir(&dir) else {
            continue;
        };
        for e in entries.flatten() {
            let p = e.path();
            if is_symbols(&p) {
                return true;
            }
            if e.file_type().is_ok_and(|t| t.is_dir()) {
                if let Ok(sub) = std::fs::read_dir(&p) {
                    if sub.flatten().any(|s| is_symbols(&s.path())) {
                        return true;
                    }
                }
            }
        }
    }
    false
}

pub fn theme_mode() -> i32 {
    match std::env::var("KERERU_THEME").as_deref() {
        Ok("dark") => 1,
        Ok("light") => 2,
        _ => 0,
    }
}

pub fn clean_text(s: &str, max: usize) -> String {
    let mut out: String = s
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    if out.chars().count() > max {
        out = out.chars().take(max.saturating_sub(1)).collect();
        out.push('…');
    }
    out
}

#[cfg(test)]
mod tests {

    #[test]
    fn unknown_desktops_skip_xprop() {
        assert!(!xdg_knows("Hyprland"));
        assert!(!xdg_knows("niri"));
        assert!(!xdg_knows(""));
        assert!(xdg_knows("KDE"));
        assert!(xdg_knows("GNOME-Flashback"));
    }

    #[test]
    fn hypr_events_that_cannot_change_coverage_are_ignored() {
        for l in [
            "activewindow>>kitty,~",
            "activewindowv2>>55aa",
            "windowtitlev2>>55aa,vim",
            "activelayout>>kb,us",
            "",
        ] {
            assert!(!hypr_event_matters(l), "{l}");
        }
        for l in [
            "workspace>>2",
            "fullscreen>>1",
            "openwindow>>55aa,1,kitty,~",
            "closewindow>>55aa",
            "movewindowv2>>55aa,2,2",
            "activespecial>>special:term,DP-1",
            "monitorremoved>>HDMI-A-1",
            "minimized>>55aa,1",
            "configreloaded>>",
        ] {
            assert!(hypr_event_matters(l), "{l}");
        }
    }

    #[test]
    fn layer_pids_are_read_from_every_level() {
        let j = r#"{"HDMI-A-1":{"levels":{"0":[{"namespace":"shell-background","pid":20}],"1":[{"namespace":"linux-wallpaperengine","pid":31},{"namespace":"x","pid":20}],"2":[]}},"DP-1":{"levels":{"1":[{"pid":1},{"pid":44}]}}}"#;
        let mut got = layer_pids_in(j);
        got.sort();
        assert_eq!(got, [20, 31, 44]);
        assert!(layer_pids_in("not json").is_empty());
    }

    #[test]
    fn hypr_covered_only_on_shown_workspaces() {
        let mons = r#"[{"name":"eDP-1","activeWorkspace":{"id":1},"specialWorkspace":{"id":0}},{"name":"HDMI-A-1","disabled":true,"activeWorkspace":{"id":5},"specialWorkspace":{"id":0}}]"#;
        let c = |ws: i64, fs: i64| {
            format!(
                r#"[{{"workspace":{{"id":{ws}}},"fullscreen":{fs},"hidden":false,"mapped":true}}]"#
            )
        };
        let cov = |f: bool, w: bool| {
            Some(Covered {
                fullscreen: f,
                windows: w,
            })
        };
        assert_eq!(covered_in(mons, &c(1, 2)), cov(true, true));
        assert_eq!(covered_in(mons, &c(1, 1)), cov(false, true));
        assert_eq!(covered_in(mons, &c(1, 0)), cov(false, true));
        assert_eq!(covered_in(mons, &c(2, 2)), cov(false, false));
        assert_eq!(covered_in(mons, &c(5, 2)), cov(false, false));
        assert_eq!(covered_in(mons, "[]"), cov(false, false));
        assert_eq!(covered_in(mons, "nope"), None);
    }
    use super::*;

    fn supply(root: &Path, name: &str, files: &[(&str, &str)]) {
        let d = root.join(name);
        std::fs::create_dir_all(&d).unwrap();
        for (k, v) in files {
            std::fs::write(d.join(k), v).unwrap();
        }
    }

    fn scratch(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("kereru-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn battery_only_when_discharging_without_mains() {
        let d = scratch("bat1");
        supply(
            &d,
            "BAT0",
            &[("type", "Battery"), ("status", "Discharging")],
        );
        assert!(on_battery_in(&d));
        supply(&d, "AC", &[("type", "Mains"), ("online", "1")]);
        assert!(!on_battery_in(&d));
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn peripheral_batteries_and_desktops_are_not_on_battery() {
        let d = scratch("bat2");
        assert!(!on_battery_in(&d));
        supply(
            &d,
            "hidpp_battery_0",
            &[
                ("type", "Battery"),
                ("scope", "Device"),
                ("status", "Discharging"),
            ],
        );
        assert!(!on_battery_in(&d));
        supply(&d, "BAT1", &[("type", "Battery"), ("status", "Full")]);
        assert!(!on_battery_in(&d));
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn clean_text_strips_controls_and_truncates() {
        assert_eq!(clean_text("a\u{1b}[31mb\nc", 50), "a [31mb c");
        assert_eq!(clean_text("abcdef", 4), "abc…");
        assert_eq!(clean_text("  x   y ", 10), "x y");
    }

    #[test]
    fn software_gl_detection() {
        assert!(software_gl(
            |k| (k == "GALLIUM_DRIVER").then(|| "llvmpipe".into())
        ));
        assert!(!software_gl(|_| None));
    }
}
