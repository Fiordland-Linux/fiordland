use std::io::{BufRead, BufReader, Write};
use std::os::unix::process::CommandExt;
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};
use steamworks::{Client, ItemState, PublishedFileId};

use crate::sys;

const APP: u32 = 431960;
const ANSWER_FOR: Duration = Duration::from_secs(30);
const DOWNLOAD_FOR: Duration = Duration::from_secs(30 * 60);
const STEAM_START_FOR: Duration = Duration::from_secs(120);

#[derive(Debug, Clone, PartialEq)]
pub enum Event {
    Progress(u64, u64),
    Done,
    NoSteam,
    Failed(String),
}

fn say(line: &str) {
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "kereru-steam {line}");
    let _ = out.flush();
}

fn wait<T>(client: &Client, rx: &mpsc::Receiver<T>) -> Option<T> {
    let start = Instant::now();
    while start.elapsed() < ANSWER_FOR {
        client.run_callbacks();
        if let Ok(v) = rx.try_recv() {
            return Some(v);
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    None
}

fn answered(r: Option<Result<(), steamworks::SteamError>>) -> bool {
    match r {
        Some(Ok(())) => true,
        Some(Err(e)) => {
            say(&format!("fail Steam said no ({e})"));
            false
        }
        None => {
            say("fail Steam didn't answer");
            false
        }
    }
}

pub fn helper(action: &str, id: &str) -> i32 {
    let Some(n) = id
        .parse::<u64>()
        .ok()
        .filter(|_| crate::config::valid_workshop_id(id))
    else {
        say("fail that isn't a Workshop item");
        return 2;
    };
    let Ok(client) = Client::init_app(APP) else {
        say("nosteam");
        return 3;
    };
    let ugc = client.ugc();
    let item = PublishedFileId(n);
    let (tx, rx) = mpsc::channel();
    match action {
        "get" => {
            ugc.subscribe_item(item, move |r| {
                let _ = tx.send(r);
            });
            if !answered(wait(&client, &rx)) {
                return 1;
            }
            ugc.download_item(item, true);
            let start = Instant::now();
            let mut last = (0, 0);
            while start.elapsed() < DOWNLOAD_FOR {
                client.run_callbacks();
                let state = ugc.item_state(item);
                let busy =
                    ItemState::NEEDS_UPDATE | ItemState::DOWNLOADING | ItemState::DOWNLOAD_PENDING;
                if state.contains(ItemState::INSTALLED) && !state.intersects(busy) {
                    say("done");
                    return 0;
                }
                if let Some(p) = ugc.item_download_info(item) {
                    if p != last && p.1 > 0 {
                        say(&format!("progress {} {}", p.0, p.1));
                        last = p;
                    }
                }
                std::thread::sleep(Duration::from_millis(250));
            }
            say("fail the download took too long");
            1
        }
        "remove" => {
            ugc.unsubscribe_item(item, move |r| {
                let _ = tx.send(r);
            });
            if !answered(wait(&client, &rx)) {
                return 1;
            }
            say("done");
            0
        }
        _ => 2,
    }
}

pub fn parse(line: &str) -> Option<Event> {
    let rest = line.strip_prefix("kereru-steam ")?;
    let (word, tail) = rest.split_once(' ').unwrap_or((rest, ""));
    match word {
        "done" => Some(Event::Done),
        "nosteam" => Some(Event::NoSteam),
        "fail" => Some(Event::Failed(sys::clean_text(tail, 160))),
        "progress" => {
            let (a, b) = tail.split_once(' ')?;
            Some(Event::Progress(a.parse().ok()?, b.parse().ok()?))
        }
        _ => None,
    }
}

pub fn live_exe(exe: &std::path::Path) -> Option<std::path::PathBuf> {
    let s = exe.to_str()?;
    let path = std::path::PathBuf::from(s.strip_suffix(" (deleted)").unwrap_or(s));
    if path.is_file() {
        return Some(path);
    }
    let installed = std::path::Path::new("/usr/bin/kereru");
    installed.is_file().then(|| installed.to_path_buf())
}

fn once(action: &str, id: &str, on: &mut dyn FnMut(Event)) -> Event {
    let Some(exe) = std::env::current_exe().ok().and_then(|e| live_exe(&e)) else {
        return Event::Failed("couldn't find kereru itself".to_string());
    };
    let child = Command::new(&exe)
        .args(["--steam", action, id])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .process_group(0)
        .spawn();
    let Ok(mut child) = child else {
        return Event::Failed("couldn't start the Steam helper".to_string());
    };
    let mut end = Event::Failed("Steam stopped without saying why".to_string());
    if let Some(out) = child.stdout.take() {
        for line in BufReader::new(out).lines().map_while(Result::ok) {
            match parse(&line) {
                Some(Event::Progress(a, b)) => on(Event::Progress(a, b)),
                Some(e) => end = e,
                None => {}
            }
        }
    }
    let _ = child.wait();
    end
}

pub fn run(action: &str, id: &str, on: &mut dyn FnMut(Event)) -> Event {
    let first = once(action, id, on);
    if first != Event::NoSteam {
        return first;
    }
    if !sys::spawn_detached("/usr/bin/steam", ["-silent"]) {
        return Event::NoSteam;
    }
    let start = Instant::now();
    while start.elapsed() < STEAM_START_FOR {
        std::thread::sleep(Duration::from_secs(5));
        let e = once(action, id, on);
        if e != Event::NoSteam {
            return e;
        }
    }
    Event::NoSteam
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_helper_lines() {
        assert_eq!(parse("kereru-steam done"), Some(Event::Done));
        assert_eq!(parse("kereru-steam nosteam"), Some(Event::NoSteam));
        assert_eq!(
            parse("kereru-steam progress 5 10"),
            Some(Event::Progress(5, 10))
        );
        assert_eq!(
            parse("kereru-steam fail Steam didn't answer"),
            Some(Event::Failed("Steam didn't answer".to_string()))
        );
        assert_eq!(parse("Setting breakpad minidump AppID = 431960"), None);
        assert_eq!(parse("kereru-steam progress x"), None);
    }

    #[test]
    fn finds_itself_after_an_update() {
        let d = std::env::temp_dir().join(format!("kereru-exe-{}", std::process::id()));
        std::fs::create_dir_all(&d).unwrap();
        let exe = d.join("kereru");
        std::fs::write(&exe, b"").unwrap();
        let gone = std::path::PathBuf::from(format!("{} (deleted)", exe.display()));
        assert_eq!(live_exe(&gone), Some(exe.clone()));
        assert_eq!(live_exe(&exe), Some(exe.clone()));
        std::fs::remove_dir_all(&d).unwrap();
    }
}
