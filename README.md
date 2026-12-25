<div align="center">

<img src="docs/images/icon.png" width="128" alt="Drive Player icon">

# Drive Player

**Browse your whole Google Drive on a Mac and play its videos without downloading them first.**

Native Swift app · Built on [rclone](https://rclone.org) and the [VLC](https://www.videolan.org/vlc/) engine · Read-only

![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black) ![Apple silicon](https://img.shields.io/badge/Apple%20silicon-only-black) ![Swift](https://img.shields.io/badge/Swift-SwiftUI%20%2B%20AppKit-orange)

[Features](#features) · [How it works](#how-it-works) · **[Download](https://github.com/solobench/drive-player/releases/latest)** · [Set it up](#set-it-up) · [Shortcuts](#keyboard-shortcuts) · [Privacy](#privacy) · [Problems](#if-something-goes-wrong)

<img src="docs/images/home.jpg" width="820" alt="The Home page, with a large picture to resume and a Continue Watching row">

</div>

You remember that the video is somewhere in your Drive, but not what it was called. Search doesn't help with that. Drive Player shows your folders the way Finder does, with pictures of what is inside, so you can look around until you see it. Then press play.

<table>
  <tr>
    <td><img src="docs/images/drive.jpg" alt="My Drive, with folders showing pictures of their contents"></td>
    <td><img src="docs/images/films.jpg" alt="A folder of films shown as pictures"></td>
  </tr>
  <tr>
    <td><img src="docs/images/season.jpg" alt="One season of a series"></td>
    <td><img src="docs/images/photos.jpg" alt="A wall of photos"></td>
  </tr>
</table>

<sub>The screenshots show a made-up library with artwork drawn for this page.</sub>

## Features

**Find things by looking**
- Your real folder tree, with covers made from the videos inside
- Slide the pointer across a video to look through up to 15 scenes from it
- Picture or list view, sorting, filters and search
- Photos on a wall with a full-window viewer; documents open in their usual Mac app

**Watch properly**
- Plays MP4, MKV, MOV, AVI, WebM and other common formats through VLC's engine
- Picks up where you stopped, and can play the next video in the folder
- Point at the timeline to see the scene before you jump
- Subtitles, audio tracks, playback speed, keep on top and the Mac's media keys
- *Keep on This Mac* saves a video for when you have no internet

**Your library, your way**
- Favourites, watched marks and Continue Watching survive a file being renamed or moved
- Hide videos, hide all pictures, or cover the window when you switch to another app

## How it works

Drive Player does not talk to Google by itself. **[rclone](https://rclone.org), an open-source tool, does the sign-in and the connection to Google Drive.** Drive Player uses rclone as it comes, without modifying it, and adds the app and a faster playback layer on top.

```mermaid
flowchart LR
    G[(Google Drive)] -- read-only --> R[rclone<br>on your Mac]
    R -- "127.0.0.1, private address" --> B[Drive Player<br>reads ahead, keeps in memory]
    B --> V[VLC engine] --> S[Your screen]
    B --> P[Pictures and previews]
```

| What rclone does | What Drive Player adds |
|---|---|
| Signs in to Google and keeps you signed in, started from the app's welcome page | A Mac app for browsing and watching |
| Lists your files | Keeps the list on your Mac, so the library is there when the app opens |
| Serves files over a local web address | Reads ahead, keeps a video's start and end in memory, and carries on after a dropped connection |
| Reads any part of a file | Reads the video's own index, so it can start fetching a scene when you point at it |
| Has no previews | Fetches only the few parts of a file needed for preview pictures, through a second light connection |
| Finds files by name | Opens the right one when two files or folders share the same name |

## Set it up

**You need** a Mac with Apple silicon and the free [VLC](https://www.videolan.org/vlc/) app, version 3. rclone is already inside Drive Player, and you don't need the Terminal.

1. **Install it.** [Download Drive Player](https://github.com/solobench/drive-player/releases/latest), open the file and drag Drive Player to Applications. The ready-made download needs macOS 27. On macOS 26, [build it yourself](#for-developers).
2. **Open it.** The welcome page shows what is left to do.
3. **Sign in with Google.** You do this on Google's own page. Drive Player never sees your password.

The first look through a large Drive can take a few minutes. After that, your library opens straight away.

<details>
<summary><b>macOS says it can't check the app</b></summary>

This appears when a copy isn't signed with a paid Apple developer account. If you trust where you got it, open **System Settings → Privacy & Security**, find Drive Player and click **Open Anyway**. [Apple explains it here](https://support.apple.com/en-us/102445).

</details>

<details>
<summary><b>The welcome page asks for a Google key</b></summary>

Copies without a built-in key need one of your own. It is free, and you make it once.

1. In the [Google Cloud console](https://console.cloud.google.com/), make a project and turn on the **Google Drive API**.
2. Set up the consent screen. Choose **External**, then publish it. While it is in *Testing*, your sign-in expires after about a week.
3. Make an **OAuth client ID** of the type **Desktop app** and download its JSON file.
4. In Drive Player, press **Choose Key File…** and pick that file.

rclone has [a longer guide](https://rclone.org/drive/#making-your-own-client-id). Google may warn that the app is unverified. That app is the key you just made. Never share the key file.

</details>

## Keyboard shortcuts

| Browsing | | Playing | |
|---|---|---|---|
| Arrow keys, Return | Move, play | Space | Play or pause |
| ⌘ F | Search | ← → | 10 seconds back or forward |
| ⌘ ↑ | Enclosing folder | ⇧ ← ⇧ → | 1 minute back or forward |
| ⌘ [ ⌘ ] | Back, forward | ↑ ↓, M | Volume, mute |
| ⌘ 1 ⌘ 2 | Pictures, list | F | Full screen |
| ⌘ I | Details | N P | Next, previous in the folder |
| ⌘ L | Favourite | [ ] | Slower, faster |
| ⇧ ⌘ U | Watched or not | S | Subtitles |
| ⇧ ⌘ H | Hide pictures | Z | Fill the window |
| ⌘ D | Surprise me | T | Keep on top |
| ⌘ R | Check for new files | ⌘ W | Close |

## Privacy

- **Read-only.** With the `drive.readonly` scope, the app cannot upload, rename or delete anything in your Drive.
- **No account and no tracking.** The app has no analytics and no server of its own. Your files travel from Google to your Mac.
- **Kept on your Mac.** The file list, pictures, watch history and kept videos are in `~/Library/Application Support/DrivePlayer`. Your Google sign-in is in the same place, in `google.conf`, and only your user account can read it.
- **Not open to your network.** The local server accepts connections only from your Mac, and only at its private address.

Never share `google.conf`, `server.txt` or your Google key file.

## If something goes wrong

| What you see | What to do |
|---|---|
| Asked to sign in every week | Your Google project is still in Testing. [Publish it](https://rclone.org/drive/#making-your-own-client-id), then sign in again. |
| "VLC is needed to play videos" | Install VLC 3 in Applications and open Drive Player again. |
| "The Google Drive API is switched off" | Turn it on for your project in the Google Cloud console and wait a minute. |
| The wrong Google account | Choose *Sign In Again…* in Settings. |
| Videos won't start, but the list is fine | Quit Drive Player and open it again. |
| A video plays badly | Turn on *Open videos in the VLC app* in Settings to compare. |

**To remove everything**, quit the app. Then move it and `~/Library/Application Support/DrivePlayer` to the Trash. Nothing in your Drive changes. You can also remove its access in your [Google Account](https://myaccount.google.com/connections).

## Good to know

- This is a personal project at an early version. It has been used on one Mac with one large Drive.
- It shows My Drive. Files that are only in *Shared with me* don't appear.
- Speed depends on your connection and on how the video was made.
- VLC 4 is not supported yet.

## For developers

The app is plain Swift with no package dependencies. You need Xcode with the macOS 26 SDK or later.

```bash
./build.sh
```

This makes the app in `build`. It uses the rclone on your Mac (`brew install rclone ffmpeg`).

```bash
./package.sh
```

This also puts rclone inside the app and makes the disk image. Set `GOOGLE_KEY` to the path of a Desktop app key to build it in, and `SIGN_AS` to sign with a Developer ID.

| Where | What |
|---|---|
| `Setup.swift` | The welcome page, the sign-in and the local server |
| `Model.swift`, `Catalog.swift`, `Library.swift` | The library and its folders |
| `Source.swift`, `Where.swift` | Reading ahead, and finding a moment inside a file |
| `Fast.swift`, `MKV.swift`, `Preview.swift`, `Story.swift` | Preview pictures from MP4 and MKV indexes |
| `Engine.swift`, `Player.swift`, `Timeline.swift` | The VLC engine and the player |
| `Exact.swift` | Files and folders that share a name |
| `Tests` | Small stand-alone check programs. Some of them read from your own Drive. |

Found a bug? Open an issue with your macOS, VLC and rclone versions. Please leave out file names, tokens and settings files.

## Credits

Drive Player depends on the work of [rclone](https://rclone.org), [VideoLAN's VLC](https://www.videolan.org/vlc/) and [FFmpeg](https://ffmpeg.org). The download includes an unmodified copy of rclone under its [MIT licence](licenses/rclone.txt). VLC and FFmpeg are installed separately and have their own licences. FFmpeg is optional: it makes pictures for videos that the fast method can't read.

This is an independent project. It is not connected to or endorsed by Google, rclone, VideoLAN or FFmpeg. Google Drive is a trademark of Google LLC.
