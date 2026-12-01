# Kererū

Live wallpapers for Fiordland Linux. Kererū plays the Wallpaper Engine
wallpapers you have downloaded from the Steam Workshop on your desktop, with a
tray icon to pause and switch them and a picker with previews. The picker can
also browse the Workshop, and download wallpapers itself with Valve's steamcmd
once you sign in, or hand them to Steam to download.

Wallpaper Engine is proprietary software. You need to own it on Steam. Kererū
only plays the wallpapers and assets that Steam has already downloaded to your
machine. The drawing is done by the open-source
[linux-wallpaperengine](https://github.com/Almamu/linux-wallpaperengine).

## Install

Kererū is an optional extra:

```sh
tawaki install kereru
```

or `sudo pacman -S kereru`. Then:

1. In Steam, turn on Steam Play for all titles and install Wallpaper Engine.
   It downloads the shared assets that scene wallpapers need. You don't have to
   run it.
2. Open **Live Wallpapers** from the app menu. In **Workshop**, find a
   wallpaper and press **get**. Steam downloads it in the background and
   Kererū starts playing it when it's done.
3. Wallpapers you already subscribed to are in **Library**.

Kererū starts on its own when you log in. On Hyprland, Fiordland starts it from
its Hyprland config. On niri, GNOME, KDE and other desktops it uses XDG autostart.
On sway, labwc, i3, bspwm and openbox, rawaru adds it to your window manager's
startup.

Kererū colors the kitty terminal to match the playing wallpaper. On KDE
Plasma it also sets Plasma's accent color to match, and plays the wallpaper on
the lock screen. Each can be turned off in **Settings**. Turning the lock screen off gives the lock screen back its old
wallpaper.

## Using it

- **Picker**: choose a wallpaper for all screens, or a different one for each
  screen. Previews of wallpapers marked mature are blurred until you choose to
  show them.
- **Workshop**: browse trending, most subscribed and newest wallpapers, or
  search, and filter by scene or video. Without signing in, **get** opens the
  item in Steam, or on the Workshop website if Kererū finds no Steam library,
  and Kererū watches for Steam's download for two hours.
- **One-click installs**: sign in once in the settings. Kererū fetches Valve's
  steamcmd into `~/.local/share/kereru/steamcmd`, runs it with its own home
  folder there, and opens a terminal where you sign in. Kererū never sees your
  password, only steamcmd's output. After that **get** downloads the wallpaper
  with steamcmd and plays it. Needs `lib32-gcc-libs`.
- **Remove**: the bin on a wallpaper deletes ones Kererū downloaded. For ones
  Steam subscribed to it opens the Workshop page in Steam so you can press
  Unsubscribe, and notices when Steam has removed it.
- **Fit to screen**: auto covers the screen unless that would cut off too much
  of a wallpaper made for another shape, then it shows black bars. fill and
  fit force one or the other.
- **Tray**: pause and resume, next wallpaper, switch, sound, open the picker,
  quit. Left click opens the picker.
- **Pausing**: by default the wallpaper pauses while an app is fullscreen and
  while a laptop runs on battery. You can turn either off.
- **Sound** is off by default.

From a terminal:

```
kereru             open the picker
kereru --tray      run the background service with a tray icon
kereru --pause     pause
kereru --resume    resume
kereru --toggle    pause or resume
kereru --next      switch to the next wallpaper
kereru --stop      stop playing and go back to your normal wallpaper
kereru --status    show what is playing
```

The workshop tab reads Steam's public Workshop pages from
`steamcommunity.com`, item details from `api.steampowered.com` and previews from
Steam's image servers, over HTTPS only. It needs no API key and sends nothing
about you beyond a normal web request.

Settings live in `~/.config/kereru/kereru.conf`. The engine's output goes to
`~/.local/state/kereru/engine.log`.

While a wallpaper plays, Kererū writes `~/.local/state/kereru/colors.json` and a
small copy of its preview, `colors.png` (at most 320×180, first frame of an
animated preview), so the desktop can take its colors from it. The JSON is
`{"playing":true,"key":"…","image":"/abs/path/colors.png"}`, without `image`
when there is no preview, or `{"playing":false}` when nothing plays. It is
rewritten only when the wallpaper or the playing state changes. To stop Kererū from starting at login, turn
off "start when I log in" in the picker's settings.

## Wallpaper folders

Kererū looks in each Steam library for Workshop items (app 431960) and for
Wallpaper Engine's own `projects/myprojects` and `projects/defaultprojects`. It
also looks in `~/.local/share/kereru/wallpapers`, where each wallpaper is a folder
with a `project.json`. Native Steam, Flatpak Steam and Snap Steam are all found.

Kererū plays scene and video wallpapers. Web and application wallpapers aren't
supported yet. Web wallpapers are listed greyed out and can't be picked, because
they would need a web browser engine running untrusted code.

## Sandbox

Workshop wallpapers are untrusted files, so Kererū runs the engine inside
[bubblewrap](https://github.com/containers/bubblewrap). The engine gets no
network and no home folder. It can read `/usr`, the engine's own folder, a few
files from `/etc`, the wallpaper folders it is showing and the Wallpaper Engine
assets, all read-only. It can also reach the one display socket of your session
(Wayland or X11, never both), `/dev/dri` and the GPU devices, and the sound
server socket when sound is on. There is no session D-Bus, no Steam folder and
no `$XDG_RUNTIME_DIR` beyond those sockets. Everything else is an empty, private
`/tmp`.

It runs with every capability dropped, in its own session, with nested user
namespaces switched off, and with a seccomp filter that refuses debugging,
module loading, `bpf`, `perf_event_open`, `io_uring`, the mount family and a few
dozen other calls it never needs. It dies with Kererū. This needs unprivileged
user namespaces, which some hardened kernels turn off.

Web wallpapers are never started, because the web browser engine (CEF) they
need would run untrusted code. The packaged engine bundles a recent CEF anyway,
and `tools/cef-check.py` in the Fiordland repository fails when the bundled CEF
falls more than one Chromium major version behind stable. Do not run web
wallpapers under this sandbox as it is: it turns off nested user namespaces, so
CEF's own sandbox could not start.

## License

GPL-3.0-only.
