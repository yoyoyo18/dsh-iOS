# DSHIOS-Plus

An upgraded distribution of [everettjf/dsh-ios](https://github.com/everettjf/dsh-ios)
(DSH — the DeepSeek Harness for iPad/iPhone: a full iSH-ARM64 Linux emulator
running the DeepSeek agent harness inside an iOS app).

DSHIOS-Plus does not copy the upstream tree. Instead it is an **upgrade layer**:
a small set of new sources plus a GitHub Actions workflow that, at build time,
clones upstream, adds the overlay files on top, patches the few integration
points, builds everything, and ships an installable (unsigned) IPA.

## What Plus adds

| Area | Upgrade | Files |
| --- | --- | --- |
| App tools | 8 new agent capabilities: speak text aloud, play haptics, read the device clock, download files, fetch URLs, compose email drafts, read/write the clipboard, open http(s)/mailto links | `overlay/app/DSH{TTS,Haptic,Time,Download,URLFetch,Mail,Clipboard,OpenURL}Capability.{h,m}` |
| Guest tools | A second host-bridge plugin exposing those capabilities as dsh tools (`tts_speak`, `haptic`, `device_time`, `download_file`, `url_fetch`, `mail_compose`, `clipboard`, `open_url`) plus `editor_setup`, which installs micro/vim/nano in the guest and answers honestly why desktop VS Code itself cannot run there (iSH is 32-bit x86; code-server is 64-bit only) | `overlay/guest/usr/local/lib/dsh-plugins/dsh-host-bridge-plus/` |
| Guest profiles | An `agentic` profile (long autonomous runs without per-command approval) and two agent personas — `grokbot` (witty, bold, lead-with-the-answer) and `dots-gpt` (structured, methodical, shows its verification) — via the harness's own `persona` plugin | `overlay/guest/usr/local/share/dsh/{agentic,grokbot,dots-gpt}.patch.yml` |
| Profile switch | A patched `dsh-serve` reads `/root/.dsh/active-profile`, so `echo grokbot > /root/.dsh/active-profile` in the guest switches persona on the next harness start | patch in `scripts/patch-tree.py` |
| Guest image | Optional coding toolchain: `python3`, `make`, `g++`, `nodejs-dev` are kept in the final image (`DSH_KEEP_TOOLCHAIN=1`) instead of being stripped | patch in `scripts/patch-tree.py` |
| CI | A one-click unsigned-IPA build that also publishes the IPA to **GitHub Releases** (artifacts + `v0.1.0-run.N` releases), and a second job that boots an **Xcode iOS Simulator**, installs and launches the app, and uploads a screenshot | `.github/workflows/ipa.yml` |

Every new capability follows upstream's own contract: registered in
`DSHCapabilityRegistry` (visible and switchable in the app's settings), gated by
the app — never the guest — and routed through the loopback host bridge with a
bearer token. Email composing additionally asks the user before every call, and
the user always presses Send themselves. Clipboard and open-URL are gated
enabled-only (no user data at rest, no permission dialogs); open-URL refuses
every scheme except `http`, `https` and `mailto` by design.

See [docs/UPGRADES.md](docs/UPGRADES.md) for the tool-by-tool reference and
[docs/BUILD.md](docs/BUILD.md) for how the IPA is produced, how CI ships it to
Releases, how the simulator smoke test works, and how to sign it.

## How the build works

```
DSHIOS-Plus repo                       built in CI
┌───────────────────────────┐          ┌───────────────────────────────────────┐
│ overlay/app/*.h,*.m       │ ───────► │ clone everettjf/dsh-ios               │
│ overlay/guest/**          │          │ + copy overlay into app/ and rootfs/  │
│ scripts/assemble.sh       │ ───────► │ + patch DSHBootCoordinator.m,         │
│ scripts/patch-tree.py     │          │   build-rootfs.sh, AppDSH.xcconfig,   │
│ .github/workflows/ipa.yml │ ───────► │   home.patch.yml, dsh-serve           │
└───────────────────────────┘          │ → make emulator rootfs project        │
                                       │ → xcodebuild archive (unsigned)       │
                                       │ → DSHIOS-Plus-unsigned.ipa            │
                                       │ → artifact + GitHub Release (tag      │
                                       │   v0.1.0-run.N)                       │
                                       └───────────────────────────────────────┘
```

Because upstream generates its Xcode project from a glob of `app/*.{m,swift}`
(`scripts/gen-xcode-project.rb`), the new capability sources are compiled by
simply being present — no project file surgery.

## Getting the IPA

Every successful run of the `Build unsigned IPA` workflow publishes in two
places:

1. **GitHub Releases** — tag `v0.1.0-run.N` on the repository's Releases page,
   with the IPA attached and release notes. This is the durable download
   (GitHub Packages cannot host IPAs; Releases is the iOS-shaped equivalent).
2. **Workflow artifacts** — `DSHIOS-Plus-unsigned-ipa` on the run's summary
   page (90-day retention).

The uploaded IPA is **unsigned**. Options, in rough order of effort:

1. **Sideloadly / AltStore / SideStore** with any Apple ID (7-day
   re-signing on a free account; a paid developer account removes that limit).
2. **Xcode**: drop the `.app` (or unpacked Payload) into Devices, or archive
   from source with your team id: `make -C dsh archive TEAM=XXXXXXXXXX`.
3. **Your own CI signer** (fastlane sigh / codesign with a distribution cert).

On-device, iOS 16+ requires **Developer Mode** (Settings → Privacy & Security →
Developer Mode) for any sideloaded build.

## Local build

```sh
./scripts/assemble.sh ./dsh          # upstream + overlay, patched
cd dsh
make emulator                        # iSH-ARM64 CLI (needs ld.lld, meson, ninja)
make rootfs                          # Alpine + Node + dsh guest image
make project                         # regenerate DSH.xcodeproj
make app TEAM=YOUR_TEAM_ID           # signed device build
```

`DSH_KEEP_TOOLCHAIN=1 make rootfs` keeps the coding toolchain in the guest
image (the CI default).

To try the app in **Xcode's iOS Simulator** without a device (what the CI
`simulator-smoke` job does):

```sh
./scripts/assemble.sh ./dsh && cd dsh
DSH_KEEP_TOOLCHAIN=1 make emulator rootfs project
xcodebuild -scheme DSH -configuration Release -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/sim-dd build CODE_SIGNING_ALLOWED=NO
SIM="$(scripts/pick-simulator.sh)"            # upstream's own picker
xcrun simctl boot "$SIM" && xcrun simctl install "$SIM" build/sim-dd/Build/Products/Release-iphonesimulator/DSH.app
xcrun simctl launch "$SIM" com.xnuapp.dsh
```

## Personas: grokbot and dots-gpt

The guest ships three harness profiles beyond upstream's `web`:

- `agentic` — no per-command approval, for supervised autonomous runs;
- `grokbot` — witty, bold, lead-with-the-answer engineer persona;
- `dots-gpt` — structured, methodical persona that labels assumptions and
  verifies each step.

Personas are implemented with the harness's own `@deepseek-ai/dsh-persona`
plugin (`prefix`/`suffix` system-prompt sections), not a hacked prompt. Switch
from the guest shell, then restart the harness session:

```sh
echo grokbot > /root/.dsh/active-profile     # or dots-gpt / agentic
: > /root/.dsh/active-profile                # empty file = upstream default
```

## License and credit

All credit for DSH, iSH-ARM64 and the harness integration goes to
[everettjf](https://github.com/everettjf) and the iSH contributors; upstream is
MIT-licensed. The overlay in this repository is likewise MIT, and exists only
because GitHub App permissions did not allow forking upstream directly.
