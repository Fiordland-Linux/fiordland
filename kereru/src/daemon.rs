use crate::colors;
use crate::config::{self, Config};
use crate::engine::{self, Engine, Plan};
use crate::library::{self, Library};
use crate::outputs::{self, Monitor};
use crate::sys;
use anyhow::Result;
use ksni::blocking::TrayMethods;
use std::os::fd::AsRawFd;
use std::os::unix::fs::OpenOptionsExt;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const TICK: Duration = Duration::from_secs(1);
const MONITOR_EVERY: Duration = Duration::from_secs(5);
const WATCH_RETRY_MAX: Duration = Duration::from_secs(60);
const FIRST_OUTPUTS: Duration = Duration::from_secs(2);
const BATTERY_EVERY: Duration = Duration::from_secs(5);
const SCAN_EVERY: Duration = Duration::from_secs(120);
const QUICK_CRASH: Duration = Duration::from_secs(20);
const MAX_FAILURES: u32 = 5;
const INSTANT_CRASH: Duration = Duration::from_secs(4);
const MAX_INSTANT: u32 = 2;
const MENU_ITEMS: usize = 40;
const HYPR_EVERY: Duration = Duration::from_secs(30);
const HANDOVER_TICK: Duration = Duration::from_millis(150);
const HANDOVER_SETTLE: Duration = Duration::from_millis(400);
const HANDOVER_BLIND: Duration = Duration::from_millis(2500);
const HANDOVER_MAX: Duration = Duration::from_secs(10);

static QUIT: AtomicBool = AtomicBool::new(false);

extern "C" fn on_quit_signal(_: libc::c_int) {
    QUIT.store(true, Ordering::SeqCst);
}

fn quit_on_signals() {
    let handler = on_quit_signal as extern "C" fn(libc::c_int) as libc::sighandler_t;
    for sig in [libc::SIGTERM, libc::SIGINT, libc::SIGHUP] {
        unsafe {
            libc::signal(sig, handler);
        }
    }
}

pub fn stop_wallpaper(c: &mut Config) {
    c.wallpaper = None;
    c.monitors.clear();
}

pub enum Msg {
    Outputs(Vec<Monitor>),
    OutputsDisconnected,
    Hypr,
    HyprLost,
    Wake,
    Quit,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct View {
    pub cfg: Option<Config>,
    pub current: Option<String>,
    pub current_title: String,
    pub items: Arc<Vec<(String, String)>>,
    pub screens: usize,
    pub running: bool,
    pub paused: bool,
    pub battery: bool,
    pub fullscreen: bool,
    pub windows: bool,
    pub problem: Option<String>,
}

pub fn lock() -> Option<std::fs::File> {
    let dir = sys::runtime_dir()?;
    let f = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(dir.join("kereru.lock"))
        .ok()?;
    let r = unsafe { libc::flock(f.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) };
    (r == 0).then_some(f)
}

pub fn running() -> bool {
    match lock() {
        Some(f) => {
            drop(f);
            false
        }
        None => sys::runtime_dir().is_some(),
    }
}

pub fn start_in_background() -> bool {
    if running() {
        return true;
    }
    let exe = sys::self_exe();
    !exe.is_empty() && sys::spawn_detached(&exe, ["--tray"])
}

pub fn open_picker() {
    let exe = sys::self_exe();
    if !exe.is_empty() {
        sys::spawn_detached(&exe, std::iter::empty::<&str>());
    }
}

struct Tray {
    view: Arc<Mutex<View>>,
    tx: Sender<Msg>,
}

impl Tray {
    fn change(&self, f: impl FnOnce(&mut Config)) {
        if Config::update(f).is_ok() {
            let _ = self.tx.send(Msg::Wake);
        }
    }

    fn snapshot(&self) -> View {
        self.view.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }
}

pub fn status_line(v: &View) -> String {
    if let Some(p) = &v.problem {
        return p.clone();
    }
    if v.current.is_none() {
        return "Pick a wallpaper to get started".into();
    }
    if v.paused {
        let user = v.cfg.as_ref().is_some_and(|c| c.paused);
        return if user {
            "Paused".into()
        } else if v.battery {
            "Paused on battery".into()
        } else if v.fullscreen {
            "Paused while an app is fullscreen".into()
        } else if v.windows {
            "Paused while windows are open".into()
        } else {
            "Paused".into()
        };
    }
    if !v.running {
        return "Starting".into();
    }
    match v.screens {
        0 | 1 => "Playing".into(),
        n => format!("Playing on {n} screens"),
    }
}

impl ksni::Tray for Tray {
    fn id(&self) -> String {
        "kereru".into()
    }

    fn title(&self) -> String {
        "Kererū".into()
    }

    fn icon_name(&self) -> String {
        "kereru".into()
    }

    fn status(&self) -> ksni::Status {
        ksni::Status::Active
    }

    fn tool_tip(&self) -> ksni::ToolTip {
        let v = self.snapshot();
        let mut description = status_line(&v);
        if v.current.is_some() && v.problem.is_none() {
            description = format!("{}\n{}", v.current_title, description);
        }
        ksni::ToolTip {
            title: "Live wallpaper".into(),
            description,
            ..Default::default()
        }
    }

    fn activate(&mut self, _x: i32, _y: i32) {
        open_picker();
    }

    fn menu(&self) -> Vec<ksni::MenuItem<Self>> {
        use ksni::menu::{CheckmarkItem, RadioGroup, RadioItem, StandardItem, SubMenu};
        let v = self.snapshot();
        let cfg = v.cfg.clone().unwrap_or_default();
        let mut menu: Vec<ksni::MenuItem<Self>> = Vec::new();
        let header = menu_text(&if v.current.is_some() && v.problem.is_none() {
            format!("{} · {}", v.current_title, status_line(&v).to_lowercase())
        } else {
            status_line(&v)
        });
        menu.push(
            StandardItem {
                label: header,
                enabled: false,
                ..Default::default()
            }
            .into(),
        );
        menu.push(ksni::MenuItem::Separator);
        menu.push(
            StandardItem {
                label: if cfg.paused {
                    "Resume".into()
                } else {
                    "Pause".into()
                },
                icon_name: if cfg.paused {
                    "media-playback-start".into()
                } else {
                    "media-playback-pause".into()
                },
                enabled: v.current.is_some(),
                activate: Box::new(|t: &mut Self| t.change(|c| c.paused = !c.paused)),
                ..Default::default()
            }
            .into(),
        );
        menu.push(
            StandardItem {
                label: "Next wallpaper".into(),
                icon_name: "media-skip-forward".into(),
                enabled: v.items.len() > 1,
                activate: Box::new(|t: &mut Self| {
                    let lib = library::scan();
                    let cur = t.snapshot().current;
                    if let Some(next) = lib.next_after(cur.as_deref()) {
                        let key = next.key.clone();
                        t.change(|c| {
                            c.wallpaper = Some(key);
                            c.monitors.clear();
                        });
                    }
                }),
                ..Default::default()
            }
            .into(),
        );
        if !v.items.is_empty() {
            let selected = v
                .current
                .as_ref()
                .and_then(|k| v.items.iter().position(|(key, _)| key == k))
                .unwrap_or(usize::MAX);
            let keys: Vec<String> = v.items.iter().map(|(k, _)| k.clone()).collect();
            menu.push(
                SubMenu {
                    label: "Switch to".into(),
                    submenu: vec![RadioGroup {
                        selected,
                        select: Box::new(move |t: &mut Self, i| {
                            if let Some(key) = keys.get(i).cloned() {
                                t.change(|c| {
                                    c.wallpaper = Some(key);
                                    c.monitors.clear();
                                });
                            }
                        }),
                        options: v
                            .items
                            .iter()
                            .map(|(_, title)| RadioItem {
                                label: menu_text(title),
                                ..Default::default()
                            })
                            .collect(),
                    }
                    .into()],
                    ..Default::default()
                }
                .into(),
            );
        }
        menu.push(
            StandardItem {
                label: "Choose wallpaper…".into(),
                icon_name: "preferences-desktop-wallpaper".into(),
                activate: Box::new(|_: &mut Self| open_picker()),
                ..Default::default()
            }
            .into(),
        );
        menu.push(
            StandardItem {
                label: "Stop live wallpaper".into(),
                icon_name: "media-playback-stop".into(),
                enabled: v.current.is_some(),
                activate: Box::new(|t: &mut Self| t.change(stop_wallpaper)),
                ..Default::default()
            }
            .into(),
        );
        menu.push(ksni::MenuItem::Separator);
        menu.push(
            CheckmarkItem {
                label: "Sound".into(),
                checked: cfg.sound,
                activate: Box::new(|t: &mut Self| t.change(|c| c.sound = !c.sound)),
                ..Default::default()
            }
            .into(),
        );
        menu.push(
            CheckmarkItem {
                label: "Pause when an app is fullscreen".into(),
                checked: cfg.pause_on_fullscreen,
                activate: Box::new(|t: &mut Self| {
                    t.change(|c| c.pause_on_fullscreen = !c.pause_on_fullscreen)
                }),
                ..Default::default()
            }
            .into(),
        );
        menu.push(
            CheckmarkItem {
                label: "Show on the lock screen".into(),
                checked: cfg.lock_screen,
                activate: Box::new(|t: &mut Self| t.change(|c| c.lock_screen = !c.lock_screen)),
                ..Default::default()
            }
            .into(),
        );
        menu.push(
            CheckmarkItem {
                label: "Pause on battery".into(),
                checked: cfg.pause_on_battery,
                activate: Box::new(|t: &mut Self| {
                    t.change(|c| c.pause_on_battery = !c.pause_on_battery)
                }),
                ..Default::default()
            }
            .into(),
        );
        menu.push(ksni::MenuItem::Separator);
        menu.push(
            StandardItem {
                label: "Quit".into(),
                icon_name: "application-exit".into(),
                activate: Box::new(|t: &mut Self| {
                    let _ = t.tx.send(Msg::Quit);
                }),
                ..Default::default()
            }
            .into(),
        );
        menu
    }
}

type Starter = fn(&std::path::Path, &Plan, Option<&std::path::Path>) -> Result<Engine>;
type LayerProbe = fn() -> Option<Vec<i32>>;

struct Handover {
    engine: Engine,
    since: Instant,
    mapped_at: Option<Instant>,
}

struct Supervisor {
    start: Starter,
    layers: Option<LayerProbe>,
    outgoing: Option<Handover>,
    log: Option<std::path::PathBuf>,
    engine: Option<Engine>,
    running_plan: Option<Plan>,
    failures: u32,
    retry_at: Instant,
    gave_up_on: Option<Plan>,
    instant: u32,
    tried: Option<Plan>,
    broken: Vec<std::path::PathBuf>,
}

impl Supervisor {
    fn new(
        start: Starter,
        log: Option<std::path::PathBuf>,
        layers: Option<LayerProbe>,
    ) -> Supervisor {
        Supervisor {
            start,
            layers,
            outgoing: None,
            log,
            engine: None,
            running_plan: None,
            failures: 0,
            retry_at: Instant::now(),
            gave_up_on: None,
            instant: 0,
            tried: None,
            broken: Vec::new(),
        }
    }

    fn stop(&mut self) {
        if let Some(h) = self.outgoing.take() {
            h.engine.stop();
        }
        if let Some(e) = self.engine.take() {
            e.stop();
        }
        self.running_plan = None;
    }

    fn handing_over(&self) -> bool {
        self.outgoing.is_some()
    }

    fn retire(&mut self, keep: bool) {
        self.running_plan = None;
        let Some(mut e) = self.engine.take() else {
            return;
        };
        if !keep || !e.alive() {
            e.stop();
            return;
        }
        match self.outgoing.as_mut() {
            Some(h) => {
                h.since = Instant::now();
                h.mapped_at = None;
                std::thread::spawn(move || e.stop());
            }
            None => {
                self.outgoing = Some(Handover {
                    engine: e,
                    since: Instant::now(),
                    mapped_at: None,
                });
            }
        }
    }

    fn handover(&mut self) {
        let Some(h) = self.outgoing.as_mut() else {
            return;
        };
        let ready = match self.engine.as_ref() {
            None => true,
            Some(_) if h.since.elapsed() >= HANDOVER_MAX => true,
            Some(e) => match self.layers.and_then(|f| f()) {
                Some(pids) if e.shows_layer(&pids) => {
                    h.mapped_at.get_or_insert_with(Instant::now).elapsed() >= HANDOVER_SETTLE
                }
                Some(_) => false,
                None => h.since.elapsed() >= HANDOVER_BLIND,
            },
        };
        if ready {
            if let Some(h) = self.outgoing.take() {
                std::thread::spawn(move || h.engine.stop());
            }
        }
    }

    fn step(&mut self, want: &Plan, bin: Option<&std::path::Path>) -> Option<String> {
        let out = self.step_engine(want, bin);
        self.handover();
        out
    }

    fn step_engine(&mut self, want: &Plan, bin: Option<&std::path::Path>) -> Option<String> {
        let Some(bin) = bin else {
            self.stop();
            return Some("linux-wallpaperengine isn't installed".into());
        };
        if let Some(e) = self.engine.as_mut() {
            if !e.alive() {
                let quick = e.uptime() < QUICK_CRASH;
                if e.uptime() < INSTANT_CRASH {
                    self.instant += 1;
                } else {
                    self.instant = 0;
                }
                self.engine = None;
                if quick {
                    self.failures += 1;
                    let wait = 2u64.saturating_pow(self.failures).min(300);
                    self.retry_at = Instant::now() + Duration::from_secs(wait);
                } else {
                    self.failures = 0;
                    self.retry_at = Instant::now() + Duration::from_secs(2);
                }
                if self.failures >= MAX_FAILURES || self.instant >= MAX_INSTANT {
                    self.gave_up_on = self.running_plan.clone();
                    if let Some(p) = &self.gave_up_on {
                        for (_, dir) in &p.screens {
                            if !self.broken.contains(dir) {
                                self.broken.push(dir.clone());
                            }
                        }
                    }
                }
                self.running_plan = None;
            } else if e.uptime() > Duration::from_secs(60) {
                self.failures = 0;
                self.instant = 0;
            }
        }
        if self.running_plan.as_ref() != Some(want) {
            self.retire(!want.screens.is_empty() && self.gave_up_on.as_ref() != Some(want));
            if self.gave_up_on.as_ref() != Some(want) {
                self.gave_up_on = None;
                if self.failures >= MAX_FAILURES || self.instant >= MAX_INSTANT {
                    self.instant = 0;
                    self.failures = 0;
                    self.retry_at = Instant::now();
                }
            }
        }
        if self.gave_up_on.as_ref() == Some(want) {
            return Some("This wallpaper keeps crashing. Pick another one.".into());
        }
        if want.screens.is_empty() {
            return None;
        }
        if self.engine.is_none() && Instant::now() >= self.retry_at {
            match (self.start)(bin, want, self.log.as_deref()) {
                Ok(e) => {
                    if self.tried.as_ref() != Some(want) {
                        self.instant = 0;
                        self.tried = Some(want.clone());
                    }
                    self.engine = Some(e);
                    self.running_plan = Some(want.clone());
                }
                Err(e) => {
                    self.failures += 1;
                    self.retry_at = Instant::now() + Duration::from_secs(30);
                    return Some(format!("{e:#}"));
                }
            }
        }
        None
    }
}

struct Screens {
    list: Vec<Monitor>,
    wayland: bool,
    watching: bool,
    retry_at: Instant,
    backoff: Duration,
}

#[derive(Debug, PartialEq, Eq)]
enum Refresh {
    Watch,
    Poll,
}

impl Screens {
    fn new(wayland: bool, now: Instant) -> Self {
        Screens {
            list: Vec::new(),
            wayland,
            watching: false,
            retry_at: if wayland { now } else { now + MONITOR_EVERY },
            backoff: MONITOR_EVERY,
        }
    }

    fn take(&mut self, fresh: Vec<Monitor>) {
        if !fresh.is_empty() || self.list.is_empty() {
            self.list = fresh;
        }
    }

    fn outputs(&mut self, fresh: Vec<Monitor>) {
        self.backoff = MONITOR_EVERY;
        self.take(fresh);
    }

    fn lost(&mut self, now: Instant) {
        self.watching = false;
        self.retry_at = now + self.backoff;
        self.backoff = (self.backoff * 2).min(WATCH_RETRY_MAX);
    }

    fn refresh(&mut self, now: Instant) -> Option<Refresh> {
        if self.watching || now < self.retry_at {
            return None;
        }
        if self.wayland {
            self.watching = true;
            Some(Refresh::Watch)
        } else {
            self.retry_at = now + MONITOR_EVERY;
            Some(Refresh::Poll)
        }
    }
}

fn spawn_watcher(tx: Sender<Msg>) -> bool {
    std::thread::Builder::new()
        .name("kereru-outputs".into())
        .spawn(move || {
            let mut previous: Option<Vec<Monitor>> = None;
            outputs::watch_wayland(|monitors| {
                if previous.as_deref() != Some(monitors) {
                    previous = Some(monitors.to_vec());
                    return tx.send(Msg::Outputs(monitors.to_vec())).is_ok();
                }
                true
            });
            let _ = tx.send(Msg::OutputsDisconnected);
        })
        .is_ok()
}

fn spawn_hypr_watcher(tx: Sender<Msg>, pending: Arc<AtomicBool>) -> bool {
    std::thread::Builder::new()
        .name("kereru-hypr".into())
        .spawn(move || {
            sys::hypr_watch(|| pending.swap(true, Ordering::SeqCst) || tx.send(Msg::Hypr).is_ok());
            let _ = tx.send(Msg::HyprLost);
        })
        .is_ok()
}

fn refresh_screens(screens: &mut Screens, tx: &Sender<Msg>) {
    match screens.refresh(Instant::now()) {
        Some(Refresh::Watch) => {
            if !spawn_watcher(tx.clone()) {
                screens.lost(Instant::now());
            }
            if !screens.list.is_empty() {
                return;
            }
        }
        Some(Refresh::Poll) => {}
        None => return,
    }
    if let Some(fresh) = outputs::x11() {
        screens.take(fresh);
    }
}

fn first_outputs(rx: &Receiver<Msg>, screens: &mut Screens) -> bool {
    let until = Instant::now() + FIRST_OUTPUTS;
    let mut woke = false;
    while let Some(left) = until.checked_duration_since(Instant::now()) {
        match rx.recv_timeout(left) {
            Ok(Msg::Outputs(fresh)) => {
                screens.outputs(fresh);
                break;
            }
            Ok(Msg::OutputsDisconnected) => {
                screens.lost(Instant::now());
                break;
            }
            Ok(Msg::Quit) => {
                QUIT.store(true, Ordering::SeqCst);
                break;
            }
            Ok(Msg::Wake) => woke = true,
            Ok(Msg::Hypr | Msg::HyprLost) => {}
            Err(_) => break,
        }
    }
    woke
}

fn swap_menu(menu: &mut Arc<Vec<(String, String)>>, fresh: Vec<(String, String)>) -> bool {
    if **menu == fresh {
        return false;
    }
    *menu = Arc::new(fresh);
    true
}

pub fn menu_text(s: &str) -> String {
    s.replace('_', "__")
}

fn menu_items(lib: &Library, broken: &[std::path::PathBuf]) -> Vec<(String, String)> {
    lib.playable()
        .take(MENU_ITEMS)
        .map(|i| {
            let title = if broken.contains(&i.dir) {
                format!("{} (crashes)", i.title)
            } else {
                i.title.clone()
            };
            (i.key.clone(), title)
        })
        .collect()
}

pub fn run(autostart: bool) -> Result<()> {
    if autostart && !Config::load().autostart {
        return Ok(());
    }
    let Some(_lock) = lock() else {
        if sys::runtime_dir().is_some() {
            return Ok(());
        }
        anyhow::bail!("XDG_RUNTIME_DIR is missing or not private");
    };
    quit_on_signals();
    let view = Arc::new(Mutex::new(View::default()));
    let (tx, rx) = mpsc::channel();
    let handle = Tray {
        view: view.clone(),
        tx: tx.clone(),
    }
    .assume_sni_available(true)
    .spawn()
    .map_err(|e| anyhow::anyhow!("no system tray: {e}"));
    let handle = match handle {
        Ok(h) => Some(h),
        Err(e) => {
            eprintln!("kereru: {e:#}, running without a tray icon");
            None
        }
    };

    let mut cfg = Config::load();
    let mut stamp = config::stamp();
    let mut lib = library::scan();
    let mut scanned = Instant::now();
    let mut screens = Screens::new(
        std::env::var_os("WAYLAND_DISPLAY").is_some(),
        Instant::now(),
    );
    let mut woke = false;
    if screens.refresh(Instant::now()) == Some(Refresh::Watch) {
        if spawn_watcher(tx.clone()) {
            woke = first_outputs(&rx, &mut screens);
        } else {
            screens.lost(Instant::now());
        }
    }
    if screens.list.is_empty() {
        if let Some(fresh) = outputs::x11() {
            screens.take(fresh);
        }
    }
    let mut battery = cfg.pause_on_battery && sys::on_battery();
    let mut battery_at = Instant::now();
    let hypr = sys::hyprland();
    let hypr_pending = Arc::new(AtomicBool::new(false));
    let mut hypr_live = hypr && spawn_hypr_watcher(tx.clone(), hypr_pending.clone());
    let mut covered = sys::Covered::default();
    let mut covered_at: Option<Instant> = None;
    let mut sup = Supervisor::new(
        Engine::start,
        engine::log_path(),
        hypr.then_some(sys::hypr_layer_pids as LayerProbe),
    );
    let mut notified: Option<Plan> = None;
    let mut scaler = crate::scale::Scaler::default();
    let mut fitter = crate::fit::Fitter::default();
    let mut shown = View::default();
    let mut menu = Arc::new(menu_items(&lib, &sup.broken));
    let mut menu_scan = scanned;
    let mut broken_count = sup.broken.len();
    let mut publisher = colors::Publisher::new(colors::dir());
    let mut accent = colors::Accent::new();
    let mut kde_lock = colors::KdeLock::new();
    let mut kde_desktop = colors::KdeDesktop::new();
    let kde_desk = colors::kde_desktop_ready();
    let shots_ready = colors::shots_dir().is_some_and(|d| std::fs::create_dir_all(d).is_ok());

    loop {
        if QUIT.load(Ordering::SeqCst) {
            break;
        }
        let mut force = std::mem::take(&mut woke);
        let tick = if sup.handing_over() {
            HANDOVER_TICK
        } else {
            TICK
        };
        match rx.recv_timeout(tick) {
            Ok(Msg::Quit) | Err(RecvTimeoutError::Disconnected) => break,
            Ok(Msg::Wake) => force = true,
            Ok(Msg::Outputs(fresh)) => screens.outputs(fresh),
            Ok(Msg::OutputsDisconnected) => screens.lost(Instant::now()),
            Ok(Msg::Hypr) => {}
            Ok(Msg::HyprLost) => hypr_live = false,
            Err(RecvTimeoutError::Timeout) => {}
        }
        let now_stamp = config::stamp();
        if force || now_stamp != stamp {
            stamp = now_stamp;
            let fresh = Config::load();
            let picked_new = fresh.wallpaper != cfg.wallpaper || fresh.monitors != cfg.monitors;
            cfg = fresh;
            if picked_new {
                lib = library::scan();
                scanned = Instant::now();
            }
            battery = cfg.pause_on_battery && sys::on_battery();
        }
        if scanned.elapsed() >= SCAN_EVERY {
            lib = library::scan();
            scanned = Instant::now();
        }
        refresh_screens(&mut screens, &tx);
        let monitors = &screens.list;
        if battery_at.elapsed() >= BATTERY_EVERY {
            battery = cfg.pause_on_battery && sys::on_battery();
            battery_at = Instant::now();
        }

        if hypr && (cfg.pause_on_fullscreen || cfg.pause_on_windows) {
            let stale = hypr_pending.swap(false, Ordering::SeqCst)
                || !hypr_live
                || covered_at.is_none_or(|t| t.elapsed() >= HYPR_EVERY);
            if stale {
                covered = sys::hypr_covered().unwrap_or_default();
                covered_at = Some(Instant::now());
            }
        } else {
            covered = sys::Covered::default();
            covered_at = None;
        }
        let fullscreen = cfg.pause_on_fullscreen && covered.fullscreen;
        let windows = cfg.pause_on_windows && covered.windows;
        let mut want = engine::plan(&cfg, &lib, monitors);
        let mut desk = Vec::new();
        if kde_desk {
            want.screens.retain(|(screen, _)| {
                let item = cfg.wallpaper_for(screen).and_then(|k| lib.current(k));
                match item.and_then(|i| i.video.map(|v| (v, i.preview))) {
                    Some((video, still)) => {
                        desk.push(colors::DeskVideo {
                            screen: screen.clone(),
                            video,
                            still,
                        });
                        false
                    }
                    None => true,
                }
            });
        }
        if hypr {
            want.fullscreen_pause = false;
        }
        want.shot = want
            .screens
            .first()
            .and_then(|(m, _)| cfg.wallpaper_for(m))
            .and_then(colors::shot_path)
            .filter(|_| shots_ready);
        fitter.apply(&mut want, monitors);
        scaler.apply(&mut want, monitors);
        let bin = engine::engine_path();
        let mut problem = sup.step(&want, bin.as_deref());
        if sup.gave_up_on.is_some() && sup.gave_up_on != notified {
            notified = sup.gave_up_on.clone();
            let title = monitors
                .first()
                .and_then(|m| cfg.wallpaper_for(&m.name))
                .or(cfg.wallpaper.as_deref())
                .map(|k| lib.title(k))
                .unwrap_or_default();
            sys::spawn_detached(
                "notify-send",
                [
                    "-a",
                    "kererū",
                    "-i",
                    "dialog-warning",
                    "Live wallpaper can't play",
                    &format!("{title} keeps crashing the wallpaper engine. Pick another one."),
                ],
            );
        } else if sup.gave_up_on.is_none() {
            notified = None;
        }
        if problem.is_none()
            && cfg.wallpaper.is_some()
            && want.screens.is_empty()
            && desk.is_empty()
        {
            problem = Some(if monitors.is_empty() {
                "No screens found".into()
            } else if monitors
                .iter()
                .filter_map(|m| cfg.wallpaper_for(&m.name))
                .any(|k| lib.unsupported(k))
            {
                library::WEB_NOTE.into()
            } else {
                "The chosen wallpaper isn't installed anymore".into()
            });
        }
        let pause = cfg.paused || battery || fullscreen || windows;
        if let Some(e) = sup.engine.as_mut() {
            e.set_paused(pause);
        }
        let playing = match (&sup.engine, &sup.running_plan) {
            (Some(_), Some(p)) => colors::playing_key(&p.screens, |m| cfg.wallpaper_for(m)),
            _ => None,
        }
        .or_else(|| desk.first().and_then(|d| cfg.wallpaper_for(&d.screen)));
        accent.follow(playing, cfg.match_accent, |k| {
            lib.current(k).and_then(|i| i.preview.clone())
        });
        kde_desktop.follow(&desk, pause);
        kde_lock.follow(
            playing
                .filter(|_| cfg.lock_screen)
                .and_then(|k| lib.current(k))
                .as_ref()
                .map(colors::Lock::of)
                .as_ref(),
        );
        publisher.publish(playing, cfg.lock_screen, |k| {
            let item = lib.current(k);
            (
                item.as_ref().and_then(|i| i.preview.clone()),
                item.as_ref().map(colors::Lock::of),
            )
        });

        let current = monitors
            .first()
            .and_then(|m| cfg.wallpaper_for(&m.name))
            .or(cfg.wallpaper.as_deref())
            .map(str::to_string);
        if menu_scan != scanned || broken_count != sup.broken.len() {
            swap_menu(&mut menu, menu_items(&lib, &sup.broken));
            menu_scan = scanned;
            broken_count = sup.broken.len();
        }
        let next = View {
            current_title: current.as_deref().map(|k| lib.title(k)).unwrap_or_default(),
            current,
            items: Arc::clone(&menu),
            screens: want.screens.len(),
            running: sup.engine.is_some(),
            paused: pause,
            battery,
            fullscreen,
            windows,
            problem,
            cfg: Some(cfg.clone()),
        };
        if next != shown {
            *view.lock().unwrap_or_else(|e| e.into_inner()) = next.clone();
            shown = next;
            if let Some(h) = handle.as_ref() {
                h.update(|_| {});
            }
        }
    }
    sup.stop();
    kde_desktop.release();
    publisher.publish(None, false, |_| (None, None));
    drop(handle);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mon(name: &str) -> Monitor {
        Monitor {
            name: name.into(),
            label: name.into(),
            size: None,
        }
    }

    #[test]
    fn screens_stay_on_the_watcher_through_empty_snapshots() {
        let t = Instant::now();
        let mut s = Screens::new(true, t);
        assert_eq!(s.refresh(t), Some(Refresh::Watch));
        s.outputs(vec![mon("DP-1")]);
        s.outputs(Vec::new());
        assert_eq!(s.list, vec![mon("DP-1")]);
        for secs in [1, 5, 60, 3600] {
            assert_eq!(s.refresh(t + Duration::from_secs(secs)), None);
        }
        s.outputs(vec![mon("HDMI-A-1")]);
        assert_eq!(s.list, vec![mon("HDMI-A-1")]);
    }

    #[test]
    fn screens_respawn_the_watcher_with_backoff() {
        let t = Instant::now();
        let mut s = Screens::new(true, t);
        assert_eq!(s.refresh(t), Some(Refresh::Watch));
        s.lost(t);
        assert_eq!(s.refresh(t + Duration::from_secs(4)), None);
        assert_eq!(s.refresh(t + Duration::from_secs(5)), Some(Refresh::Watch));
        assert_eq!(s.refresh(t + Duration::from_secs(6)), None);
        let mut at = t + Duration::from_secs(5);
        for wait in [10, 20, 40, 60, 60] {
            s.lost(at);
            assert_eq!(s.refresh(at + Duration::from_secs(wait - 1)), None);
            at += Duration::from_secs(wait);
            assert_eq!(s.refresh(at), Some(Refresh::Watch));
        }
        s.outputs(vec![mon("DP-1")]);
        s.lost(at);
        assert_eq!(s.refresh(at + MONITOR_EVERY), Some(Refresh::Watch));
    }

    #[test]
    fn the_menu_is_only_rebuilt_when_it_changes() {
        let item = |k: &str| (k.to_string(), menu_text(k));
        let mut menu = Arc::new(vec![item("a"), item("b")]);
        let before = Arc::clone(&menu);
        assert!(!swap_menu(&mut menu, vec![item("a"), item("b")]));
        assert!(Arc::ptr_eq(&menu, &before));
        assert!(swap_menu(&mut menu, vec![item("a"), item("c_d")]));
        assert!(!Arc::ptr_eq(&menu, &before));
        assert_eq!(menu[1], ("c_d".to_string(), "c__d".to_string()));
    }

    #[test]
    fn screens_poll_only_without_wayland() {
        let t = Instant::now();
        let mut s = Screens::new(false, t);
        assert_eq!(s.refresh(t), None);
        assert_eq!(s.refresh(t + MONITOR_EVERY), Some(Refresh::Poll));
        assert_eq!(s.refresh(t + MONITOR_EVERY), None);
        s.take(vec![mon("eDP-1")]);
        s.take(Vec::new());
        assert_eq!(s.list, vec![mon("eDP-1")]);
    }

    #[test]
    fn status_lines() {
        let mut v = View::default();
        assert_eq!(status_line(&v), "Pick a wallpaper to get started");
        v.current = Some("1".into());
        v.running = true;
        v.screens = 2;
        assert_eq!(status_line(&v), "Playing on 2 screens");
        v.paused = true;
        v.battery = true;
        v.cfg = Some(Config::default());
        assert_eq!(status_line(&v), "Paused on battery");
        v.battery = false;
        v.fullscreen = true;
        assert_eq!(status_line(&v), "Paused while an app is fullscreen");
        v.fullscreen = false;
        v.windows = true;
        assert_eq!(status_line(&v), "Paused while windows are open");
        v.problem = Some("boom".into());
        assert_eq!(status_line(&v), "boom");
    }

    #[test]
    fn supervisor_reports_missing_engine() {
        let mut s = Supervisor::new(Engine::start_direct, None, None);
        let plan = engine::plan(&Config::default(), &Library::default(), &[]);
        assert!(s.step(&plan, None).unwrap().contains("isn't installed"));
        assert!(s
            .step(&plan, Some(std::path::Path::new("/bin/true")))
            .is_none());
        assert!(s.engine.is_none());
    }

    #[test]
    fn supervisor_gives_up_fast_on_instant_crashes() {
        let mut s = Supervisor::new(Engine::start_direct, None, None);
        let plan = Plan {
            screens: vec![("X".into(), std::path::PathBuf::from("/nonexistent"))],
            assets: None,
            fps: 30,
            sound: false,
            volume: 0,
            scaling: "fill",
            letterbox: Vec::new(),
            fullscreen_pause: true,
            shot: None,
        };
        let bin = std::path::Path::new("/bin/false");
        for _ in 0..=MAX_INSTANT {
            s.retry_at = Instant::now();
            s.step(&plan, Some(bin));
            std::thread::sleep(Duration::from_millis(80));
        }
        let msg = s.step(&plan, Some(bin));
        assert!(msg.unwrap().contains("keeps crashing"));
        assert_eq!(s.broken, [std::path::PathBuf::from("/nonexistent")]);
    }

    #[test]
    fn supervisor_gives_up_after_repeated_quick_crashes() {
        let mut s = Supervisor::new(Engine::start_direct, None, None);
        let plan = Plan {
            screens: vec![("X".into(), std::path::PathBuf::from("/nonexistent"))],
            assets: None,
            fps: 30,
            sound: false,
            volume: 0,
            scaling: "fill",
            letterbox: Vec::new(),
            fullscreen_pause: true,
            shot: None,
        };
        let bin = std::path::Path::new("/bin/false");
        for _ in 0..(MAX_FAILURES * 2) {
            s.retry_at = Instant::now();
            s.step(&plan, Some(bin));
            std::thread::sleep(Duration::from_millis(80));
        }
        let msg = s.step(&plan, Some(bin));
        assert!(msg.unwrap().contains("keeps crashing"));
        let other = Plan {
            fps: 60,
            ..plan.clone()
        };
        s.retry_at = Instant::now();
        assert!(s.step(&other, Some(bin)).is_none());
        assert!(s.engine.is_some());
        s.stop();
    }

    fn sleeper(tag: &str) -> std::path::PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let p = std::env::temp_dir().join(format!("kereru-sleeper-{tag}-{}", std::process::id()));
        std::fs::write(&p, "#!/bin/sh\nexec sleep 30\n").unwrap();
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o755)).unwrap();
        p
    }

    fn plan_for(dir: &str) -> Plan {
        Plan {
            screens: vec![("X".into(), std::path::PathBuf::from(dir))],
            assets: None,
            fps: 30,
            sound: false,
            volume: 0,
            scaling: "fill",
            letterbox: Vec::new(),
            fullscreen_pause: true,
            shot: None,
        }
    }

    #[test]
    fn switching_keeps_the_old_engine_until_the_new_one_is_up() {
        let bin = sleeper("blind");
        let mut s = Supervisor::new(Engine::start_direct, None, None);
        s.step(&plan_for("/a"), Some(&bin));
        assert!(s.engine.is_some() && !s.handing_over());
        s.step(&plan_for("/b"), Some(&bin));
        assert!(s.handing_over());
        assert!(s.engine.is_some());
        s.step(&plan_for("/b"), Some(&bin));
        assert!(s.handing_over());
        s.outgoing.as_mut().unwrap().since = Instant::now() - HANDOVER_BLIND;
        s.step(&plan_for("/b"), Some(&bin));
        assert!(!s.handing_over());
        s.stop();
        let _ = std::fs::remove_file(bin);
    }

    #[test]
    fn switching_waits_for_the_new_layer() {
        fn none() -> Option<Vec<i32>> {
            Some(Vec::new())
        }
        let bin = sleeper("layer");
        let mut s = Supervisor::new(Engine::start_direct, None, Some(none));
        s.step(&plan_for("/a"), Some(&bin));
        s.step(&plan_for("/b"), Some(&bin));
        s.outgoing.as_mut().unwrap().since = Instant::now() - HANDOVER_BLIND;
        s.step(&plan_for("/b"), Some(&bin));
        assert!(s.handing_over());
        s.outgoing.as_mut().unwrap().since = Instant::now() - HANDOVER_MAX;
        s.step(&plan_for("/b"), Some(&bin));
        assert!(!s.handing_over());
        s.step(&plan_for("/c"), Some(&bin));
        s.step(&plan_for("/d"), Some(&bin));
        assert!(s.handing_over());
        s.step(
            &Plan {
                screens: Vec::new(),
                ..plan_for("/d")
            },
            Some(&bin),
        );
        assert!(!s.handing_over() && s.engine.is_none());
        let _ = std::fs::remove_file(bin);
    }
}
