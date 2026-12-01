use crate::library::{self, APP_ID};
use crate::{config, sys};
use anyhow::{bail, Context, Result};
use std::io::Read;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Mutex;
use std::time::{Duration, Instant};

static LOCK: Mutex<()> = Mutex::new(());

const TARBALL: &str = "https://steamcdn-a.akamaihd.net/client/installer/steamcmd_linux.tar.gz";
const TARBALL_LIMIT: u64 = 64 << 20;
const OUTPUT_LIMIT: u64 = 4 << 20;
const DOWNLOAD_FOR: Duration = Duration::from_secs(45 * 60);
const CHECK_FOR: Duration = Duration::from_secs(5 * 60);
const NEEDS_LIB32: &str =
    "steamcmd needs 32-bit libraries. Install them with: sudo pacman -S lib32-gcc-libs";
const SIGN_IN_FOR: Duration = Duration::from_secs(30 * 60);
const TERMINALS: [(&str, &[&str]); 12] = [
    ("xdg-terminal-exec", &[]),
    ("kitty", &[]),
    ("foot", &[]),
    ("alacritty", &["-e"]),
    ("ghostty", &["-e"]),
    ("wezterm", &["start", "--"]),
    ("konsole", &["-e"]),
    ("gnome-terminal", &["--wait", "--"]),
    ("kgx", &["-e"]),
    ("xfce4-terminal", &["--disable-server", "-x"]),
    ("lxterminal", &["-e"]),
    ("xterm", &["-e"]),
];

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Outcome {
    Done,
    SignIn,
    Failed(String),
}

pub fn root() -> Option<PathBuf> {
    sys::data_home().map(|d| d.join("kereru").join("steamcmd"))
}

fn bin(root: &Path) -> PathBuf {
    root.join("bin")
}

fn home(root: &Path) -> PathBuf {
    root.join("home")
}

fn script(root: &Path) -> PathBuf {
    bin(root).join("steamcmd.sh")
}

pub fn content(root: &Path) -> PathBuf {
    bin(root)
        .join("steamapps")
        .join("workshop")
        .join("content")
        .join(APP_ID)
}

fn marker(root: &Path) -> PathBuf {
    root.join("sign-in.done")
}

pub fn has_credentials(root: &Path) -> bool {
    bin(root).join("config").join("config.vdf").is_file()
}

pub fn busy() -> bool {
    LOCK.try_lock().is_err()
}

pub fn installed(root: &Path) -> bool {
    script(root).is_file()
}

pub fn valid_user(u: &str) -> bool {
    (2..=64).contains(&u.len()) && u.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
}

fn safe_path(p: &Path) -> bool {
    p.is_absolute()
        && p.to_str().is_some_and(|s| {
            s.bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"/._-+@".contains(&b))
        })
}

pub fn runnable() -> bool {
    Path::new("/usr/lib32/libgcc_s.so.1").is_file() && Path::new("/usr/lib/ld-linux.so.2").exists()
}

pub fn install(root: &Path) -> Result<()> {
    if installed(root) {
        return Ok(());
    }
    if !runnable() {
        bail!(NEEDS_LIB32);
    }
    if !safe_path(root) {
        bail!("your home folder's path has characters steamcmd can't use");
    }
    sys::private_dir(root)?;
    sys::private_dir(&bin(root))?;
    sys::private_dir(&home(root))?;
    let agent = ureq::Agent::config_builder()
        .https_only(true)
        .timeout_global(Some(Duration::from_secs(120)))
        .max_redirects(3)
        .build()
        .new_agent();
    let mut resp = agent
        .get(TARBALL)
        .call()
        .context("couldn't download steamcmd from Valve")?;
    let body = resp
        .body_mut()
        .with_config()
        .limit(TARBALL_LIMIT)
        .read_to_vec()
        .context("couldn't download steamcmd from Valve")?;
    let tgz = root.join("steamcmd_linux.tar.gz");
    std::fs::write(&tgz, &body)?;
    let ok = Command::new("/usr/bin/tar")
        .args(["--no-same-owner", "--no-same-permissions", "-xzf"])
        .arg(&tgz)
        .arg("-C")
        .arg(bin(root))
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|s| s.success());
    let _ = std::fs::remove_file(&tgz);
    if !ok || !installed(root) {
        bail!("couldn't unpack steamcmd");
    }
    Ok(())
}

fn command(root: &Path) -> Command {
    let mut c = Command::new(script(root));
    c.env_clear()
        .env("HOME", home(root))
        .env("PATH", "/usr/local/bin:/usr/bin:/bin")
        .env("LANG", "C.UTF-8")
        .current_dir(bin(root))
        .stdin(Stdio::null())
        .process_group(0);
    c
}

fn run(mut cmd: Command, limit: Duration) -> Result<String> {
    let (mut reader, writer) = std::io::pipe()?;
    let mut child = cmd
        .stdout(writer.try_clone()?)
        .stderr(writer)
        .spawn()
        .context("couldn't start steamcmd")?;
    drop(cmd);
    let pid = child.id() as i32;
    let collector = std::thread::spawn(move || {
        let mut buf = Vec::new();
        let _ = (&mut reader).take(OUTPUT_LIMIT).read_to_end(&mut buf);
        let _ = std::io::copy(&mut reader, &mut std::io::sink());
        String::from_utf8_lossy(&buf).into_owned()
    });
    let start = Instant::now();
    loop {
        if child.try_wait()?.is_some() {
            break;
        }
        if start.elapsed() >= limit {
            unsafe {
                libc::kill(-pid, libc::SIGKILL);
            }
            let _ = child.wait();
            bail!("steamcmd took too long");
        }
        std::thread::sleep(Duration::from_millis(250));
    }
    unsafe {
        libc::kill(-pid, libc::SIGKILL);
    }
    Ok(collector.join().unwrap_or_default())
}

fn headless(root: &Path, user: &str) -> Command {
    let mut c = command(root);
    c.args([
        "+@ShutdownOnFailedCommand",
        "1",
        "+@NoPromptForPassword",
        "1",
        "+login",
        user,
    ]);
    c
}

pub fn parse(out: &str, id: Option<&str>) -> Outcome {
    let lower = out.to_ascii_lowercase();
    if lower.contains("linux32/steamcmd")
        && (lower.contains("no such file") || lower.contains("cannot execute"))
    {
        return Outcome::Failed(NEEDS_LIB32.to_string());
    }
    if let Some(id) = id {
        if out
            .lines()
            .any(|l| l.contains(&format!("Success. Downloaded item {id} ")))
        {
            return Outcome::Done;
        }
    } else if lower.contains("logged in ok") || lower.contains("waiting for user info...ok") {
        return Outcome::Done;
    }
    let sign_in = [
        "cached credentials",
        "invalid password",
        "login failure",
        "logon denied",
        "login denied",
        "two-factor",
        "steam guard",
        "auth code",
        "password:",
        "expired",
        "not logged on",
        "rate limit",
    ];
    if sign_in.iter().any(|s| lower.contains(s)) && !lower.contains("logged in ok") {
        return Outcome::SignIn;
    }
    let why = out
        .lines()
        .rev()
        .find(|l| l.contains("ERROR") || l.contains("FAILED"))
        .map(|l| sys::clean_text(l.trim(), 160))
        .unwrap_or_else(|| "steamcmd stopped without saying why".to_string());
    Outcome::Failed(why)
}

pub fn signed_in(root: &Path, user: &str) -> bool {
    let _held = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    valid_user(user)
        && installed(root)
        && run(
            {
                let mut c = headless(root, user);
                c.arg("+quit");
                c
            },
            CHECK_FOR,
        )
        .is_ok_and(|out| parse(&out, None) == Outcome::Done)
}

pub fn download(root: &Path, user: &str, id: &str) -> Outcome {
    if !valid_user(user) || !config::valid_workshop_id(id) {
        return Outcome::Failed("that isn't a Workshop item".to_string());
    }
    let _held = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    if let Err(e) = install(root) {
        return Outcome::Failed(format!("{e:#}"));
    }
    let mut c = headless(root, user);
    c.args(["+workshop_download_item", APP_ID, id, "+quit"]);
    let out = match run(c, DOWNLOAD_FOR) {
        Ok(o) => o,
        Err(e) => return Outcome::Failed(format!("{e:#}")),
    };
    match parse(&out, Some(id)) {
        Outcome::Done if library::read_item(&content(root).join(id), true).is_none() => {
            Outcome::Failed("the download isn't a wallpaper Kererū can read".to_string())
        }
        o => o,
    }
}

pub fn owns(root: &Path, dir: &Path) -> bool {
    dir.parent() == Some(content(root).as_path())
}

pub fn remove(root: &Path, id: &str) -> Result<()> {
    if !config::valid_workshop_id(id) {
        bail!("that isn't a Workshop item");
    }
    let Ok(_held) = LOCK.try_lock() else {
        bail!("wait until the download that's running has finished");
    };
    let dir = content(root).join(id);
    let meta = std::fs::symlink_metadata(&dir).context("it's already gone")?;
    if !meta.is_dir() {
        bail!("that isn't a wallpaper folder");
    }
    std::fs::remove_dir_all(&dir)?;
    let work = bin(root).join("steamapps").join("workshop");
    let _ = std::fs::remove_file(work.join(format!("appworkshop_{APP_ID}.acf")));
    for sub in ["downloads", "temp"] {
        let d = work.join(sub).join(APP_ID).join(id);
        if std::fs::symlink_metadata(&d).is_ok_and(|m| m.is_dir()) {
            let _ = std::fs::remove_dir_all(&d);
        }
    }
    Ok(())
}

pub fn sign_out(root: &Path) {
    let _held = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    for d in [bin(root).join("config"), home(root)] {
        if std::fs::symlink_metadata(&d).is_ok_and(|m| m.is_dir()) {
            let _ = std::fs::remove_dir_all(&d);
        }
    }
}

pub fn sign_in_script(root: &Path, user: &str) -> Option<String> {
    if !valid_user(user) || !safe_path(root) {
        return None;
    }
    Some(format!(
        "#!/bin/sh\nexport HOME='{}'\nexport PATH=/usr/local/bin:/usr/bin:/bin\ncd '{}' || exit 1\necho 'Sign in to Steam for Kererū. Steam may ask for your password and a Steam Guard code.'\necho\n./steamcmd.sh +login {user} +quit\n: > '{}'\necho\nprintf 'Done. You can close this window. '\nread -r _\n",
        home(root).display(),
        bin(root).display(),
        marker(root).display()
    ))
}

fn terminal() -> Option<(PathBuf, &'static [&'static str])> {
    TERMINALS.iter().find_map(|(name, args)| {
        ["/usr/bin", "/usr/local/bin"]
            .iter()
            .map(|d| Path::new(d).join(name))
            .find(|p| p.is_file())
            .map(|p| (p, *args))
    })
}

pub fn sign_in(root: &Path, user: &str) -> Result<bool> {
    {
        let _held = LOCK.lock().unwrap_or_else(|e| e.into_inner());
        install(root)?;
    }
    let text = sign_in_script(root, user).context("that Steam account name isn't valid")?;
    let path = root.join("sign-in.sh");
    let _ = std::fs::remove_file(marker(root));
    std::fs::write(&path, text)?;
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o700))?;
    let (term, args) = terminal().context("no terminal app found to sign in with")?;
    let start = Instant::now();
    let mut child = Command::new(term)
        .args(args)
        .arg(&path)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .context("couldn't open a terminal")?;
    let mut exited = None;
    while start.elapsed() < SIGN_IN_FOR {
        if exited.is_none() && child.try_wait()?.is_some() {
            exited = Some(start.elapsed());
        }
        let done = marker(root).exists();
        if done && exited.is_some() {
            break;
        }
        if exited.is_some_and(|t| t > Duration::from_secs(5)) {
            break;
        }
        std::thread::sleep(Duration::from_millis(500));
    }
    if exited.is_none() {
        let _ = child.kill();
        let _ = child.wait();
    }
    let _ = std::fs::remove_file(&path);
    let _ = std::fs::remove_file(marker(root));
    Ok(signed_in(root, user))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("kereru-scmd-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    static SERIAL: std::sync::Mutex<()> = std::sync::Mutex::new(());

    #[test]
    fn account_names() {
        assert!(valid_user("gaben_42"));
        assert!(!valid_user("a"));
        assert!(!valid_user("bad name"));
        assert!(!valid_user("x;rm -rf ~"));
        assert!(!valid_user("+quit"));
        assert!(!valid_user(&"a".repeat(65)));
    }

    #[test]
    fn reads_steamcmd_output() {
        let ok = "Logging in user 'k' [U:1:2] to Steam Public...OK\nWaiting for user info...OK\nDownloading item 3440178909 ...\nSuccess. Downloaded item 3440178909 to \"/x/steamapps/workshop/content/431960/3440178909\" (1234 bytes) \n";
        assert_eq!(parse(ok, Some("3440178909")), Outcome::Done);
        assert_ne!(parse(ok, Some("344017890")), Outcome::Done);
        let cached = "Logging in user 'k' to Steam Public...\nCached credentials not found.\nFAILED (No cached credentials and @NoPromptForPassword is set, failing)\n";
        assert_eq!(parse(cached, Some("1")), Outcome::SignIn);
        let guard = "Logging in user 'k' to Steam Public...\nThis computer has not been authenticated for your account using Steam Guard.\n";
        assert_eq!(parse(guard, Some("1")), Outcome::SignIn);
        let denied = "Logging in user 'k' to Steam Public...OK\nWaiting for user info...OK\nDownloading item 5 ...\nERROR! Download item 5 failed (Access Denied).\n";
        assert_eq!(
            parse(denied, Some("5")),
            Outcome::Failed("ERROR! Download item 5 failed (Access Denied).".into())
        );
        assert_eq!(
            parse(
                "Logging in user 'k' to Steam Public...OK\nWaiting for user info...OK\n",
                None
            ),
            Outcome::Done
        );
        assert!(matches!(parse("", Some("5")), Outcome::Failed(_)));
        assert_eq!(
            parse(
                "./steamcmd.sh: line 39: /x/linux32/steamcmd: No such file or directory\n",
                Some("5")
            ),
            Outcome::Failed(NEEDS_LIB32.into())
        );
    }

    #[test]
    fn sign_in_script_is_quoted_safely() {
        let s = sign_in_script(Path::new("/home/k/.local/share/kereru/steamcmd"), "gaben").unwrap();
        assert!(s.contains("export HOME='/home/k/.local/share/kereru/steamcmd/home'"));
        assert!(s.contains("./steamcmd.sh +login gaben +quit"));
        assert!(s.contains(": > '/home/k/.local/share/kereru/steamcmd/sign-in.done'"));
        assert!(sign_in_script(Path::new("/home/it's/x"), "gaben").is_none());
        assert!(sign_in_script(Path::new("/home/k/x"), "a b").is_none());
        assert!(sign_in_script(Path::new("relative"), "gaben").is_none());
    }

    #[test]
    fn removes_only_its_own_downloads() {
        let _one = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        let root = scratch("rm");
        let item = content(&root).join("123");
        std::fs::create_dir_all(&item).unwrap();
        std::fs::write(item.join("project.json"), "{}").unwrap();
        let acf = bin(&root).join("steamapps/workshop/appworkshop_431960.acf");
        std::fs::write(&acf, "x").unwrap();
        assert!(owns(&root, &item));
        assert!(!owns(
            &root,
            Path::new("/home/k/.local/share/Steam/steamapps/workshop/content/431960/123")
        ));
        assert!(remove(&root, "../..").is_err());
        assert!(remove(&root, "999").is_err());
        let outside = root.join("outside");
        std::fs::create_dir_all(&outside).unwrap();
        std::os::unix::fs::symlink(&outside, content(&root).join("777")).unwrap();
        assert!(remove(&root, "777").is_err());
        assert!(outside.is_dir());
        assert!(item.exists());
        remove(&root, "123").unwrap();
        assert!(!item.exists());
        assert!(!acf.exists());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn runs_with_its_own_home_and_a_time_limit() {
        let _one = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        let root = scratch("run");
        std::fs::create_dir_all(bin(&root)).unwrap();
        let fake = script(&root);
        std::fs::write(
            &fake,
            "#!/bin/sh\necho \"home=$HOME args=$*\"\nif [ \"$7\" = \"+workshop_download_item\" ]; then mkdir -p steamapps/workshop/content/431960/$9; printf '{\"type\":\"scene\",\"title\":\"t\"}' > steamapps/workshop/content/431960/$9/project.json; echo \"Success. Downloaded item $9 to \\\"x\\\" (1 bytes)\"; fi\n",
        )
        .unwrap();
        std::fs::set_permissions(&fake, std::fs::Permissions::from_mode(0o700)).unwrap();
        assert_eq!(download(&root, "gaben", "42"), Outcome::Done);
        assert!(content(&root).join("42/project.json").is_file());
        let out = run(headless(&root, "gaben"), Duration::from_secs(5)).unwrap();
        assert!(out.contains(&format!("home={}", home(&root).display())));
        assert!(out.contains("+@NoPromptForPassword 1 +login gaben"));
        std::fs::write(&fake, "#!/bin/sh\nsleep 30\n").unwrap();
        let t = Instant::now();
        assert!(run(command(&root), Duration::from_millis(500)).is_err());
        assert!(t.elapsed() < Duration::from_secs(5));
        let _ = std::fs::remove_dir_all(&root);
    }
}
