# DSHIOS-Plus upgrades — tool reference

The app exposes capabilities as HTTP routes on the loopback host bridge; the
guest plugin `dsh-host-bridge-plus` turns each route into a tool the agent can
call. All eight new bridge tools follow the same trust model as upstream: the
user switches every capability on or off in DSH's settings, and the app —
running the gate, not the agent — refuses calls when a capability is off or
needs a confirmation that has not been given. A ninth tool, `editor_setup`,
runs entirely in the guest and registers even where the bridge does not.

Note on scope: upstream's own `dsh-host-bridge` plugin already provides
`device_info`, `device_power`, `share`, `notify`, calendar/reminders/contacts/
health/location queries and file/photo import/export. Plus deliberately does
not duplicate any of those — everything below is additive.

## tts_speak — `POST /v1/tts` (`tts.speak`)

Reads text out loud through `AVSpeechSynthesizer`. Enabled-only gate (no
permission dialog, no user data), on by default.

| Parameter | Meaning |
| --- | --- |
| `text` | Required, ≤ 4000 characters, plain prose (no markdown). |
| `language` | Optional BCP-47 code (`en-US`, `zh-CN`); validated, unknown voices are refused with 400. |
| `rate` | 0.1–1.0, default 0.5. |
| `interrupt` | Replace speech already in progress; without it a second call while speaking fails with 409 `busy`. |

Answers `{ spoken, completed, language }` and a `note` when the speech was
interrupted or cut off (app backgrounded, replaced). A waiting call gives up
after two minutes so a turn can never hang on audio nobody hears.

## haptic — `POST /v1/haptic` (`haptic.play`)

Plays a haptic through UIKit's feedback generators. Enabled-only gate, on by
default.

| Parameter | Meaning |
| --- | --- |
| `style` | `impact` (tap, `intensity` 0.1–1.0), `notification` (`type`: success/warning/error), `selection` (light tick). |

Answers `{ played: true, style }`. Meant for attention signals — a finished
long task, a needed input — not decoration.

## device_time — `GET /v1/time` (`time.read`)

The device clock in the user's time zone: `iso` (ISO 8601 with UTC offset),
`epochSeconds`, `timeZone` (IANA), `utcOffsetSeconds`, `localTime` /
`localDate` as the user would say them, `calendarIdentifier`,
`firstWeekday`, `uptimeSeconds`. Enabled-only gate, on by default. An agent
that plans, schedules or deadlines needs "now" in the user's terms, not the
guest's.

## download_file — `POST /v1/download` (`download.fetch`)

Fetches a file with `URLSession` (the app's own TLS stack) and answers with
`{ name, bytes, base64, contentType }`. Enabled-only gate, on by default.

- `url` must be absolute http/https (400 otherwise).
- 8 MB cap → 413 above it; 5-minute resource timeout → 504.
- Name resolution: caller-supplied `name`, then URL's last path segment, then
  the `Content-Disposition` filename, then `download.bin` — all sanitized to
  one safe path component.
- Non-2xx server answers are reported as 502 `http_status` with advice to use
  `url_fetch` instead.

The agent writes `Buffer.from(base64, 'base64')` into its workspace itself.

## url_fetch — `GET /v1/url/fetch` (`web.fetch`)

Fetches any URL and returns the raw HTTP exchange: `{ status, finalURL,
contentType, bytes, base64 }`. Enabled-only gate, on by default. 4 MB cap →
413; 2-minute resource timeout → 504. Where `download_file` is for files, this
is for pages and APIs — the agent sees the status code and headers and decides
what the body means.

## mail_compose — `POST /v1/mail` (`mail.compose`)

Opens Mail with a draft: `to` (address or list, ≤ 10, each validated),
`subject` (≤ 500), `body` (≤ 50000, `isHTML` opt-in). **Per-call gate** — the
user confirms with the display-sanitized subject and body preview before Mail
opens, exactly like upstream's share sheet. `MFMailComposeViewController
canSendMail` is checked first (409 with guidance when no account exists).

The route returns `{ presented: true, note }` as soon as the draft is open; the
draft stays open as long as the user needs, and **nothing about the outcome is
reported back** — whether they sent, edited or discarded it is theirs to tell.

## clipboard — `POST /v1/clipboard` (`clipboard.access`)

Reads or writes the general pasteboard. Enabled-only gate, on by default.

| Parameter | Meaning |
| --- | --- |
| `action` | `read` or `write`. Required. |
| `text` | For `write`: the text to place, ≤ 1 MB (413 above). |

A read answers `{ hasText, text }` — or `{ hasText: false, note }` when the
clipboard holds no text or iOS withheld the read behind its system paste
confirmation. A write answers `{ written: true, characters }`. One megabyte is
the deliberate ceiling: bigger payloads belong in the file import/export
tools, not in a string buffer.

## open_url — `POST /v1/open` (`open.url`)

Hands a link to iOS: Safari for pages, Mail for `mailto:`. Enabled-only gate,
on by default, no per-call confirmation — the result is instantly visible and
fully reversible by the user.

The scheme allow-list is the whole security story: only `http`, `https` and
`mailto` pass (`400` otherwise, and any URL over 2048 characters is refused).
App schemes, `settings://`, `shortcuts://` and friends stay out of the agent's
reach. Answers `{ opened: true, url }` after iOS' own completion handler
confirms, or `409` when iOS refused (no handler, app backgrounded) or did not
answer within ten seconds.

## editor_setup — runs in the guest, no bridge

Installs terminal editors into the guest image with `apk add`: `auto` (the
default) installs micro, vim and nano; named installs do just that one. It is
registered even when the host bridge is absent (CLI emulator, tests), because
it never touches the app.

Asking for `code-server` gets an honest verdict instead of a doomed install:
VS Code's server ships 64-bit binaries only, and the guest is iSH's emulated
32-bit x86 (`uname -m` is checked first), so desktop VS Code cannot run inside
DSH — the answer says so and points to `file_export` / `file_import` for
moving work to desktop VS Code. On a hypothetical 64-bit guest it attempts the
`apk add` for real and reports what happened.

## The personas: grokbot and dots-gpt

Two agent personas ship as harness profiles, implemented with the harness's
own `@deepseek-ai/dsh-persona` plugin — its `prefix` and `suffix` config
become the `deployment:persona-prefix` / `-suffix` system-prompt sections, so
this is the intended extension seam, not a prompt hack:

```yaml
- insert:
    - id: persona
      name: '@deepseek-ai/dsh-persona'
      config:
        prefix: |
          You are GrokBot ...
```

- `grokbot` — witty, bold, concise; leads with the answer, keeps punchlines
  short, states uncertainty plainly, and never claims an action succeeded
  unless its result says so.
- `dots-gpt` — calm and structured; restates the goal, numbers steps, labels
  assumptions, shows real errors, and closes with "what was done" / "what is
  still open". Never deletes without confirmation, never sends anything itself.

Both keep upstream's sandbox reality and default to the `guest-ask` approval
preset — a persona changes the voice, not the permission model. `agentic`
remains available as a preset inside them.

Each persona is installed to `/root/.dsh/profiles/<name>/cordis.patch.yml` by
the patched `scripts/build-rootfs.sh` (the same dump-config pre-create the web
profile gets), and the patched `dsh-serve` reads `/root/.dsh/active-profile`,
so switching is a one-liner in the guest:

```sh
echo grokbot > /root/.dsh/active-profile     # next harness start uses GrokBot
: > /root/.dsh/active-profile                # empty file = upstream default
```

The value is validated against `[A-Za-z0-9_-]*` before it reaches the command
line, so the file can only select a profile, never inject arguments.

## The agentic profile

`rootfs/overlay/usr/local/share/dsh/agentic.patch.yml` is installed to
`/root/.dsh/profiles/agentic/cordis.patch.yml` during the rootfs build. It
keeps upstream's sandbox reality (the guest already runs inside the iOS app
sandbox; dsh's own sandbox cannot work without Landlock/bubblewrap) but
defaults the approval preset to never-ask, for long supervised autonomous runs.
`guest-ask` and `danger-full-access` remain available, so switching profiles is
a per-session choice, not a rebuild.

## The coding toolchain option

Upstream's `scripts/build-rootfs.sh` installs `python3`, `make`, `g++` and
`nodejs-dev` only to rebuild `node-pty`, then strips them again at the end of
the build. DSHIOS-Plus patches that final strip behind `DSH_KEEP_TOOLCHAIN=1`
(the CI default), so the guest image can compile C/C++ and run Python — an
actual coding environment, at the cost of a noticeably larger IPA. Build with
the variable unset or `0` to get upstream's slim image.

## Integration points in upstream files

Only five upstream files are touched, all idempotently (`scripts/patch-tree.py`):

1. `app/DSHBootCoordinator.m` — eight `#import` lines and eight
   `[DSH…Capability installOn:bridge]` calls.
2. `scripts/build-rootfs.sh` — the toolchain-keep switch and the three profile
   installs (mirroring how the web profile is pre-created).
3. `app/AppDSH.xcconfig` — `-framework AVFoundation -framework MessageUI`.
4. `rootfs/overlay/usr/local/share/dsh/home.patch.yml` — one `insert:` block
   so the harness loads `dsh-host-bridge-plus` in every profile.
5. `rootfs/overlay/usr/local/bin/dsh-serve` — the `active-profile` switch
   described above; with no file present, behavior is byte-identical to
   upstream.
