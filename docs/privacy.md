# Privacy model

- **Nothing is sensed or sent before Allow** on the Setup window's consent page, and
  withdrawing in Settings > Privacy stops both at once (see Consent below).
- Sensing stays on this Mac: the journal, thumbnails, and settings never leave
  it. The only network peers are the host of the model provider chosen in
  Settings > Models: `api.anthropic.com` for Anthropic (the default),
  `api.openai.com` for OpenAI, or `opencode.ai` for OpenCode, whose Zen gateway passes
  each call to Anthropic or OpenAI, whichever makes the model chosen there; and
  `api.typesafe.ai`, where TypeSafe's Jev answers triage whichever provider is
  chosen. One provider is reached at a time, beside TypeSafe, only by the
  mentor loop, only when a key for it is saved, and only while the loop is
  enabled or when the user asks for a Test Connection. Calls to OpenAI ask it not to store the replies
  (`store: false`). No other part of the app has network code.
- **Audio and transcripts stay on this Mac.** The microphone is open only
  while the talk-back key is held, and only the system's on-device recognizer
  ever hears it; audio is never stored. The one exception is deliberate: a transcript you spoke while holding
  the key (or typed into the debug panel's Talk back field), when it is not
  one of the toast's answers, is sent to the mentor tier as your follow-up
  question, together with the suggestion it is about,
  the earlier questions and answers on that suggestion, and the recognized
  text of the screen the suggestion was made from; it is journaled as a
  talk-back event too, so for up to ten minutes it is among the recent events
  that triage, mentor and understanding calls are sent. Transcripts are
  journaled locally with the answers so the Suggestions window can show the
  exchange.
- **What leaves the machine.** Triage, which goes to TypeSafe, receives text
  only: the frontmost app and window title, the accessibility summary (focused
  element role and an excerpt of its text), the OCR text of the latest kept
  observation (cut at 6000 characters), and a compact summary of recent
  journal events. The mentor tier receives the rolling window of recent
  observations' text (app, window, accessibility summary, and OCR text of
  each, reaching back to the window duration in Settings and taking every
  screen journaled since the standing record's last write read the journal,
  bounded by the token budget with the oldest left out and said so when the
  record does not already cover them) and, by
  default, the latest kept thumbnail as a JPEG image. "Send the latest
  screenshot" in Settings > Models turns the image off, in
  which case the mentor tier receives text only. While mentorship contexts
  are enforced, the mentor tier also receives the name and description of the
  declared context the moment was placed in. The understanding refresh tier
  receives the current record, every screen journaled since its last write
  read the journal (the oldest left out, and said so, when they exceed the
  window's token budget), the event summary, and the app, title, and category
  of recent suggestions with the user's answers; never an image. The triage,
  mentor, and refresh tiers also receive the standing understanding itself, which is the model's own prose about the
  work, never raw screen text. Nothing else is sent: no file names, no
  keystrokes, no earlier thumbnails, no key.
- **The understanding is model-written prose about the work**, kept in the
  journal on this Mac like everything else, readable in full in the debug
  panel, bounded by its token budget, expiring with the idle gap and at a new
  day, and removable at any time with Reset Understanding or Delete Everything.
  The menu bar menu shows its strongest goal, clipped, alongside the debug
  panel and Settings > Models, whenever Owlside is on and has a key.
  Both prompts that write it, the mentor prompt and the refresh prompt, tell
  the model to leave out anything private, financial, medical, or personal,
  and anything about other people on screen.
- Each provider's API key, and the TypeSafe key, lives in the login keychain,
  in an item of its own under Owlside's service (`AppPaths.keychainService`),
  is passed per request only to its own host (the TypeSafe key as a bearer
  token, never in the request body),
  and is never written to the journal, the logs, or the debug panel, which
  show at most its last four characters. Owlside never reads, writes, or looks
  for anything in another tool's setup, such as Claude Code's, Codex's, or
  OpenCode's settings and credentials.
- Without a saved TypeSafe key, Owlside neither takes a first look nor
  refreshes its understanding, so nothing about the screen goes to TypeSafe or
  to the provider; only a question about a suggestion already made still goes
  out.
- With **Use Owlside only inside these contexts** on, the declared context names and
  descriptions are the options of triage's context question, so they go to
  TypeSafe with every triage call. When triage places a moment inside one of
  them, the mentor call carries that one context's name and description so the
  suggestion stays useful for that work. A moment placed outside never reaches
  the mentor tier, so no context information is sent for it; the placement
  itself is decided here from the model's answer, not there.
- **Excluded apps** (Settings > Privacy) default to Keychain Access, Passwords,
  Automic Vault, and common password managers, each under the bundle identifier
  of every Mac app it ships, from its maker and from the App Store. While one is
  frontmost Owlside captures no frame, reads no window title or element, runs no
  OCR, and journals only which app it was. No window an excluded app owns is in
  any screenshot, in front or not, so none of that window's picture or text is
  recognized, saved, or sent; the app's name can be sent in the summary of
  recent events. An app is matched by its bundle identifier, and an exclusion
  holds from the next screenshot begun. An app added to the defaults is added
  once to a list an earlier build saved, after its own entries, and nothing the
  person added or removed there changes.
- Secure text fields are never read, even in non-excluded apps, so their
  contents never reach any tier.
- Model calls are journaled as counts (tokens, cost, latency, outcome) with the
  model's one-line reason, or the first line of a follow-up answer, never with
  the prompt or the screen text that was sent.
- **Recordings** are the one exception, and only when the app is launched with
  `--record`: each call's whole request, screen text and screenshot included,
  and its answer are written to a file on this Mac
  (`~/Library/Application Support/owlside/recordings` unless another directory is
  given, mode 0700, files 0600). The key the call went with is never written,
  and any Anthropic key visible in the screen text is redacted, though not
  inside the screenshot. Deleting that directory deletes them; Delete Everything does not. A
  replay (`--replay`) sends nothing anywhere, keeps its own journal and
  settings, and starts from the live settings (or a `--settings` file it never
  writes), so excluded apps stay excluded while replaying.
- **Committed fixtures** carry only staged, synthetic screen content, recorded
  for the purpose, never a maintainer's or any user's real work. Every recording
  is read, text and screenshot, before it is committed.
- **Pause** from the menu or with the global hotkey (⌃⌥⌘P unless changed or
  cleared) stops all sensing at once: as without an Allow, focus tracking
  stops and sensing reads and journals no input, idle, permission, focus,
  window, or frame, retention aside. The frame of a capture in flight is neither kept
  nor sent, even if watching resumes meanwhile, a screen waiting behind a call
  starts no call of its own, and no event journaled during a pause is among
  the recent events a later request carries. Resume reads the focus afresh.
  A call already on the network may finish, but its suggestion is not shown
  while paused, and Test Connection, which carries no screen, still works.
  Idle stops focus tracking and capture as well: no app or window switch or
  title is tracked, journaled, or later sent while idle, and input is read
  only to notice the return, when the focus is read afresh.
  The eyes in the menu bar shut to a line while paused. Idle
  closes them in a curve, asleep, an excluded app makes them look away,
  missing permissions leaves them open and empty, and a held mentor tier
  half-lids them (see [Design conventions](design.md)).
- Thumbnails expire after 6 hours and text after 7 days by default; the journal
  is capped at 500 MB; all three are adjustable, and the journal can be cleared
  at any time: Delete Everything also drops the frame of a capture in flight
  and any screen waiting to be sent, takes down the toast and callout, and
  drops a held suggestion and a waiting question. Nothing sends a deleted
  suggestion afterwards, and a call already on the network leaves only a record
  of what it cost, with nothing of what it said. A replay senses the real screen too, and a finished replay's
  journal is never opened again, so nothing can age it in place: the next
  replay launch removes its whole per-launch directory instead, once that
  directory has gone unwritten for longer than the thumbnail window (see
  [Replays side by side](replay.md#replays-side-by-side)).
- **Delete `~/Library/Application Support/owlside/replay` yourself if you ran a
  replay on a build before this one.** Those builds kept one shared
  `journal.sqlite` there, holding thumbnails and recognized text from your real
  screen, and nothing ages it now: no launch opens it, so retention never runs
  against it, and Owlside will not remove it for you. It cannot: an older build
  from another checkout may have that file open this minute, and a file's
  timestamps cannot tell that apart from one nobody has touched since the Mac
  went to sleep, so deleting it on a guess could pull the database out from
  under a running instance. Quit every Owlside on the Mac and remove the
  directory. Per-launch directories, the ones this build makes, are swept for
  you, because a launch holds a lock on its own and the sweep takes that lock
  before it removes anything.
- The journal directory is created with mode 0700. Owlside makes every one of
  them itself, the live one and each replay's, so there is no path someone
  else chose for a journal to land in.
- **Athina's data becomes Owlside's in place.** The app kept its data in
  `~/Library/Application Support/athina` while it was called Athina. The first
  live launch since renames that folder to `owlside`, in one step that happens
  whole or not at all (`DataFolderMove`). Nothing is copied, so no second copy
  is left for retention and Delete Everything to miss. While Athina still has
  the journal open, or a replay is running in either folder, the launch stops
  and says so, with nothing changed. When both folders already hold data,
  Owlside uses `owlside`, leaves `athina` as it is, and says so in Settings >
  Privacy, since only the person can say which to keep. A replay and a
  snapshot render never move anything.

## Consent

Nothing is sensed and nothing is sent until the person allows it. The consent
page of the Setup window, titled "Athina and Your Privacy", is the first thing
a launch shows while there is no Allow on record: a first launch, an install
from before the window existed, and a launch after Not Now or a withdrawal. It
comes before the permissions page, which Allow moves on to only when a
permission is missing, so no permission is asked about first; a first launch
then walks on through the model and what to expect (`SetupFlow`). It names the
company that
receives what is sent, for the provider chosen in Settings > Models
(`ConsentDisclosure`): Anthropic, under the person's Anthropic API account;
OpenAI, under their OpenAI API account; or OpenCode, run by Anomaly,
which passes each call to Anthropic or OpenAI, and that company keeps it for
30 days under its own data policy. It names TypeSafe beside it, since triage
goes there whichever provider is chosen: what triage sends, that it goes only
to TypeSafe with the TypeSafe key, that TypeSafe handles it under the
person's TypeSafe account and does not train Jev on it, and that no
screenshot is sent there. It lists what leaves the Mac (see above),
says what the journal keeps and for how long from the settings in force, and
shows the menu bar's eyes open, the sign that Owlside is watching, and shut,
the sign that it is not. Allow and Not Now are its only answers;
closing it answers nothing.

Each provider needs its own Allow, since each sends to a different company,
and every Allow covers TypeSafe as well:
choosing one in Settings > Models that has none holds every call and opens
the consent page again, and switching back to one already allowed needs no new
answer. The answer for Anthropic is kept in `settings.json` under `consent`,
where every earlier build reads it, and every other provider's under
`providerConsents` (`Consent`): Allow or Not Now, when, and the version of the
disclosure it answered. An Allow counts
only for `Consent.disclosureVersion` or later, so a change to what is sent
that the person would want to hear about bumps the version and the consent
page asks again. A settings file that cannot be read loads as the defaults,
which hold no answer, so it asks again then too.

Without an Allow the sensing pipeline stays in the `waitingForConsent` mode
(`SensingMode.resolve`, which checks consent before anything else): focus
tracking is not started, and no input, idle, permission, focus, window, or
frame is read or journaled; only retention runs, so what an earlier Allow let
in still ages out. The mentor loop holds every call: `MentorScheduler.callGate`
is asked by every gate and once more on the one path to the network, Test
Connection included. The Gaze shows its shut, paused eyes, the menu reads
"Not watching until you allow it" with Allow Watching… as its command, and
talking back says it is not listening.

Settings > Privacy shows the answer for the provider in force and when it was
given. Withdraw Consent withdraws it for every provider, so no later switch
resumes under an earlier Allow, and stops capturing and calling at once: the pipeline stops tracking focus,
starts no screen capture or text recognition, and neither keeps nor publishes
the frame of a capture in flight; the loop drops a waiting question and any
screen waiting to be sent, and takes down the toast and callout; and a call
already on the network finishes, but its suggestion is never shown, even if
Allow comes again first. Allowing again takes up none of what was dropped. What the journal already
holds stays until it expires or is cleared. Review and Allow… opens the consent
page again. Both the consent page and Settings > Privacy link to the privacy
policy, this document on the repository's main branch
(`Consent.privacyPolicyURL`).

The end-to-end harness seeds an Allow ([e2e](e2e.md) "The warm fixture home"),
so its scenarios start sensing as the owner's own Owlside does.

## Permissions

The [README](../README.md#permissions) lists each permission, what it is used
for, and how Owlside works without it. Owlside explains each on the Setup
window's permissions page, which opens at launch whenever one is missing, once
the person has allowed it (see [Consent](#consent)), and from the menu's
Permissions… at any time. The page explains before it asks: no
system prompt appears when it opens. Each missing permission has one button. For
the sensing pair it is Open System Settings, which registers the app, listed as Athina, in that
permission's System Settings list (macOS may show its own note pointing there)
and opens the matching pane; the page shows live status and re-checks every
second while open and when the app regains focus. The two optional permissions
serve only talking back; the page lists them below the required pair and asks
for them only when you press Request Access (Open System Settings once the
system has asked) or first hold the talk-back shortcut.

Idle detection uses `CGEventSource.secondsSinceLastEventType`, which needs no
permission. While a note that names a next step is up, and only while Owlside
is allowed to watch and is watching (never before Allow, while paused or while
an excluded app is in front), Owlside notices that a key went down, never
which, to take the note down; presses in other apps are
noticed only with the Accessibility access it already has
([mentor-loop.md](mentor-loop.md#talking-back)). Input Monitoring is never
requested.
