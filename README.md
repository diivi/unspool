# Unspool

A quiet journal for the Mac. Free and source-available. You open it, write, and close it. Notes are plain Markdown files in a folder you choose, so they're yours, readable in any editor, and easy to sync or back up.

Unspool is native AppKit, light on memory (about 30 MB while you write), and keeps the page free of clutter.

## What it does

- **Writing:** a full-window page with a size, font and autocorrect bar underneath, a 15-minute timer, and light and dark themes. Markdown syntax hides except on the line you're editing. The format bar (headings, bold, lists, quotes, links) appears when you select text.
- **Journal:** notes grouped by day, a streak and words-today count, and a GitHub-style writing chart. Search covers names and full text (⌘K).
- **Connections:** `[[wiki links]]` with backlinks, `@people` with their own notes, nested `#tags`, and a Related list under each note.
- **Memories (⇧⌘M):**
  - Photos, with the places they were taken.
  - Today's calendar events.
  - What's playing (⇧⌘P): Spotify, Music, Podcasts, or a video in your browser, saved as a card with its artwork.
- **Rich cards:** paste a link alone on a line and it becomes a preview card. Song, video, link, place, photo and file cards can sit inline, centered or full width, and you can resize them.
- **Desktop widgets:** a daily prompt with Write and Shuffle buttons, a writing heatmap, and an all-in-one with your streak.
- **Moods:** `#mood/...` tags, which the iPhone app can also save to Apple Health.
- **Goals:** "Gym 3 a week", "Read 24 this year", "Weight 70 kg", ticked or logged in the day's note.
- **Reminders (optional, off by default):** a daily "Write today?" at a time you pick, skipped on days you've written, and goal nudges only on days a goal needs. Each kind, its time and each goal can be turned on or off in Settings (⌘,).
- **Welcome and tour:** the first launch says hi, explains that notes stay yours, picks the folder and asks for reminders and Memories' permissions. Then you just write, or take a hands-on tour that ticks itself off as you try each thing. Help › Take the Tour brings it back from any chapter, and at the end it can bin whatever you made in it.
- **Settings (⌘,):** notes folder, Touch ID lock, font and size, typing and Markdown options, light/dark theme and the #tag color.

## Install

Download the latest `Unspool.dmg` from [Releases](../../releases), open it, and drag Unspool to Applications.

Requires macOS 15 or later on Apple silicon.

## Build from source

You need Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
make install     # build and copy to /Applications
make run         # build and launch from build.noindex/
make test        # unit tests
```

Signing is automatic:
- The Makefile uses the first **Apple Development** certificate in your keychain. To create one, sign in under Xcode → Settings → Accounts; a free Apple ID works.
- It reads your team ID from that certificate, which gives the app and its widgets a shared app group.
- Without a certificate, Unspool is signed ad hoc and the desktop widgets are left out.

To build under a different name or bundle ID: `make install APP_NAME=Journal BUNDLE_ID=com.example.journal`. If you publish your own build, use your own bundle ID rather than `in.divyansh.unspool`.

### iPhone and iPad

The iOS app is in `ios/`. Before building with `make ios`, change `DEVELOPMENT_TEAM` and the `in.divyansh` bundle prefix in `ios/project.yml` to your own. iCloud sync needs a paid Apple Developer account.

## Permissions

Unspool asks for each permission only when you use the feature that needs it:

| Permission | Used for |
|---|---|
| Photos | Adding photos and their places from Memories |
| Calendars | Showing today's events in Memories |
| Location | "Where I Am" |
| Notifications | Reminders, only once you turn one on |
| Automation (browsers, Spotify) | Finding which tab or exact track is playing, so the card links to it |

## Privacy

Everything stays on your Mac, in your folder. Unspool has no account, no analytics and no server. It uses the network only to fetch link previews and album covers, which are cached in `~/Library/Caches`, never in your journal.

## Notes

- **What's Playing:** since macOS 15.4, only Apple's own apps can ask macOS what's playing. Unspool gets around this by asking through `/usr/bin/perl` (see `NowPlaying/`). That's best-effort: a future macOS update could stop it, and then Unspool just says "Nothing is playing".
- **Shortcuts:** Unspool has a `unspool://` URL scheme (`unspool://new`, `unspool://new?prompt=...`), so you can bind a global hotkey in Raycast or Shortcuts.

## License

[PolyForm Noncommercial 1.0.0](LICENSE). You're free to use, study, change and share Unspool for any noncommercial purpose. Selling it, or using it in a commercial product, isn't allowed.
