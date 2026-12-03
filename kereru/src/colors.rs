use crate::sys;
use image::DynamicImage;
use std::path::{Path, PathBuf};

pub const MAX_W: u32 = 320;
pub const MAX_H: u32 = 180;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Now {
    Playing {
        key: String,
        preview: Option<PathBuf>,
        lock: Option<Lock>,
    },
    Idle,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Lock {
    pub kind: &'static str,
    pub video: Option<PathBuf>,
    pub still: Option<PathBuf>,
}

pub fn shots_dir() -> Option<PathBuf> {
    Some(sys::cache_home()?.join("kereru").join("shots"))
}

pub fn shot_path(key: &str) -> Option<PathBuf> {
    let name: String = key
        .chars()
        .rev()
        .take(96)
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' {
                c
            } else {
                '_'
            }
        })
        .collect::<Vec<_>>()
        .into_iter()
        .rev()
        .collect();
    (!name.is_empty()).then(|| shots_dir().map(|d| d.join(format!("{name}.png"))))?
}

impl Lock {
    pub fn of(item: &crate::library::Item) -> Lock {
        Lock {
            kind: item.kind.label(),
            video: item.video.clone(),
            still: shot_path(&item.key)
                .filter(|p| p.is_file())
                .or_else(|| item.preview.clone()),
        }
    }

    fn value(&self) -> serde_json::Value {
        let mut m = serde_json::Map::new();
        m.insert("kind".into(), self.kind.into());
        for (k, v) in [("video", &self.video), ("still", &self.still)] {
            if let Some(p) = v {
                m.insert(k.into(), p.to_string_lossy().into_owned().into());
            }
        }
        serde_json::Value::Object(m)
    }
}

impl Now {
    fn id(&self) -> Option<&str> {
        match self {
            Now::Playing { key, .. } => Some(key),
            Now::Idle => None,
        }
    }
}

pub fn playing_key<'a>(
    screens: &[(String, PathBuf)],
    key_for: impl Fn(&str) -> Option<&'a str>,
) -> Option<&'a str> {
    screens.first().and_then(|(mon, _)| key_for(mon))
}

pub fn limits() -> image::Limits {
    let mut limits = image::Limits::default();
    limits.max_image_width = Some(8192);
    limits.max_image_height = Some(8192);
    limits.max_alloc = Some(256 << 20);
    limits
}

pub fn open_image(path: &Path) -> Option<DynamicImage> {
    let mut reader = image::ImageReader::open(path)
        .ok()?
        .with_guessed_format()
        .ok()?;
    reader.limits(limits());
    reader.decode().ok()
}

pub fn fit(img: DynamicImage) -> DynamicImage {
    if img.width() > MAX_W || img.height() > MAX_H {
        img.resize(MAX_W, MAX_H, image::imageops::FilterType::Triangle)
    } else {
        img
    }
}

pub fn png(preview: &Path) -> Option<Vec<u8>> {
    let img = fit(open_image(preview)?).to_rgba8();
    let mut out = std::io::Cursor::new(Vec::new());
    img.write_to(&mut out, image::ImageFormat::Png).ok()?;
    Some(out.into_inner())
}

pub fn json(now: &Now, image: Option<&Path>) -> String {
    let v = match now {
        Now::Playing { key, lock, .. } => {
            let mut m = serde_json::Map::new();
            m.insert("playing".into(), true.into());
            m.insert("key".into(), key.as_str().into());
            if let Some(p) = image {
                m.insert("image".into(), p.to_string_lossy().into_owned().into());
            }
            if let Some(l) = lock {
                m.insert("lock".into(), l.value());
            }
            serde_json::Value::Object(m)
        }
        Now::Idle => serde_json::json!({ "playing": false }),
    };
    v.to_string()
}

pub fn dir() -> Option<PathBuf> {
    sys::state_home().map(|d| d.join("kereru"))
}

pub fn write_in(dir: &Path, now: &Now) -> anyhow::Result<()> {
    let image = match now {
        Now::Playing {
            preview: Some(p), ..
        } => png(p).and_then(|data| {
            let path = dir.join("colors.png");
            sys::write_private(&path, &data).ok().map(|_| path)
        }),
        _ => None,
    };
    sys::write_private(
        &dir.join("colors.json"),
        json(now, image.as_deref()).as_bytes(),
    )
}

pub struct Publisher {
    dir: Option<PathBuf>,
    last: Option<Option<(String, bool)>>,
}

impl Publisher {
    pub fn new(dir: Option<PathBuf>) -> Publisher {
        Publisher { dir, last: None }
    }

    pub fn publish(
        &mut self,
        key: Option<&str>,
        lock: bool,
        info: impl FnOnce(&str) -> (Option<PathBuf>, Option<Lock>),
    ) {
        let want = key.map(|k| (k.to_string(), lock));
        if self.last.as_ref() == Some(&want) {
            return;
        }
        let now = match key {
            Some(k) => {
                let (preview, l) = info(k);
                Now::Playing {
                    key: k.to_string(),
                    preview,
                    lock: if lock { l } else { None },
                }
            }
            None => Now::Idle,
        };
        self.write(&now, lock);
    }

    fn write(&mut self, now: &Now, lock: bool) {
        let state = now.id().map(|k| (k.to_string(), lock));
        let Some(dir) = self.dir.as_deref() else {
            return;
        };
        if let Err(e) = write_in(dir, now) {
            eprintln!("kereru: couldn't write colors: {e:#}");
        }
        self.last = Some(state);
    }
}

pub fn accent_of(img: &DynamicImage) -> Option<[u8; 3]> {
    let small = img
        .resize(64, 64, image::imageops::FilterType::Triangle)
        .to_rgb8();
    let mut weight = [0f64; 36];
    let mut sum = [[0f64; 3]; 36];
    for p in small.pixels() {
        let [r, g, b] = p.0.map(|c| c as f64 / 255.0);
        let max = r.max(g).max(b);
        let min = r.min(g).min(b);
        let d = max - min;
        if max < 0.2 || d / max.max(1e-6) < 0.25 {
            continue;
        }
        let h = if max == r {
            ((g - b) / d).rem_euclid(6.0)
        } else if max == g {
            (b - r) / d + 2.0
        } else {
            (r - g) / d + 4.0
        } * 60.0;
        let bin = ((h / 10.0) as usize).min(35);
        let w = d;
        weight[bin] += w;
        for (i, c) in [r, g, b].into_iter().enumerate() {
            sum[bin][i] += c * w;
        }
    }
    let total: f64 = weight.iter().sum();
    let (best, w) = weight
        .iter()
        .enumerate()
        .map(|(i, _)| (i, weight[(i + 35) % 36] + weight[i] + weight[(i + 1) % 36]))
        .max_by(|a, b| a.1.total_cmp(&b.1))?;
    if total <= 0.0 || w < total * 0.08 || w < 0.5 {
        return None;
    }
    let mut rgb = [0f64; 3];
    for bin in [(best + 35) % 36, best, (best + 1) % 36] {
        for i in 0..3 {
            rgb[i] += sum[bin][i];
        }
    }
    let rgb = rgb.map(|c| c / w);
    let max = rgb[0].max(rgb[1]).max(rgb[2]).max(1e-6);
    let min = rgb[0].min(rgb[1]).min(rgb[2]);
    let sat = ((max - min) / max).max(0.45);
    let val = max.clamp(0.6, 0.9);
    let hue_part = rgb.map(|c| {
        if max - min > 1e-6 {
            (c - min) / (max - min)
        } else {
            0.0
        }
    });
    Some(hue_part.map(|t| ((val * (1.0 - sat * (1.0 - t))) * 255.0).round() as u8))
}

pub fn hex(c: [u8; 3]) -> String {
    format!("#{:02x}{:02x}{:02x}", c[0], c[1], c[2])
}

fn to_hsv(c: [u8; 3]) -> (f64, f64, f64) {
    let [r, g, b] = c.map(|v| v as f64 / 255.0);
    let max = r.max(g).max(b);
    let d = max - r.min(g).min(b);
    let h = if d == 0.0 {
        0.0
    } else if max == r {
        ((g - b) / d).rem_euclid(6.0) * 60.0
    } else if max == g {
        ((b - r) / d + 2.0) * 60.0
    } else {
        ((r - g) / d + 4.0) * 60.0
    };
    (h, if max == 0.0 { 0.0 } else { d / max }, max)
}

fn from_hsv(h: f64, s: f64, v: f64) -> [u8; 3] {
    let h = h.rem_euclid(360.0) / 60.0;
    let c = v * s;
    let x = c * (1.0 - (h % 2.0 - 1.0).abs());
    let (r, g, b) = match h as u32 {
        0 => (c, x, 0.0),
        1 => (x, c, 0.0),
        2 => (0.0, c, x),
        3 => (0.0, x, c),
        4 => (x, 0.0, c),
        _ => (c, 0.0, x),
    };
    let m = v - c;
    [r, g, b].map(|t| ((t + m) * 255.0).round().clamp(0.0, 255.0) as u8)
}

fn toward(from: f64, to: f64, t: f64) -> f64 {
    let d = (to - from + 540.0).rem_euclid(360.0) - 180.0;
    from + d * t
}

pub fn term_palette(accent: [u8; 3]) -> Vec<(&'static str, String)> {
    let (ah, as_, _) = to_hsv(accent);
    let sat = (as_ * 0.8).clamp(0.35, 0.6);
    let tint = |s: f64, v: f64| hex(from_hsv(ah, s, v));
    let mut out = vec![
        ("background", tint(0.25, 0.04)),
        ("foreground", tint(0.06, 0.9)),
        ("cursor", hex(accent)),
        ("cursor_text_color", tint(0.25, 0.04)),
        ("selection_background", tint(as_.max(0.4), 0.38)),
        ("selection_foreground", "#ffffff".to_string()),
        ("url_color", hex(accent)),
        ("active_border_color", hex(accent)),
        ("inactive_border_color", tint(0.12, 0.2)),
        ("active_tab_background", hex(accent)),
        ("active_tab_foreground", "#000000".to_string()),
        ("inactive_tab_background", tint(0.2, 0.1)),
        ("inactive_tab_foreground", tint(0.06, 0.6)),
        ("tab_bar_background", tint(0.25, 0.03)),
        ("color0", tint(0.18, 0.14)),
        ("color8", tint(0.1, 0.42)),
        ("color7", tint(0.06, 0.78)),
        ("color15", tint(0.03, 1.0)),
    ];
    let hues = [
        ("color1", "color9", 0.0),
        ("color2", "color10", 135.0),
        ("color3", "color11", 45.0),
        ("color4", "color12", 215.0),
        ("color5", "color13", 295.0),
        ("color6", "color14", 180.0),
    ];
    for (n, b, h) in hues {
        let h = toward(h, ah, 0.2);
        out.push((n, hex(from_hsv(h, sat, 0.86))));
        out.push((b, hex(from_hsv(h, sat * 0.65, 0.96))));
    }
    out
}

pub fn kitty_conf(accent: [u8; 3]) -> String {
    term_palette(accent)
        .into_iter()
        .map(|(k, v)| format!("{k} {v}\n"))
        .collect()
}

fn kitty_dir() -> Option<PathBuf> {
    sys::config_home().map(|d| d.join("kitty"))
}

fn includes_colors(conf: &str) -> bool {
    conf.lines().any(|l| {
        let l = l.trim();
        l.starts_with("include") && l.ends_with("kereru-colors.conf")
    })
}

pub fn kitty_include(conf: &str, read: impl Fn(&str) -> Option<String>) -> Option<String> {
    if includes_colors(conf) {
        return None;
    }
    let nested = conf.lines().any(|l| {
        l.trim()
            .strip_prefix("include ")
            .map(str::trim)
            .filter(|f| f.starts_with('/'))
            .and_then(&read)
            .is_some_and(|c| includes_colors(&c))
    });
    if nested {
        return None;
    }
    let mut out = conf.to_string();
    if !out.is_empty() && !out.ends_with('\n') {
        out.push('\n');
    }
    out.push_str("include kereru-colors.conf\n");
    Some(out)
}

fn kitty_reload() {
    sys::spawn_detached("/usr/bin/pkill", ["-USR1", "-x", "kitty"]);
}

fn kitty_apply(accent: [u8; 3]) {
    let Some(dir) = kitty_dir().filter(|d| d.is_dir()) else {
        return;
    };
    let main = dir.join("kitty.conf");
    if let Some(conf) = sys::read_limited(&main, 1 << 20) {
        if let Some(next) = kitty_include(&conf, |f| {
            sys::read_limited(std::path::Path::new(f), 1 << 20)
        }) {
            let tmp = dir.join(".kitty.conf.kereru");
            if std::fs::write(&tmp, next).is_ok() {
                let _ = std::fs::rename(&tmp, &main);
            }
        }
    }
    let tmp = dir.join(".kereru-colors.conf.tmp");
    if std::fs::write(&tmp, kitty_conf(accent)).is_ok()
        && std::fs::rename(&tmp, dir.join("kereru-colors.conf")).is_ok()
    {
        kitty_reload();
    }
}

fn kitty_clear() {
    let Some(f) = kitty_dir().map(|d| d.join("kereru-colors.conf")) else {
        return;
    };
    if std::fs::remove_file(f).is_ok() {
        kitty_reload();
    }
}

pub struct Accent {
    last: Option<String>,
}

impl Accent {
    pub fn new() -> Accent {
        Accent { last: None }
    }

    pub fn follow(
        &mut self,
        key: Option<&str>,
        on: bool,
        preview: impl FnOnce(&str) -> Option<PathBuf>,
    ) {
        if !on {
            if self.last.take().is_some() {
                std::thread::spawn(kitty_clear);
            }
            return;
        }
        let Some(key) = key else { return };
        if self.last.as_deref() == Some(key) {
            return;
        }
        self.last = Some(key.to_string());
        let Some(path) = preview(key) else { return };
        std::thread::spawn(move || {
            let Some(c) = open_image(&path).as_ref().and_then(accent_of) else {
                return;
            };
            if sys::kde() {
                sys::spawn_detached(
                    "/usr/bin/plasma-apply-colorscheme",
                    ["--accent-color", &hex(c)],
                );
            }
            kitty_apply(c);
        });
    }
}

pub const KDE_LOCK_PLUGIN: &str = "org.fiordland.kereru";

type LockFiles = (Option<PathBuf>, Option<PathBuf>);

fn kde_lock_group(key: &str) -> Vec<String> {
    [
        "--file",
        "kscreenlockerrc",
        "--group",
        "Greeter",
        "--group",
        "Wallpaper",
        "--group",
        KDE_LOCK_PLUGIN,
        "--group",
        "General",
        "--key",
        key,
    ]
    .map(String::from)
    .to_vec()
}

fn kde_lock_set(key: &str, value: Option<&Path>) -> Vec<String> {
    let mut a = kde_lock_group(key);
    match value {
        Some(p) => a.push(p.to_string_lossy().into_owned()),
        None => a.push("--delete".into()),
    }
    a
}

fn kde_lock_plugin(id: &str) -> Vec<String> {
    [
        "--file",
        "kscreenlockerrc",
        "--group",
        "Greeter",
        "--key",
        "WallpaperPlugin",
        id,
    ]
    .map(String::from)
    .to_vec()
}

pub fn kde_lock_writes(
    current: &str,
    previous: &str,
    want: Option<&LockFiles>,
) -> Vec<Vec<String>> {
    match want {
        Some((video, still)) => {
            let mut w = vec![
                kde_lock_set("Video", video.as_deref()),
                kde_lock_set("Still", still.as_deref()),
            ];
            if current != KDE_LOCK_PLUGIN {
                let mut keep = kde_lock_group("Previous");
                keep.push(current.to_string());
                w.push(keep);
                w.push(kde_lock_plugin(KDE_LOCK_PLUGIN));
            }
            w
        }
        None if current == KDE_LOCK_PLUGIN => {
            let back = if previous.is_empty() || previous == KDE_LOCK_PLUGIN {
                "org.kde.image"
            } else {
                previous
            };
            vec![kde_lock_plugin(back)]
        }
        None => Vec::new(),
    }
}

fn kde_lock_installed() -> bool {
    sys::data_home()
        .into_iter()
        .chain([PathBuf::from("/usr/share")])
        .any(|d| {
            d.join("plasma/wallpapers")
                .join(KDE_LOCK_PLUGIN)
                .join("metadata.json")
                .is_file()
        })
}

fn kde_read(args: &[&str]) -> String {
    std::process::Command::new("/usr/bin/kreadconfig6")
        .env("PATH", sys::SAFE_PATH)
        .args(args)
        .stdin(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .unwrap_or_default()
}

fn kde_lock_apply(want: Option<LockFiles>) {
    let current = kde_read(&[
        "--file",
        "kscreenlockerrc",
        "--group",
        "Greeter",
        "--key",
        "WallpaperPlugin",
        "--default",
        "org.kde.image",
    ]);
    let previous = kde_read(&[
        "--file",
        "kscreenlockerrc",
        "--group",
        "Greeter",
        "--group",
        "Wallpaper",
        "--group",
        KDE_LOCK_PLUGIN,
        "--group",
        "General",
        "--key",
        "Previous",
    ]);
    for args in kde_lock_writes(&current, &previous, want.as_ref()) {
        let _ = std::process::Command::new("/usr/bin/kwriteconfig6")
            .env("PATH", sys::SAFE_PATH)
            .args(&args)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .status();
    }
}

pub fn kde_desktop_ready() -> bool {
    sys::kde() && kde_lock_installed() && Path::new(QDBUS).is_file()
}

const QDBUS: &str = "/usr/bin/qdbus6";

#[derive(Clone, PartialEq)]
pub struct DeskVideo {
    pub screen: String,
    pub video: PathBuf,
    pub still: Option<PathBuf>,
}

pub fn kde_screen_order(json: &str) -> Vec<String> {
    let Ok(v) = serde_json::from_str::<serde_json::Value>(json) else {
        return Vec::new();
    };
    let mut outs: Vec<(u64, String)> = v["outputs"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|o| o["enabled"].as_bool() == Some(true))
        .filter_map(|o| {
            Some((
                o["priority"].as_u64().unwrap_or(u64::MAX),
                o["name"].as_str()?.to_string(),
            ))
        })
        .collect();
    outs.sort();
    outs.into_iter().map(|(_, n)| n).collect()
}

pub fn kde_desktop_script(order: &[String], want: &[DeskVideo], paused: bool) -> String {
    let mut map = serde_json::Map::new();
    for w in want {
        if let Some(i) = order.iter().position(|n| *n == w.screen) {
            let path = |p: &Path| p.to_string_lossy().into_owned();
            map.insert(
                i.to_string(),
                serde_json::json!({
                    "video": path(&w.video),
                    "still": w.still.as_deref().map(path).unwrap_or_default(),
                }),
            );
        }
    }
    format!(
        "var p = '{KDE_LOCK_PLUGIN}'; var want = {}; var paused = {paused}; \
         desktops().forEach(function (d) {{ var w = want[String(d.screen)]; \
         if (w) {{ if (d.wallpaperPlugin != p) {{ var prev = d.wallpaperPlugin; d.currentConfigGroup = ['Wallpaper', p, 'General']; d.writeConfig('Previous', prev); }} \
         d.currentConfigGroup = ['Wallpaper', p, 'General']; d.writeConfig('Video', w.video); d.writeConfig('Still', w.still); d.writeConfig('Paused', paused); \
         d.wallpaperPlugin = p; d.reloadConfig(); }} \
         else if (d.wallpaperPlugin == p) {{ d.currentConfigGroup = ['Wallpaper', p, 'General']; var prev = d.readConfig('Previous'); \
         d.wallpaperPlugin = (prev && prev != p) ? prev : 'org.kde.image'; }} }});",
        serde_json::Value::Object(map)
    )
}

fn kde_desktop_apply(want: &[DeskVideo], paused: bool) {
    let order = if want.is_empty() {
        Vec::new()
    } else {
        std::process::Command::new("/usr/bin/kscreen-doctor")
            .env("PATH", sys::SAFE_PATH)
            .arg("-j")
            .stdin(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .output()
            .map(|o| kde_screen_order(&String::from_utf8_lossy(&o.stdout)))
            .unwrap_or_default()
    };
    let _ = std::process::Command::new(QDBUS)
        .env("PATH", sys::SAFE_PATH)
        .args([
            "org.kde.plasmashell",
            "/PlasmaShell",
            "org.kde.PlasmaShell.evaluateScript",
            &kde_desktop_script(&order, want, paused),
        ])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status();
}

pub struct KdeDesktop {
    last: Option<(Vec<DeskVideo>, bool)>,
}

impl KdeDesktop {
    pub fn new() -> KdeDesktop {
        KdeDesktop { last: None }
    }

    pub fn follow(&mut self, want: &[DeskVideo], paused: bool) {
        let next = (want.to_vec(), paused && !want.is_empty());
        if self.last.as_ref() == Some(&next) || (self.last.is_none() && want.is_empty()) {
            return;
        }
        self.last = Some(next.clone());
        std::thread::spawn(move || kde_desktop_apply(&next.0, next.1));
    }

    pub fn release(&mut self) {
        if self.last.take().is_some_and(|(w, _)| !w.is_empty()) {
            kde_desktop_apply(&[], false);
        }
    }
}

pub struct KdeLock {
    last: Option<Option<LockFiles>>,
}

impl KdeLock {
    pub fn new() -> KdeLock {
        KdeLock { last: None }
    }

    pub fn follow(&mut self, lock: Option<&Lock>) {
        if !sys::kde() || !kde_lock_installed() {
            return;
        }
        let want = lock
            .map(|l| (l.video.clone(), l.still.clone()))
            .filter(|(v, s)| v.is_some() || s.is_some());
        if self.last.as_ref() == Some(&want) {
            return;
        }
        self.last = Some(want.clone());
        std::thread::spawn(move || kde_lock_apply(want));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("kereru-colors-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    fn parse(s: &str) -> serde_json::Value {
        serde_json::from_str(s).unwrap()
    }

    #[test]
    fn accent_follows_the_main_colour() {
        let mut img = image::RgbImage::from_pixel(64, 64, image::Rgb([20, 20, 20]));
        for x in 0..64 {
            for y in 0..40 {
                img.put_pixel(x, y, image::Rgb([30, 90, 200]));
            }
        }
        let c = accent_of(&DynamicImage::ImageRgb8(img)).unwrap();
        assert!(c[2] > c[1] && c[1] > c[0], "{c:?}");
        let grey = image::RgbImage::from_pixel(64, 64, image::Rgb([120, 120, 120]));
        assert_eq!(accent_of(&DynamicImage::ImageRgb8(grey)), None);
        assert_eq!(hex([255, 0, 16]), "#ff0010");
    }

    #[test]
    fn json_when_playing() {
        let now = Now::Playing {
            key: "3645562838".into(),
            preview: None,
            lock: None,
        };
        let v = parse(&json(
            &now,
            Some(Path::new("/home/u/.local/state/kereru/colors.png")),
        ));
        assert_eq!(
            v,
            serde_json::json!({
                "playing": true,
                "key": "3645562838",
                "image": "/home/u/.local/state/kereru/colors.png"
            })
        );
        let v = parse(&json(&now, None));
        assert_eq!(
            v,
            serde_json::json!({ "playing": true, "key": "3645562838" })
        );
    }

    #[test]
    fn json_when_idle() {
        assert_eq!(
            parse(&json(&Now::Idle, None)),
            serde_json::json!({ "playing": false })
        );
        assert_eq!(
            parse(&json(&Now::Idle, Some(Path::new("/x.png")))),
            serde_json::json!({ "playing": false })
        );
    }

    #[test]
    fn json_escapes_odd_keys() {
        let now = Now::Playing {
            key: "/home/u/walls/a \"b\"\n".into(),
            preview: None,
            lock: None,
        };
        let v = parse(&json(&now, None));
        assert_eq!(v["key"], "/home/u/walls/a \"b\"\n");
    }

    #[test]
    fn writes_png_and_json() {
        let d = scratch("write");
        let preview = d.join("preview.jpg");
        image::RgbImage::from_pixel(1280, 720, image::Rgb([200, 40, 10]))
            .save(&preview)
            .unwrap();
        let out = d.join("state");
        let now = Now::Playing {
            key: "111".into(),
            preview: Some(preview),
            lock: None,
        };
        write_in(&out, &now).unwrap();
        let v = parse(&std::fs::read_to_string(out.join("colors.json")).unwrap());
        assert_eq!(v["playing"], true);
        assert_eq!(
            v["image"],
            out.join("colors.png").to_string_lossy().as_ref()
        );
        let png = image::open(out.join("colors.png")).unwrap();
        assert_eq!((png.width(), png.height()), (320, 180));
        let px = png.to_rgb8().get_pixel(10, 10).0;
        assert!(px[0] > 180 && px[1] < 70 && px[2] < 40);
        use std::os::unix::fs::PermissionsExt;
        let mode = std::fs::metadata(out.join("colors.json"))
            .unwrap()
            .permissions()
            .mode();
        assert_eq!(mode & 0o077, 0);

        let broken = d.join("broken.png");
        std::fs::write(&broken, b"not an image").unwrap();
        let now = Now::Playing {
            key: "222".into(),
            preview: Some(broken),
            lock: None,
        };
        write_in(&out, &now).unwrap();
        let v = parse(&std::fs::read_to_string(out.join("colors.json")).unwrap());
        assert_eq!(v, serde_json::json!({ "playing": true, "key": "222" }));

        write_in(&out, &Now::Idle).unwrap();
        let v = parse(&std::fs::read_to_string(out.join("colors.json")).unwrap());
        assert_eq!(v, serde_json::json!({ "playing": false }));
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn gif_uses_first_frame_and_keeps_aspect() {
        let d = scratch("gif");
        let path = d.join("preview.gif");
        {
            let f = std::fs::File::create(&path).unwrap();
            let mut enc = image::codecs::gif::GifEncoder::new(f);
            let red = image::RgbaImage::from_pixel(400, 400, image::Rgba([255, 0, 0, 255]));
            let blue = image::RgbaImage::from_pixel(400, 400, image::Rgba([0, 0, 255, 255]));
            enc.encode_frames([image::Frame::new(red), image::Frame::new(blue)])
                .unwrap();
        }
        let img = image::load_from_memory(&png(&path).unwrap()).unwrap();
        assert_eq!((img.width(), img.height()), (180, 180));
        let px = img.to_rgb8().get_pixel(90, 90).0;
        assert!(px[0] > 200 && px[2] < 50);
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn small_previews_are_not_enlarged() {
        let img = DynamicImage::new_rgb8(100, 50);
        let f = fit(img);
        assert_eq!((f.width(), f.height()), (100, 50));
        let f = fit(DynamicImage::new_rgb8(1000, 1000));
        assert_eq!((f.width(), f.height()), (180, 180));
    }

    #[test]
    fn publisher_writes_only_on_change() {
        let d = scratch("publish");
        let file = d.join("colors.json");
        let read = || parse(&std::fs::read_to_string(&file).unwrap());
        let mut p = Publisher::new(Some(d.clone()));
        let looked = std::cell::Cell::new(0);
        let none = |_: &str| {
            looked.set(looked.get() + 1);
            (None, None)
        };
        p.publish(Some("1"), false, none);
        assert_eq!(read(), serde_json::json!({ "playing": true, "key": "1" }));
        std::fs::write(&file, "{}").unwrap();
        p.publish(Some("1"), false, none);
        p.publish(Some("1"), false, none);
        assert_eq!(read(), serde_json::json!({}));
        assert_eq!(looked.get(), 1);
        p.publish(Some("2"), false, none);
        assert_eq!(read()["key"], "2");
        p.publish(None, false, none);
        assert_eq!(read(), serde_json::json!({ "playing": false }));
        std::fs::write(&file, "{}").unwrap();
        p.publish(None, false, none);
        assert_eq!(read(), serde_json::json!({}));
        p.publish(Some("2"), false, none);
        assert_eq!(read()["playing"], true);
        assert_eq!(looked.get(), 3);
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn lock_art_is_published_and_follows_the_toggle() {
        let d = scratch("lock");
        let file = d.join("colors.json");
        let read = || parse(&std::fs::read_to_string(&file).unwrap());
        let mut p = Publisher::new(Some(d.clone()));
        let art = |_: &str| {
            (
                None,
                Some(Lock {
                    kind: "video",
                    video: Some(PathBuf::from("/w/1/clip.mp4")),
                    still: Some(PathBuf::from("/w/1/preview.jpg")),
                }),
            )
        };
        p.publish(Some("1"), true, art);
        assert_eq!(
            read()["lock"],
            serde_json::json!({ "kind": "video", "video": "/w/1/clip.mp4", "still": "/w/1/preview.jpg" })
        );
        p.publish(Some("1"), false, art);
        assert!(read().get("lock").is_none());
        p.publish(Some("1"), true, art);
        assert_eq!(read()["lock"]["kind"], "video");
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn first_screen_decides_the_key() {
        let screens = vec![
            ("DP-1".to_string(), PathBuf::from("/a")),
            ("DP-2".to_string(), PathBuf::from("/b")),
        ];
        let key_for = |m: &str| {
            if m == "DP-1" {
                Some("111")
            } else {
                Some("222")
            }
        };
        assert_eq!(playing_key(&screens, key_for), Some("111"));
        assert_eq!(playing_key(&[], key_for), None);
    }

    #[test]
    fn publisher_without_a_state_dir_does_nothing() {
        let mut p = Publisher::new(None);
        p.publish(Some("1"), false, |_| (None, None));
        assert!(p.last.is_none());
    }

    #[test]
    fn kde_lock_takes_over_and_hands_back() {
        let files = (
            Some(PathBuf::from("/w/a.mp4")),
            Some(PathBuf::from("/w/a.jpg")),
        );
        let on = kde_lock_writes("org.kde.image", "", Some(&files));
        assert_eq!(on.len(), 4);
        assert_eq!(on[0].last().unwrap(), "/w/a.mp4");
        assert_eq!(on[2].last().unwrap(), "org.kde.image");
        assert_eq!(on[3].last().unwrap(), KDE_LOCK_PLUGIN);
        let again = kde_lock_writes(
            KDE_LOCK_PLUGIN,
            "org.kde.image",
            Some(&(None, Some(PathBuf::from("/w/b.png")))),
        );
        assert_eq!(again.len(), 2);
        assert_eq!(again[0].last().unwrap(), "--delete");
        let off = kde_lock_writes(KDE_LOCK_PLUGIN, "org.kde.potd", None);
        assert_eq!(off, vec![kde_lock_plugin("org.kde.potd")]);
        assert_eq!(
            kde_lock_writes(KDE_LOCK_PLUGIN, "", None),
            vec![kde_lock_plugin("org.kde.image")]
        );
        assert!(kde_lock_writes("org.kde.image", "", None).is_empty());
    }

    #[test]
    fn terminal_palette_follows_the_accent() {
        let blue = term_palette([40, 110, 230]);
        let get = |k: &str| blue.iter().find(|(n, _)| *n == k).unwrap().1.clone();
        assert_eq!(blue.len(), 30);
        assert_eq!(get("cursor"), "#286ee6");
        let bg = get("background");
        assert!(u8::from_str_radix(&bg[5..7], 16).unwrap() <= 12, "{bg}");
        let red = get("color1");
        assert!(
            u8::from_str_radix(&red[1..3], 16).unwrap()
                > u8::from_str_radix(&red[3..5], 16).unwrap(),
            "{red}"
        );
        assert!(kitty_conf([40, 110, 230]).contains("color15 #"));
        assert_eq!(
            kitty_include("font_size 11\n", |_| None).unwrap(),
            "font_size 11\ninclude kereru-colors.conf\n"
        );
        assert_eq!(
            kitty_include("a\ninclude kereru-colors.conf\n", |_| None),
            None
        );
        assert_eq!(
            kitty_include("include ${HOME}/.config/kitty/kereru-colors.conf", |_| None),
            None
        );
        let sys_conf = |f: &str| {
            (f == "/usr/share/fiordland/xdg/kitty/kitty.conf")
                .then(|| "include ${HOME}/.config/kitty/kereru-colors.conf\n".to_string())
        };
        assert_eq!(
            kitty_include(
                "include /usr/share/fiordland/xdg/kitty/kitty.conf\n",
                sys_conf
            ),
            None
        );
        assert!(kitty_include("include /etc/other.conf\n", sys_conf).is_some());
    }

    #[test]
    fn kde_desktop_takes_only_video_screens_in_plasma_order() {
        let order = kde_screen_order(
            r#"{"outputs":[{"name":"eDP-1","enabled":true,"priority":2},{"name":"HDMI-A-1","enabled":true,"priority":1},{"name":"DP-9","enabled":false,"priority":0}]}"#,
        );
        assert_eq!(order, vec!["HDMI-A-1".to_string(), "eDP-1".to_string()]);
        let want = vec![DeskVideo {
            screen: "eDP-1".into(),
            video: PathBuf::from("/w/it's.mp4"),
            still: None,
        }];
        let js = kde_desktop_script(&order, &want, true);
        assert!(js.contains(r#"var want = {"1":{"still":"","video":"/w/it's.mp4"}}"#));
        assert!(js.contains("var paused = true"));
        assert!(js.contains("writeConfig('Previous', prev)"));
        let give = kde_desktop_script(&order, &[], false);
        assert!(give.contains("var want = {}"));
        assert!(give.contains("'org.kde.image'"));
    }

    #[test]
    fn shot_names_are_plain_files() {
        let a = shot_path("3464599061").unwrap();
        assert_eq!(a.file_name().unwrap(), "3464599061.png");
        let b = shot_path("/home/k/walls/../my wall").unwrap();
        assert_eq!(b.file_name().unwrap(), "_home_k_walls____my_wall.png");
        assert_eq!(b.parent(), shots_dir().as_deref());
        assert!(shot_path("").is_none());
    }
}
