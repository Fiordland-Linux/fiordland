use crate::config;
use std::process::{Command, Stdio};
use wayland_client::protocol::{wl_output, wl_registry};
use wayland_client::{Connection, Dispatch, QueueHandle};

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Monitor {
    pub name: String,
    pub label: String,
    pub size: Option<(u32, u32)>,
}

#[derive(Clone, Default)]
struct Info {
    name: Option<String>,
    description: Option<String>,
    make: String,
    model: String,
    size: Option<(u32, u32)>,
}

struct Out {
    output: wl_output::WlOutput,
    pending: Info,
    done: Option<Info>,
}

#[derive(Default)]
struct State {
    outputs: Vec<(u32, Out)>,
}

impl Dispatch<wl_registry::WlRegistry, ()> for State {
    fn event(
        state: &mut Self,
        registry: &wl_registry::WlRegistry,
        event: wl_registry::Event,
        _: &(),
        _: &Connection,
        qh: &QueueHandle<Self>,
    ) {
        match event {
            wl_registry::Event::GlobalRemove { name } => {
                if let Some(i) = state.outputs.iter().position(|(id, _)| *id == name) {
                    state.outputs.remove(i).1.output.release();
                }
            }
            wl_registry::Event::Global {
                name,
                interface,
                version,
            } if interface == "wl_output"
                && version >= 4
                && state.outputs.len() < config::MAX_MONITORS =>
            {
                let output = registry.bind::<wl_output::WlOutput, _, _>(name, 4, qh, name);
                state.outputs.push((
                    name,
                    Out {
                        output,
                        pending: Info::default(),
                        done: None,
                    },
                ));
            }
            _ => {}
        }
    }
}

impl Dispatch<wl_output::WlOutput, u32> for State {
    fn event(
        state: &mut Self,
        _: &wl_output::WlOutput,
        event: wl_output::Event,
        id: &u32,
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        let Some((_, out)) = state.outputs.iter_mut().find(|(n, _)| n == id) else {
            return;
        };
        let info = &mut out.pending;
        match event {
            wl_output::Event::Name { name } => info.name = Some(name),
            wl_output::Event::Description { description } => info.description = Some(description),
            wl_output::Event::Mode {
                flags: wayland_client::WEnum::Value(f),
                width,
                height,
                ..
            } if f.contains(wl_output::Mode::Current) && width > 0 && height > 0 => {
                info.size = Some((width as u32, height as u32));
            }
            wl_output::Event::Geometry { make, model, .. } => {
                info.make = make;
                info.model = model;
            }
            wl_output::Event::Done => out.done = Some(out.pending.clone()),
            _ => {}
        }
    }
}

impl State {
    fn snapshot(&self) -> Vec<Monitor> {
        let mut list: Vec<Monitor> = self
            .outputs
            .iter()
            .filter_map(|(_, o)| {
                let o = o.done.as_ref()?;
                let name = o.name.clone()?;
                config::valid_monitor(&name).then(|| Monitor {
                    label: label(&name, &o.make, &o.model, o.description.as_deref()),
                    name,
                    size: o.size,
                })
            })
            .collect();
        list.sort();
        list.dedup_by(|a, b| a.name == b.name);
        list
    }
}

fn label(name: &str, make: &str, model: &str, description: Option<&str>) -> String {
    let pretty = [make, model]
        .iter()
        .map(|s| s.trim())
        .filter(|s| !s.is_empty() && !s.eq_ignore_ascii_case("unknown"))
        .collect::<Vec<_>>()
        .join(" ");
    let pretty = if pretty.is_empty() {
        description.unwrap_or("").trim().to_string()
    } else {
        pretty
    };
    let pretty = crate::sys::clean_text(&pretty, 48);
    if pretty.is_empty() || pretty == name {
        name.to_string()
    } else {
        format!("{name} · {pretty}")
    }
}

fn wayland() -> Option<Vec<Monitor>> {
    watch_wayland(|_| false)
}

pub fn watch_wayland(keep: impl FnMut(&[Monitor]) -> bool) -> Option<Vec<Monitor>> {
    std::env::var_os("WAYLAND_DISPLAY")?;
    watch(Connection::connect_to_env().ok()?, keep)
}

fn watch(conn: Connection, mut keep: impl FnMut(&[Monitor]) -> bool) -> Option<Vec<Monitor>> {
    let mut queue = conn.new_event_queue();
    let qh = queue.handle();
    conn.display().get_registry(&qh, ());
    let mut state = State::default();
    queue.roundtrip(&mut state).ok()?;
    queue.roundtrip(&mut state).ok()?;
    loop {
        let list = state.snapshot();
        if !keep(&list) {
            return Some(list);
        }
        queue.blocking_dispatch(&mut state).ok()?;
    }
}

pub fn parse_xrandr(text: &str) -> Vec<Monitor> {
    let mut list: Vec<Monitor> = text
        .lines()
        .skip(1)
        .filter_map(|l| {
            let name = l.split_whitespace().last()?;
            let size = l.split_whitespace().nth(2).and_then(xrandr_size);
            config::valid_monitor(name).then(|| Monitor {
                name: name.to_string(),
                label: name.to_string(),
                size,
            })
        })
        .take(config::MAX_MONITORS)
        .collect();
    list.sort();
    list.dedup();
    list
}

fn xrandr_size(geo: &str) -> Option<(u32, u32)> {
    let (w, rest) = geo.split_once('x')?;
    let w = w.split('/').next()?.parse().ok()?;
    let h = rest.split(['/', '+']).next()?.parse().ok()?;
    Some((w, h))
}

pub fn x11() -> Option<Vec<Monitor>> {
    std::env::var_os("DISPLAY")?;
    let out = Command::new("/usr/bin/xrandr")
        .arg("--listactivemonitors")
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .ok()?;
    out.status
        .success()
        .then(|| parse_xrandr(&String::from_utf8_lossy(&out.stdout)))
}

pub fn list() -> Vec<Monitor> {
    wayland()
        .filter(|l| !l.is_empty())
        .or_else(x11)
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn xrandr_monitors() {
        let text = "Monitors: 2\n 0: +*eDP-1 1920/344x1080/194+0+0  eDP-1\n 1: +HDMI-1 2560/597x1440/336+1920+0  HDMI-1\n 2: +bad name 1/1x1/1+0+0  --evil\n";
        let names: Vec<_> = parse_xrandr(text).into_iter().map(|m| m.name).collect();
        assert_eq!(names, vec!["HDMI-1", "eDP-1"]);
        let sizes: Vec<_> = parse_xrandr(text).into_iter().map(|m| m.size).collect();
        assert_eq!(sizes, vec![Some((2560, 1440)), Some((1920, 1080))]);
    }

    enum A<'a> {
        U(u32),
        S(&'a str),
    }

    struct Mock {
        s: std::os::unix::net::UnixStream,
        registry: u32,
    }

    fn word(b: &[u8], i: usize) -> u32 {
        u32::from_ne_bytes(b[i * 4..i * 4 + 4].try_into().unwrap())
    }

    impl Mock {
        fn send(&mut self, obj: u32, op: u32, args: &[A]) {
            use std::io::Write;
            let mut body = Vec::new();
            for a in args {
                match a {
                    A::U(v) => body.extend(v.to_ne_bytes()),
                    A::S(v) => {
                        body.extend((v.len() as u32 + 1).to_ne_bytes());
                        body.extend(v.as_bytes());
                        body.push(0);
                        while body.len() % 4 != 0 {
                            body.push(0);
                        }
                    }
                }
            }
            let mut msg = obj.to_ne_bytes().to_vec();
            msg.extend((((body.len() as u32 + 8) << 16) | op).to_ne_bytes());
            msg.extend(body);
            self.s.write_all(&msg).unwrap();
        }

        fn recv(&mut self) -> (u32, u32, Vec<u8>) {
            use std::io::Read;
            let mut h = [0u8; 8];
            self.s.read_exact(&mut h).unwrap();
            let w = word(&h, 1);
            let mut body = vec![0u8; (w >> 16) as usize - 8];
            self.s.read_exact(&mut body).unwrap();
            (word(&h, 0), w & 0xffff, body)
        }

        fn sync(&mut self) {
            let (obj, op, b) = self.recv();
            assert_eq!((obj, op), (1, 0), "expected wl_display.sync");
            let id = word(&b, 0);
            self.send(id, 0, &[A::U(0)]);
            self.send(1, 1, &[A::U(id)]);
        }

        fn global(&mut self, name: u32) {
            self.send(self.registry, 0, &[A::U(name), A::S("wl_output"), A::U(4)]);
        }

        fn bind(&mut self, name: u32) -> u32 {
            let (obj, op, b) = self.recv();
            assert_eq!((obj, op), (self.registry, 0), "expected wl_registry.bind");
            assert_eq!(word(&b, 0), name);
            word(&b, b.len() / 4 - 1)
        }

        fn mode(&mut self, id: u32, w: u32, h: u32) {
            self.send(id, 1, &[A::U(1), A::U(w), A::U(h), A::U(60000)]);
        }

        fn describe(&mut self, id: u32, make: &str, model: &str) {
            let geometry = [0, 0, 600, 340, 0].map(A::U);
            let mut args: Vec<A> = geometry.into_iter().collect();
            args.extend([A::S(make), A::S(model), A::U(0)]);
            self.send(id, 0, &args);
        }
    }

    fn names(l: &[Monitor]) -> Vec<(String, Option<(u32, u32)>)> {
        l.iter().map(|m| (m.name.clone(), m.size)).collect()
    }

    #[test]
    fn one_connection_follows_hotplug() {
        let (client, server) = std::os::unix::net::UnixStream::pair().unwrap();
        server
            .set_read_timeout(Some(std::time::Duration::from_secs(10)))
            .unwrap();
        let conn = Connection::from_socket(client).unwrap();
        let (tx, rx) = std::sync::mpsc::channel::<Vec<Monitor>>();
        let watcher = std::thread::spawn(move || watch(conn, move |l| tx.send(l.to_vec()).is_ok()));
        type Names = Vec<(String, Option<(u32, u32)>)>;
        let until = |want: Names| -> Vec<Monitor> {
            loop {
                let l = rx
                    .recv_timeout(std::time::Duration::from_secs(10))
                    .unwrap_or_else(|_| panic!("never saw {want:?}"));
                if names(&l) == want {
                    return l;
                }
            }
        };
        let quiet = |check: &dyn Fn(&[Monitor])| {
            while let Ok(l) = rx.recv_timeout(std::time::Duration::from_millis(300)) {
                check(&l);
            }
        };

        let mut m = Mock {
            s: server,
            registry: 0,
        };
        let (obj, op, b) = m.recv();
        assert_eq!((obj, op), (1, 1), "expected wl_display.get_registry");
        m.registry = word(&b, 0);
        m.global(1);
        m.sync();
        let dp = m.bind(1);
        m.describe(dp, "Dell Inc.", "U2720Q");
        m.mode(dp, 2560, 1440);
        m.send(dp, 4, &[A::S("DP-1")]);
        m.send(dp, 2, &[]);
        m.sync();
        let first = until(vec![("DP-1".into(), Some((2560, 1440)))]);
        assert_eq!(first[0].label, "DP-1 · Dell Inc. U2720Q");

        m.global(2);
        let hdmi = m.bind(2);
        m.send(hdmi, 4, &[A::S("HDMI-A-1")]);
        quiet(&|l| {
            assert_eq!(
                names(l),
                names(&first),
                "an output shows up only after done"
            )
        });
        m.mode(hdmi, 1920, 1080);
        m.send(hdmi, 2, &[]);
        until(vec![
            ("DP-1".into(), Some((2560, 1440))),
            ("HDMI-A-1".into(), Some((1920, 1080))),
        ]);

        m.mode(dp, 1920, 1080);
        quiet(&|l| {
            assert_eq!(
                l[0].size,
                Some((2560, 1440)),
                "a mode change waits for done"
            )
        });
        m.send(dp, 2, &[]);
        until(vec![
            ("DP-1".into(), Some((1920, 1080))),
            ("HDMI-A-1".into(), Some((1920, 1080))),
        ]);

        m.send(m.registry, 1, &[A::U(1)]);
        until(vec![("HDMI-A-1".into(), Some((1920, 1080)))]);
        assert_eq!(m.recv(), (dp, 0, vec![]), "a removed output is released");
        m.send(m.registry, 1, &[A::U(2)]);
        until(vec![]);
        assert_eq!(m.recv(), (hdmi, 0, vec![]), "a removed output is released");

        drop(m);
        assert_eq!(watcher.join().unwrap(), None);
    }

    #[test]
    fn labels() {
        assert_eq!(
            label("DP-1", "Dell Inc.", "U2720Q", None),
            "DP-1 · Dell Inc. U2720Q"
        );
        assert_eq!(
            label("Virtual-1", "Unknown", "Unknown", Some("")),
            "Virtual-1"
        );
        assert_eq!(label("HDMI-A-1", "", "", Some("LG TV")), "HDMI-A-1 · LG TV");
    }
}
