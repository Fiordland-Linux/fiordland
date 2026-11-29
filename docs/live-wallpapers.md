# Live wallpapers

Kererū plays Wallpaper Engine wallpapers on your Fiordland desktop. It is an optional extra and is not installed by default.

Wallpaper Engine is proprietary Windows software. You need to own it on Steam. Kererū plays the wallpapers that Steam has downloaded for you, and it can browse the Workshop and download new ones itself once you sign in. The drawing is done by the open-source [linux-wallpaperengine](https://github.com/Almamu/linux-wallpaperengine).

## Set it up

```
tawaki install kereru
```

1. In Steam, open **Settings → Compatibility** and turn on Steam Play for all other titles.
2. Install Wallpaper Engine. Kererū needs the assets it downloads. You don't have to run it.
3. Open **Live Wallpapers** from the app menu and click a wallpaper, or get new ones from the **workshop** tab.

From then on Kererū starts when you log in and keeps playing your pick. Its icon sits in the tray.

## Choosing wallpapers

The picker shows every wallpaper it finds, with a preview. Click **all screens** to set one wallpaper everywhere, or click a screen's name to give that screen its own. Search and the scene and video filters narrow the list.

Previews of wallpapers marked mature on the Workshop are blurred. Turn on **show mature previews** in the settings to see them.

Wallpapers made for a different screen shape are fitted by **fit to screen** in the settings. **auto**, the default, covers the screen unless that would cut off too much of the wallpaper, such as a portrait wallpaper on a wide screen; then it shows the whole wallpaper with black bars. **fill** always covers the screen, and **fit** always shows the whole wallpaper.

Kererū plays scene and video wallpapers. Web and application wallpapers aren't supported. Web wallpapers show up greyed out, and you can't pick them.

## Safety

Workshop wallpapers are files made by strangers, so Kererū runs the engine in a [bubblewrap](https://github.com/containers/bubblewrap) sandbox. Inside it the engine has no network access and can't see your home folder. It can only read the wallpapers it is showing, Wallpaper Engine's assets, the system's libraries, and your display. When sound is on, it can also use your sound server. It also runs with no special privileges, can't debug other programs or load kernel modules, and only gets the one display connection your session uses (Wayland or X11, not both).

The sandbox can't limit what the engine does with your display. It draws through the same Wayland or X11 connection as your other apps, so a wallpaper that broke out of the engine itself could still ask the compositor for things any app can, such as reading the screen or typing into other windows. Fiordland's Hyprland setup offers no way to take those away from one app. Only use wallpapers from creators you trust if that worries you.

Web wallpapers aren't supported because they would need a web browser engine running untrusted code.

## Getting new wallpapers

The **workshop** tab shows wallpapers from the Steam Workshop: trending, most subscribed or newest. Type in the search box and press Enter to search. The scene and video filters work here too. Web wallpapers are listed but greyed out.

### One-click installs

Sign in once under **one-click installs** in the settings, with a Steam account that owns Wallpaper Engine. A terminal opens where you type your password and, if Steam asks, a Steam Guard code. After that, **get** downloads the wallpaper straight into Kererū and plays it. Steam doesn't need to be open.

Kererū does this with its own copy of Valve's steamcmd, which it fetches from Valve the first time and keeps in `~/.local/share/kereru/steamcmd`, apart from your Steam app. Kererū never sees your password. You type it into steamcmd, and steamcmd keeps its own sign-in token. **sign out** deletes that token. steamcmd is a 32-bit program, so it needs `lib32-gcc-libs`, which Steam installs too.

If steamcmd can't download a wallpaper, or Steam has signed it out, **get** falls back to opening the Workshop page.

### Without signing in

1. Press **get** on a wallpaper. Steam opens its Workshop page.
2. Press **Subscribe** in Steam.
3. The button says **waiting for Steam** while Steam downloads it. When it's done, Kererū plays it and the button changes to **use**.

If Steam isn't installed, **get** opens the page in your web browser instead. Clicking a preview opens the wallpaper's Workshop page.

### Removing wallpapers

Hover over a wallpaper in **my wallpapers** and press the bin. Wallpapers Kererū downloaded are deleted from your PC. For wallpapers you subscribed to in Steam, Kererū opens the Workshop page in Steam so you can press **Unsubscribe**: Steam has no way for other apps to unsubscribe for you. Kererū notices when Steam has removed it. If the wallpaper was playing, Kererū switches to another one.

The tab reads Steam's public Workshop pages, item details and preview images over HTTPS. It needs no API key.

## Pausing

The tray menu has **Pause** and **Resume**. By default the wallpaper also pauses:

- while an app is fullscreen, such as a game or a video
- while a laptop runs on battery

Turn either off in the picker's settings or from the tray menu. Sound is off until you turn on **play sound**.

**Stop live wallpaper** in the tray menu, or `kereru --stop`, stops playing and brings back your normal wallpaper.

## Desktop colors

While a wallpaper plays, Kererū saves a small copy of its preview so Fiordland can match the desktop's colors to it. When you stop the wallpaper or quit Kererū, the colors go back to following your normal wallpaper.

## From the terminal

```
kereru --pause
kereru --resume
kereru --toggle
kereru --next
kereru --stop
kereru --status
```

`kereru --toggle` works well bound to a key in your window manager.

## When something goes wrong

- **The picker says Wallpaper Engine isn't installed.** Install it in Steam with Steam Play turned on. Scene wallpapers need its assets.
- **A wallpaper is black or keeps crashing.** Kererū stops retrying after a few crashes and tells you so. Pick another one. The engine's output is in `~/.local/state/kereru/engine.log`.
- **The workshop tab can't load.** It needs an internet connection to `steamcommunity.com` and `api.steampowered.com`. Your own wallpapers still work offline.
- **Get stays on waiting for Steam.** Make sure you pressed Subscribe in Steam and that the download has finished in Steam's Downloads page. Kererū keeps watching for two hours. After that, press **rescan** in the settings.
- **Every wallpaper fails to start.** The sandbox needs unprivileged user namespaces. Some hardened kernels turn them off. The engine's output in `~/.local/state/kereru/engine.log` will say so.
- **No tray icon.** Your panel needs to support tray icons (StatusNotifierItem). The wallpaper still plays. Use the picker or the terminal commands.
- **Stop it starting at login.** Turn off **start when I log in** in the picker.
- **Remove it.** `tawaki remove kereru`. Your settings stay in `~/.config/kereru`.
