# Building the DSHIOS-Plus IPA

## What CI does

The `Build unsigned IPA` workflow (`.github/workflows/ipa.yml`) runs on GitHub
`macos-14` (Apple Silicon) runners, on every push to `main` and on demand:

1. **Dependencies** — `brew install lld meson ninja` (ld.lld is required by the
   iSH guest VDSO), `gem install xcodeproj` (project generation), and the
   brew lld bin directory added to `PATH`.
2. **Assemble** — `scripts/assemble.sh $GITHUB_WORKSPACE/dsh` clones
   `everettjf/dsh-ios` (depth 1), copies the overlay's app sources into `app/`,
   the guest plugin and the three profiles into `rootfs/overlay/`, then applies
   `scripts/patch-tree.py` (idempotent, hard-fails if an anchor moved).
3. **Emulator** — `make emulator` builds the iSH-ARM64 CLI with meson/ninja.
4. **Rootfs** — `make rootfs` builds `build/root.tar.gz`: Alpine + Node 22 +
   `@deepseek-ai/dsh`, plus the plus plugin, the `agentic` / `grokbot` /
   `dots-gpt` profiles and (by default) the retained coding toolchain.
   `DSH_KEEP_TOOLCHAIN=0` gives the slim image.
5. **Project** — `make project` regenerates `DSH.xcodeproj`; the generator
   globs `app/*.{m,swift}`, so the new capability sources compile without any
   project editing.
6. **Archive** — `xcodebuild archive` with `CODE_SIGNING_ALLOWED=NO
   CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""`.
7. **Package + publish** — the archive's `.app` is zipped into `Payload/` →
   `DSHIOS-Plus-unsigned.ipa`, uploaded as the `DSHIOS-Plus-unsigned-ipa`
   artifact, and attached to a **GitHub Release** tagged `v0.1.0-run.N` with
   release notes. Releases is the durable download — GitHub Packages cannot
   host IPAs (npm/maven/containers only).

A second job, **`simulator-smoke`** (the Xcode-emulator check), builds the same
assembled tree for iOS Simulator, boots a simulator picked by upstream's own
`scripts/pick-simulator.sh`, installs and launches `com.xnuapp.dsh`, waits for
the rootfs import, and uploads a screenshot artifact. It runs independently of
the IPA job, so a simulator hiccup never blocks the IPA release.

Expect each job to take roughly an hour — the emulator build and the rootfs
guest build dominate.

## Signing the unsigned IPA

| Route | Needs | Notes |
| --- | --- | --- |
| Sideloadly / AltStore / SideStore | any Apple ID | Free accounts re-sign every 7 days; paid accounts get 365 days. |
| Xcode (window → Devices and Simulators) | developer account | Drag the unpacked `.app`, or build from the assembled tree: `make -C dsh app TEAM=<id>`. |
| Own signing CI (fastlane sigh, codesign) | distribution cert + provisioning profile | `codesign -f -s "Apple Distribution: …" --entitlements app/DSH.entitlements Payload/DSH.app` then re-zip. |
| TrollStore-style installers | — | An unsigned IPA is exactly what these expect. |

On-device, iOS 16 or later requires **Developer Mode**: Settings → Privacy &
Security → Developer Mode → turn on, reboot, confirm.

The app declares no special entitlements (see `app/AppDSH.xcconfig`), so the
wildcard team profile is enough — no capability-specific provisioning.

## Building locally

```sh
# one-time: Xcode 16+, Apple Silicon Mac, brew install lld meson ninja,
# gem install xcodeproj, plus Node/npm
./scripts/assemble.sh ./dsh
cd dsh
make emulator
DSH_KEEP_TOOLCHAIN=1 make rootfs
make project
make archive TEAM=YOUR_TEAM_ID        # signed .xcarchive
# or, for an unsigned artifact identical to CI:
#   xcodebuild -project DSH.xcodeproj -scheme DSH -configuration Release \
#     -destination 'generic/platform=iOS' -archivePath build/DSH.xcarchive archive \
#     CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM=""
```

## Running in the Xcode simulator

No device or signing needed:

```sh
cd dsh
xcodebuild -scheme DSH -configuration Release \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/sim-dd build CODE_SIGNING_ALLOWED=NO
SIM="$(scripts/pick-simulator.sh)"
xcrun simctl boot "$SIM"
xcrun simctl install "$SIM" build/sim-dd/Build/Products/Release-iphonesimulator/DSH.app
xcrun simctl launch "$SIM" com.xnuapp.dsh
xcrun simctl io "$SIM" screenshot dsh-sim.png
```

This is exactly what CI's `simulator-smoke` job automates, screenshot and all.

## Troubleshooting CI

| Symptom | Likely cause |
| --- | --- |
| `anchor not found for …` during assemble | Upstream moved a file we patch — read the error, update the anchor in `scripts/patch-tree.py`. |
| `ld.lld not found` from `make emulator` | The brew install step failed; check the dependencies step. |
| `cannot load such file — xcodeproj` | `gem install xcodeproj` did not run; check the dependencies step. |
| `error: $DSH_ROOTFS_TARBALL not found` | `make rootfs` failed earlier; find the first failing log line — guest `apk`/`npm` network hiccups are the usual cause; re-run. |
| Link errors for `AVSpeechSynthesizer` / `MFMailComposeViewController` | The `AppDSH.xcconfig` framework patch did not apply — check the assemble step log for `xcconfig: link AVFoundation + MessageUI`. |
| IPA missing a capability | `make project` ran before the overlay copy (assemble does both; check their order in the log). |
| No release appeared after a green run | The release step needs `permissions: contents: write` (set in the workflow) and `GH_TOKEN`; check the `Publish to GitHub Releases` step. |
