<p align="center">
  <img src="Resources/Mark/ReadmeIcon.png" alt="Owlside's app icon" width="128" height="128">
</p>
<h1 align="center">Owlside</h1>
<p align="center">
  <a
    href="https://github.com/getathina/owlside/actions/workflows/ci.yml?query=branch%3Amain"
    ><img
      alt="CI"
      src="https://img.shields.io/github/actions/workflow/status/getathina/owlside/ci.yml?branch=main&label=CI"
  /></a>
  <a href="https://github.com/getathina/owlside/releases/latest"
    ><img
      alt="Latest release"
      src="https://img.shields.io/github/v/release/getathina/owlside"
  /></a>
  <a href="./LICENSE"
    ><img
      alt="License"
      src="https://img.shields.io/github/license/getathina/owlside"
  /></a>
</p>

<h3 align="center">Think owlside the box</h3>

## What it is
Think of [Athena's owl](https://www.stakora.com/en-us/blogs/latest-blogs/wisdom-embodied-the-owl-of-athena-in-myth-and-symbolism?srsltid=AY6E962VxBl2BxmLUSE9ZDyZC41rPnyZQiXIeXSQHo2kxIcLi-iBuDHW). It sat on her shoulder and was legendary for its ability to see further and help guide her strategy. This is that, except the owl sits on your menu bar.

It notices the app in front, its window and the text on screen, and stays quiet until it sees a faster way, a risk you may have missed, or a step that will not get you where you are going. Then a short note appears under the menu bar, says why, and can outline the spot on screen it means.  

There are no privacy or billing surprises. Nothing is watched or sent until you choose Allow, what it sees is kept on your Mac, and model calls use your own API keys, with a customizable spending limit.

Releases are not yet notarized by Apple, so the first open takes one extra step.

## Contents

- [Installation](#installation)
- [Quickstart](#quickstart)
- [Using Owlside](#using-owlside)
- [Configuration](#configuration)
- [Permissions](#permissions)
- [Privacy](#privacy)
- [Models and cost](#models-and-cost)
- [Contributing](#contributing)
- [License](#license)

## Installation

Requires macOS 26 or later, on Apple silicon or Intel, an API key from Anthropic, OpenAI or OpenCode, and one from [TypeSafe](https://typesafe.ai) for the quick look at each new screen.

**Coming from Athina?** Owlside is its new name, and the new app does not replace the old one in Applications: quit Athina and move it to the Trash before installing Owlside. Your data, keys and permissions carry over. If Athina opened at login, add Owlside in System Settings > General > Login Items.

1. Download `Owlside-<version>.dmg` from the [latest release](https://github.com/getathina/owlside/releases/latest). The `.zip` holds the same app; the `.dSYM.zip` is debug symbols, not the app.
2. Open the disk image and drag Owlside onto Applications.
3. Open Owlside. macOS says it cannot check it: choose **Done**.
4. Go to System Settings > Privacy & Security, choose **Open Anyway** next to Owlside, and confirm.

Repeat steps 3 and 4 after each update, and choose **Always Allow** when macOS asks whether Owlside may read its saved keys. Permissions carry over. See [Unsigned releases](./docs/releasing.md#unsigned-releases).

## Quickstart

On first launch the Setup window walks you through four pages:

1. **Owlside and Your Privacy**: read what is sent and to whom, then choose **Allow**.
2. **Permissions**: choose **Open System Settings…** for Screen Recording and Accessibility and turn each on.
3. **Connect a model**: pick a provider, paste its key into **API key** and choose **Save**, then paste your TypeSafe key into **TypeSafe API key** and choose **Save**. **Test Connection** under each key checks it.
4. **All Set**: the eyes in the menu bar open. Owlside is watching.

Go back to work. When Owlside has something worth saying, a note appears under the menu bar.

To try Owlside without a key or any spending, run it from source on recorded answers (needs Xcode 26 or later):

```bash
git clone https://github.com/getathina/owlside.git
cd owlside
make run
```

## Using Owlside

- **Answer a note**: **Tell Me More** shows the full reasoning, **Not Now** quiets that kind of note in this app for an hour, and **Never for This** stops it in this app for good.
- **Missed one**: choose **Show Last Suggestion** in the menu. **Suggestions** lists every past note and your answers.
- **Pause**: choose **Pause Watching** in the menu or press ⌃⌥⌘P. The eyes shut until you resume.
- **Talk back**: record a **Talk-back shortcut** in Settings > General, then hold it, speak, and let go to send.
- **Read the eyes**: open means watching, closed in a curve means you stepped away, shut means paused or not allowed.

## Configuration

Open **Settings…** from the menu bar (⌘,). The settings people change most:

| Setting | Pane | Default | What it does |
| --- | --- | --- | --- |
| Offer suggestions | General | On | Turns notes, and every model call, on or off |
| Talk-back shortcut | General | None | The key you hold to answer or ask by voice |
| Use Owlside only inside these contexts | Owlside | Off | Limits notes to the kinds of work you name |
| Not Now pauses a category for | Owlside | 1 hour | How long Not Now keeps that kind of note quiet |
| Show callouts on screen | Owlside | On | Outlines the spot a note is about |
| Pause shortcut | Privacy | ⌃⌥⌘P | Pauses and resumes watching from any app |
| Excluded apps | Privacy | Keychain Access, Passwords, common password managers | Apps Owlside never captures or reads |
| Keep screenshots for / Keep text and events for | Privacy | 6 hours / 7 days | How long your Mac keeps what Owlside saw |
| Provider | Models | Anthropic | Who answers everything but the quick look: Anthropic, OpenAI or OpenCode |
| Spend at most | Models | $1 an hour | The most model calls may cost per clock hour |
| Send the latest screenshot | Models | On | Whether the strong model also sees the latest screenshot |

Every setting is described in [how Owlside works](./docs/mentor-loop.md) and [the privacy model](./docs/privacy.md).

## Permissions

You grant these in System Settings. Owlside explains each one first and asks for none until you press its button.

| Permission | What it lets Owlside do | Without it |
| --- | --- | --- |
| Screen Recording | Take a screenshot of the display you are working on and read its text on your Mac: after you switch apps or windows, after you stop typing, and every few seconds while you are active. A screenshot is kept only when the screen changed. | Owlside works from window titles and the focused field only |
| Accessibility | Read the front window's title and the text of the field you are working in, find where a callout goes, and notice that a key was pressed, never which one, to take a note down | Owlside works from screenshots only, with no callouts |
| Microphone (optional) | Hear you while you hold the talk-back shortcut, and only then | No talking back |
| Speech Recognition (optional) | Turn what you say into text on your Mac | No talking back |

With neither Screen Recording nor Accessibility, Owlside watches nothing. Noticing when you step away needs no permission, and Input Monitoring is never requested. See [Permissions](./docs/privacy.md#permissions).

## Privacy

- **Nothing before Allow.** Nothing is watched or sent until you choose Allow. Withdraw Consent in Settings > Privacy stops both at once.
- **What leaves your Mac.** The app name, window title, the text of the field you are in, the text on screen, a summary of recent activity, Owlside's own running summary of your work, your answers to its recent notes, the contexts you name if you limit Owlside to them, any question you ask, and by default the latest screenshot. Window titles and screen text often show file names, so those can be sent too.
- **What never leaves.** Keystrokes, password fields, earlier screenshots, your audio, your keys, and the journal itself. Owlside does not read file paths.
- **Who receives it.** Only the provider you chose: Anthropic, OpenAI, or OpenCode, which passes each call on to Anthropic or OpenAI, whichever makes the model you picked. TypeSafe receives the quick look's text, never a screenshot, and does not train Jev on it.
- **Excluded apps.** While one is in front, Owlside captures and reads nothing and notes only the app's name, which can be sent. Its windows are left out of every screenshot, in front or not.
- **Pause and idle.** Pausing, or a minute away, stops all watching: no screenshots and no app or window noted. A call already on its way may finish, but its note is not shown while paused.
- **Your data.** It stays on your Mac, in `~/Library/Application Support/athina`. Choose **Delete Everything…** in Settings > Privacy to erase it at any time.

The full model is in [the privacy model](./docs/privacy.md). Report a security issue as [SECURITY.md](./SECURITY.md) describes.

## Models and cost

Owlside uses your own keys, so calls are billed to your accounts with the provider you chose and with TypeSafe. Jev, a model by TypeSafe, takes a quick look at most every 20 seconds, and only when the screen changed, whichever provider you chose. A strong model from your provider takes a closer look at most every 2 minutes, and only when the quick look finds something worth it.

| Provider | Quick look | Note | Understanding |
| --- | --- | --- | --- |
| Anthropic (default) | Jev 1.14 | Claude Opus 5.5 | Claude Opus 5 |
| OpenAI | Jev 1.14 | GPT-6 Astra | GPT-6 Sol |
| OpenCode | Jev 1.14 | Claude Opus 5 | Claude Opus 5 |

Calls slow down as spending nears the hourly limit and stop at it until the next hour. The limit covers every call, TypeSafe's included, and this hour's spend shows in the menu. Change the note and understanding models and the limit in Settings > Models; see [Providers](./docs/mentor-loop.md#providers) and [Spend control](./docs/mentor-loop.md#spend-control).

## Contributing

Contributions are welcome. Read [CONTRIBUTING.md](./CONTRIBUTING.md) for the development loop, the rules and how a change reaches `main`, and open an [issue](https://github.com/getathina/owlside/issues) for bugs and ideas.

### Develop

Building needs Xcode 26 or later. Run `make doctor` first; it names anything else this Mac is missing.

```bash
make doctor
make run
make check
```

`make` lists every command. No check spends money: tests and `make run` replay recorded answers. Reference docs: [architecture](./docs/architecture.md), [Owlside](./docs/mentor-loop.md), [privacy](./docs/privacy.md), [design](./docs/design.md), [code style](./docs/code-style.md), [testing](./docs/testing.md), [replay](./docs/replay.md), [end-to-end](./docs/e2e.md), [debug panel](./docs/debug-panel.md), [CI](./docs/ci.md) and [releasing](./docs/releasing.md).

## License

Owlside is licensed under the [Apache License 2.0](./LICENSE).
