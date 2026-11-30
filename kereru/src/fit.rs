use crate::engine::Plan;
use crate::outputs::Monitor;
use crate::{scale, sys};
use std::collections::HashMap;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

const MIN_SHOWN: f64 = 0.6;
const MAX_SCENE: u64 = 16 << 20;
const MAX_ENTRIES: u32 = 1 << 16;
const MAX_NAME: u32 = 4096;

#[derive(Default)]
pub struct Fitter {
    sizes: HashMap<PathBuf, Option<(u32, u32)>>,
}

impl Fitter {
    pub fn apply(&mut self, plan: &mut Plan, monitors: &[Monitor]) {
        plan.letterbox.clear();
        if plan.scaling != "auto" {
            return;
        }
        for (mon, dir) in &plan.screens {
            let Some(screen) = monitors
                .iter()
                .find(|m| &m.name == mon)
                .and_then(|m| m.size)
            else {
                continue;
            };
            let size = *self
                .sizes
                .entry(dir.clone())
                .or_insert_with(|| content_size(dir));
            if size.is_some_and(|s| shown(s, screen) < MIN_SHOWN) {
                plan.letterbox.push(mon.clone());
            }
        }
    }
}

pub fn shown(content: (u32, u32), screen: (u32, u32)) -> f64 {
    if content.0 == 0 || content.1 == 0 || screen.0 == 0 || screen.1 == 0 {
        return 1.0;
    }
    let a = content.0 as f64 / content.1 as f64;
    let s = screen.0 as f64 / screen.1 as f64;
    (a / s).min(s / a)
}

fn content_size(dir: &Path) -> Option<(u32, u32)> {
    let text = sys::read_limited(&dir.join("project.json"), 1 << 20)?;
    let p: serde_json::Value = serde_json::from_str(&text).ok()?;
    let kind = p.get("type")?.as_str()?.to_ascii_lowercase();
    match kind.as_str() {
        "video" => scale::video_size(dir),
        "scene" => {
            let file = p
                .get("file")
                .and_then(|f| f.as_str())
                .unwrap_or("scene.json");
            if file.contains('/') || file.contains('\0') || file.starts_with('.') {
                return None;
            }
            let raw = match std::fs::read(dir.join(file)) {
                Ok(b) if b.len() as u64 <= MAX_SCENE => b,
                _ => pkg_entry(&dir.join("scene.pkg"), file)?,
            };
            projection(&raw)
        }
        _ => None,
    }
}

pub fn projection(raw: &[u8]) -> Option<(u32, u32)> {
    let raw = raw.strip_prefix(b"\xef\xbb\xbf").unwrap_or(raw);
    let scene: serde_json::Value = serde_json::from_slice(raw).ok()?;
    let p = scene.get("general")?.get("orthogonalprojection")?;
    if p.get("auto").and_then(|a| a.as_bool()) == Some(true) {
        return None;
    }
    let dim = |k: &str| {
        p.get(k)
            .and_then(|v| v.as_f64())
            .filter(|v| *v >= 1.0 && *v <= 65536.0)
            .map(|v| v.round() as u32)
    };
    Some((dim("width")?, dim("height")?))
}

fn read_u32(f: &mut File) -> Option<u32> {
    let mut b = [0u8; 4];
    f.read_exact(&mut b).ok()?;
    Some(u32::from_le_bytes(b))
}

fn read_str(f: &mut File) -> Option<Vec<u8>> {
    let n = read_u32(f)?;
    if n > MAX_NAME {
        return None;
    }
    let mut b = vec![0u8; n as usize];
    f.read_exact(&mut b).ok()?;
    Some(b)
}

pub fn pkg_entry(path: &Path, name: &str) -> Option<Vec<u8>> {
    let mut f = File::open(path).ok()?;
    if !f.metadata().ok()?.is_file() {
        return None;
    }
    let magic = read_str(&mut f)?;
    if !magic.starts_with(b"PKGV") {
        return None;
    }
    let count = read_u32(&mut f)?;
    if count > MAX_ENTRIES {
        return None;
    }
    let mut found = None;
    for _ in 0..count {
        let entry = read_str(&mut f)?;
        let offset = read_u32(&mut f)?;
        let len = read_u32(&mut f)?;
        if found.is_none() && entry == name.as_bytes() {
            found = Some((offset, len));
        }
    }
    let (offset, len) = found?;
    if len as u64 > MAX_SCENE {
        return None;
    }
    let base = f.stream_position().ok()?;
    f.seek(SeekFrom::Start(base + offset as u64)).ok()?;
    let mut b = vec![0u8; len as usize];
    f.read_exact(&mut b).ok()?;
    Some(b)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pkg(entries: &[(&str, &[u8])]) -> Vec<u8> {
        let mut out = Vec::new();
        let magic = b"PKGV0019";
        out.extend((magic.len() as u32).to_le_bytes());
        out.extend(magic);
        out.extend((entries.len() as u32).to_le_bytes());
        let mut off = 0u32;
        for (name, data) in entries {
            out.extend((name.len() as u32).to_le_bytes());
            out.extend(name.as_bytes());
            out.extend(off.to_le_bytes());
            out.extend((data.len() as u32).to_le_bytes());
            off += data.len() as u32;
        }
        for (_, data) in entries {
            out.extend(*data);
        }
        out
    }

    #[test]
    fn how_much_fill_shows() {
        assert!((shown((1920, 1080), (1920, 1080)) - 1.0).abs() < 1e-9);
        assert!(shown((3440, 1440), (1920, 1080)) > MIN_SHOWN);
        assert!(shown((2272, 960), (1920, 1080)) > MIN_SHOWN);
        assert!(shown((1600, 1200), (1920, 1080)) > MIN_SHOWN);
        assert!(shown((2975, 3850), (1920, 1080)) < MIN_SHOWN);
        assert!(shown((1920, 1080), (5120, 1440)) < MIN_SHOWN);
        assert!(shown((1920, 1080), (1080, 1920)) < MIN_SHOWN);
        assert_eq!(shown((0, 0), (1920, 1080)), 1.0);
    }

    #[test]
    fn reads_the_projection() {
        let j = br#"{"general":{"orthogonalprojection":{"width":2975,"height":3850}}}"#;
        assert_eq!(projection(j), Some((2975, 3850)));
        let bom = [b"\xef\xbb\xbf".as_slice(), j].concat();
        assert_eq!(projection(&bom), Some((2975, 3850)));
        let auto = br#"{"general":{"orthogonalprojection":{"auto":true,"width":1,"height":1}}}"#;
        assert_eq!(projection(auto), None);
        assert_eq!(projection(br#"{"general":{}}"#), None);
        assert_eq!(
            projection(br#"{"general":{"orthogonalprojection":{"width":0,"height":5}}}"#),
            None
        );
    }

    #[test]
    fn finds_scenes_in_packages_and_folders() {
        let d = std::env::temp_dir().join(format!("kereru-fit-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let scene = br#"{"general":{"orthogonalprojection":{"width":2893,"height":4096}}}"#;
        std::fs::write(
            d.join("scene.pkg"),
            pkg(&[("materials/a.json", b"{}"), ("scene.json", scene)]),
        )
        .unwrap();
        std::fs::write(
            d.join("project.json"),
            r#"{"type":"Scene","file":"scene.json"}"#,
        )
        .unwrap();
        assert_eq!(content_size(&d), Some((2893, 4096)));
        std::fs::write(
            d.join("scene.json"),
            br#"{"general":{"orthogonalprojection":{"width":3440,"height":1440}}}"#,
        )
        .unwrap();
        assert_eq!(content_size(&d), Some((3440, 1440)));
        std::fs::write(d.join("project.json"), r#"{"type":"Scene","file":"../x"}"#).unwrap();
        assert_eq!(content_size(&d), None);
        std::fs::write(d.join("scene.pkg"), b"\xff\xff\xff\xffjunk").unwrap();
        assert_eq!(pkg_entry(&d.join("scene.pkg"), "scene.json"), None);
        let _ = std::fs::remove_dir_all(&d);
    }
}
