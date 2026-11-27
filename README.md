# TubeLover

A lightweight macOS app for watching YouTube — it works much like the app on your iPhone, but on your Mac.
It also has a built-in **● Record** button that captures the video **with its sound** and saves it to your Desktop.

> ⚠️ **Compatibility:** TubeLover was built and tested on **macOS 12 Monterey**.
> It will probably also work on newer versions (macOS 13 Ventura and later), but **this has not been tested yet**.
> If you try it on a newer Mac, feedback is very welcome.

> TubeLover is an independent, unofficial project. It is **not affiliated with, endorsed or sponsored by YouTube or Google**. "YouTube" is a trademark of Google LLC.

---

## Features

- YouTube in its own clean window — no tabs, no address bar
- Stays signed in to your Google account
- Remembers window size and position
- Full-screen video support
- Links to other websites open in your default browser
- **● Record** button (top-right of the window, or `Cmd + Shift + R`):
  - restarts the current video from the beginning and records it
  - records **only the video area** — no YouTube controls, no mouse cursor
  - records the **sound** of the video
  - **pauses automatically while an ad is playing** and resumes when the video is back, so ads are not saved in the file (you still see them on screen as usual)
  - stops automatically when the video ends, or when you click **■ Stop**
  - saves a `.mov` file to your Desktop, named after the video

## Which macOS version do you have?

Click the Apple menu  → **About This Mac**.

| Your macOS | Status | Recording sound |
|---|---|---|
| **macOS 12 Monterey** | ✅ Built and tested | Needs the free **BlackHole** audio driver (one-time setup, see below) |
| **macOS 13 Ventura or later** (14 Sonoma, 15 Sequoia, …) | ⚠️ Probably works, **not tested** | Recorded directly — **no BlackHole needed** |
| macOS 11 Big Sur | ❓ Not tested | — |

---

## Install (all macOS versions)

1. Download `install.sh` from the **[latest release](https://github.com/gifthubtubelover-glitch/TubeLover/releases/latest)** (under **Assets**). It will be saved to your **Downloads** folder.
2. Open **Terminal** (`Cmd + Space`, type `Terminal`, press Enter).
3. Run:
   ```bash
   bash ~/Downloads/install.sh
   ```
   (If you downloaded it more than once, your Mac may have named it `install (1).sh` — delete the old copies and download it again.)
4. If a window asks you to install the **Command Line Tools**, click **Install**, wait for it to finish, then run the command again.
5. TubeLover is installed in your **Applications** folder and opens automatically.

The app is built on your own Mac from the source code in `install.sh`, so you can read exactly what it does before running it.

---

## Setting up recording

### A) macOS 12 Monterey (tested)

macOS 12 does not let apps capture system sound directly, so TubeLover uses **BlackHole**, a free virtual audio cable.

**One-time setup:**

1. Install **BlackHole 2ch** from <https://existential.audio/blackhole/> and restart your Mac.
2. Open **Audio MIDI Setup** (`Cmd + Space` → "Audio MIDI Setup").
3. Click **+** (bottom left) → **Create Multi-Output Device**.
4. Tick **both** your speakers (e.g. *iMac Speakers* / *MacBook Pro Speakers*) **and** *BlackHole 2ch*.
5. Set **Master Device** to your speakers, and tick **Drift Correction** next to *BlackHole 2ch*.

You don't need to change your sound output manually — TubeLover switches to the Multi-Output Device while recording and switches back when it's done.

**Permissions (first recording):**

- **Screen Recording** — tick *TubeLover* in **System Preferences → Security & Privacy → Privacy → Screen Recording**, then quit (`Cmd + Q`) and reopen the app.
- **Microphone** — click OK. macOS treats BlackHole as a microphone; your real microphone is never used.
- **Desktop folder** — click OK, so recordings can be saved there.

### B) macOS 13 Ventura and later (not tested)

On these versions TubeLover uses Apple's newer screen-capture system, which can record sound directly.
**You don't need BlackHole or a Multi-Output Device.**

**Permissions (first recording):**

- **Screen Recording** — tick *TubeLover* in **System Settings → Privacy & Security → Screen Recording**, then quit (`Cmd + Q`) and reopen the app.
- **Desktop folder** — click OK, so recordings can be saved there.

**Good to know:**

- The recording includes **all sound your Mac is playing** at that moment, so avoid playing other audio (or notification sounds) while recording.
- On **macOS 15 Sequoia and later**, macOS may periodically ask whether TubeLover may continue to record your screen. This is a system feature and is expected.
- Because this part has not been tested yet, please report any problem (with a screenshot of the error, if any).

You may need to grant the permissions again after reinstalling or updating the app (both A and B).

---

## Tips

- The recording resolution equals the size of the video on screen. Make the window bigger, or press **`t`** (YouTube theater mode), before clicking Record.
- While recording, the window is locked in place and stays on top of other windows.
- The button turns orange (**‖ Ad – paused**) while an ad is playing; the recording continues automatically when the video resumes.

## Keyboard shortcuts

| Action | Shortcut |
|---|---|
| Back / Forward | `Cmd + [` / `Cmd + ]` |
| Reload | `Cmd + R` |
| Home | `Cmd + Shift + H` |
| Zoom in / out / reset | `Cmd + +` / `Cmd + -` / `Cmd + 0` |
| Full screen | `Cmd + Ctrl + F` |
| Start / stop recording | `Cmd + Shift + R` |

## Uninstall

- Drag **TubeLover** from Applications to the Trash.
- Monterey users who want to remove BlackHole: use the official uninstaller from <https://existential.audio/blackhole/> and delete the Multi-Output Device in Audio MIDI Setup.

## Security notes

- TubeLover uses Apple's built-in WebKit engine (the same one Safari uses), so it is as secure as Safari on your version of macOS. Keep macOS updated where possible.
- Firewalls such as Little Snitch, or antivirus software, may warn that the app has "no code signature". This is expected: the app is built locally on your Mac and is not signed with a paid Apple Developer certificate.

## Legal / fair use

Recording videos may be restricted by YouTube's Terms of Service and by copyright law in your country. TubeLover is intended for **personal use only**, for content you are allowed to record. You are responsible for how you use it. Do not redistribute recordings of content you don't own.

## Support

This is a free hobby project, provided as-is. Issues and suggestions are welcome, but support is not guaranteed.

## License

[MIT](LICENSE) © 2026 TubeLover contributors
