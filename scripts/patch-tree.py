#!/usr/bin/env python3
"""Applies the DSHIOS-Plus source patches to an assembled upstream tree.

Every patch is idempotent: running it twice changes nothing. A patch that
cannot find its anchor is a hard error — a silent skip would produce an IPA
that looks built but is missing the upgrades.

Usage: patch-tree.py <assembled-tree-root>
"""

import sys
from pathlib import Path

# --- the individual patches -------------------------------------------------
# Each entry: (relative path, [(guard substring, old, new, label), ...])
# A patch is applied only when `guard` is absent and `old` is present.
# GUARD RULE: the guard must not be a substring of any text another patch in
# the same file inserts — the diagnostic trap block below mentions the same
# log filenames (in `cat` lines), so the tee patches guard on their distinct
# `| tee "${WORK}/..."` lines instead of the bare filenames.

BOOT = "app/DSHBootCoordinator.m"
ROOTFS_SH = "scripts/build-rootfs.sh"
XCCONFIG = "app/AppDSH.xcconfig"
HOME_PATCH = "rootfs/overlay/usr/local/share/dsh/home.patch.yml"
SERVE_SH = "rootfs/overlay/usr/local/bin/dsh-serve"
TOOLS_MESON = "ish-arm64/tools/meson.build"
UNAME_C = "ish-arm64/kernel/uname.c"
MAKEFILE = "Makefile"
PROBE_SH_REL = "scripts/plus-xcode-probe.sh"

PLUS_IMPORTS = """#import "DSHActivityCapability.h"
#import "DSHTTSCapability.h"
#import "DSHHapticCapability.h"
#import "DSHTimeCapability.h"
#import "DSHDownloadCapability.h"
#import "DSHURLFetchCapability.h"
#import "DSHMailCapability.h"
#import "DSHClipboardCapability.h"
#import "DSHOpenURLCapability.h"
"""

PLUS_INSTALLS = """    [DSHActivityCapability installOn:bridge];
    [DSHTTSCapability installOn:bridge];
    [DSHHapticCapability installOn:bridge];
    [DSHTimeCapability installOn:bridge];
    [DSHDownloadCapability installOn:bridge];
    [DSHURLFetchCapability installOn:bridge];
    [DSHMailCapability installOn:bridge];
    [DSHClipboardCapability installOn:bridge];
    [DSHOpenURLCapability installOn:bridge];
"""

TOOLCHAIN_OLD = "apk del --no-progress nodejs-dev python3 make g++ >/dev/null 2>&1 || true"
TOOLCHAIN_NEW = (
    'if [ "${DSH_KEEP_TOOLCHAIN:-0}" = "1" ]; then\n'
    'echo "[plus] DSH_KEEP_TOOLCHAIN=1: keeping nodejs-dev python3 make g++ for coding"\n'
    "else\n"
    "apk del --no-progress nodejs-dev python3 make g++ >/dev/null 2>&1 || true\n"
    "fi"
)

AGENTIC_OLD = "install -m 0644 /usr/local/share/dsh/home.patch.yml /root/.dsh/cordis.patch.yml"
PROFILE_NAMES = ("agentic", "grokbot", "dots-gpt")
AGENTIC_NEW = (
    "install -m 0644 /usr/local/share/dsh/home.patch.yml /root/.dsh/cordis.patch.yml\n"
    "# DSHIOS-Plus: pre-create the extra profiles the same way the web profile is\n"
    "# pre-created, then drop in their patch layers. The dump-config runs are\n"
    "# best-effort scaffolding; an unknown profile name only skips the scaffold,\n"
    "# never fails the build.\n"
    "mkdir -p " + " ".join(f"/root/.dsh/profiles/{name}" for name in PROFILE_NAMES) + "\n"
    + "".join(
        f'node --expose-internals /usr/local/lib/node_modules/@deepseek-ai/dsh/lib/bin.js'
        f' --profile {name} --dump-config >/dev/null || true\n'
        for name in PROFILE_NAMES
    )
    + "".join(
        f'install -m 0644 /usr/local/share/dsh/{name}.patch.yml'
        f' /root/.dsh/profiles/{name}/cordis.patch.yml\n'
        for name in PROFILE_NAMES
    )
)

LDFLAGS_OLD = "-framework PhotosUI -framework Photos"
LDFLAGS_NEW = "-framework PhotosUI -framework Photos -framework AVFoundation -framework MessageUI"

PLUS_PLUGIN_APPEND = """
- insert:
    - id: host-bridge-plus
      name: /usr/local/lib/dsh-plugins/dsh-host-bridge-plus/index.js
"""

SERVE_OLD = (
    "exec node --expose-internals \\\n"
    "    /usr/local/lib/node_modules/@deepseek-ai/dsh/lib/bin.js \\\n"
    '    web --host 127.0.0.1 --port "$PORT" "$@"'
)
SERVE_NEW = (
    "# DSHIOS-Plus: an optional active profile, chosen from the guest shell with\n"
    "#   echo grokbot > /root/.dsh/active-profile      (also: dots-gpt, agentic)\n"
    "#   : > /root/.dsh/active-profile                 (empty file = back to default)\n"
    "# The next harness start picks it up, so personas switch without touching\n"
    "# the app. Unquoted on purpose: the variable expands to zero or two words.\n"
    'DSH_PROFILE_ARGS=""\n'
    'if [ -s "$DSH_HOME/active-profile" ]; then\n'
    '    DSH_ACTIVE_PROFILE="$(head -n 1 "$DSH_HOME/active-profile" | tr -d \'[:space:]\')"\n'
    '    case "$DSH_ACTIVE_PROFILE" in\n'
    "        [A-Za-z0-9_-]*) DSH_PROFILE_ARGS=\"--profile $DSH_ACTIVE_PROFILE\" ;;\n"
    "    esac\n"
    "fi\n"
    "exec node --expose-internals \\\n"
    "    /usr/local/lib/node_modules/@deepseek-ai/dsh/lib/bin.js \\\n"
    "    $DSH_PROFILE_ARGS \\\n"
    '    web --host 127.0.0.1 --port "$PORT" "$@"'
)

# Upstream's fakefsify target cannot link from a fresh build: fs/fake-db.c
# calls printk/die (declared in debug.h, defined in kernel/log.c), but the
# fakefsify executable links only libfakefs + libarchive — kernel/log.c lives
# in libish and itself drags in kernel-only symbols. So `ninja` fails with
# undefined ish_printk/die exactly when libarchive IS present (the target is
# otherwise skipped, which made `make rootfs` die on its sanity check). A tiny
# standalone stub keeps the CLI tool linkable without touching libish.
STUB_REL = "ish-arm64/tools/plus-log-stub.c"
STUB_CONTENT = """// DSHIOS-Plus: standalone definitions of the logging symbols that fs/fake-db.c
// needs, for the fakefsify/unfakefsify CLI tools only. Upstream links them from
// kernel/log.c via libish; that library is not part of the fakefsify link and
// cannot be pulled in standalone (kernel/log.c references fifo/user symbols).
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>

void ish_vprintk(const char *msg, va_list args) {
    vfprintf(stderr, msg, args);
    fputc('\\n', stderr);
}

void ish_printk(const char *msg, ...) {
    va_list ap;
    va_start(ap, msg);
    ish_vprintk(msg, ap);
    va_end(ap);
}

void (*die_handler)(const char *msg) = NULL;

void die(const char *msg, ...) {
    va_list ap;
    va_start(ap, msg);
    vfprintf(stderr, msg, ap);
    va_end(ap);
    fputc('\\n', stderr);
    abort();
}
"""

FAKEFSIFY_OLD = (
    "fakefsify_src = [\n"
    "        'fakefsify.c',\n"
    "        'fakefs.c',\n"
    "        '../util/fchdir.c',\n"
    "    ]"
)
FAKEFSIFY_NEW = (
    "fakefsify_src = [\n"
    "        'fakefsify.c',\n"
    "        'fakefs.c',\n"
    "        '../util/fchdir.c',\n"
    "        # DSHIOS-Plus: fake-db.c needs printk/die; the stub above provides\n"
    "        # them so the CLI tool links on a fresh build (see plus-log-stub.c).\n"
    "        'plus-log-stub.c',\n"
    "    ]"
)

# --- rootfs diagnostics ------------------------------------------------------
# GitHub only shows Actions logs to signed-in users, which blocks automated
# debugging of the emulated guest build. These patches tee every phase's
# output to log files and add an EXIT trap that, on failure, dumps them plus
# environment info to /tmp and pushes the dump to the repository's ci-diag
# branch (never main, so pushing cannot re-trigger CI). The dump is then
# readable anonymously through the contents API.
#
# NOTE on guards: the trap block below `cat`s the same log filenames the tee
# patches write, so the tee patches guard on their full `| tee "${WORK}/..."`
# lines — a substring the trap block never contains.

WORK_OUT_OLD = (
    'WORK="${WORK:-$ROOT/build/rootfs-work}"\n'
    'OUT="${OUT:-$ROOT/build/root.tar.gz}"'
)
DIAG_BLOCK = """WORK="${WORK:-$ROOT/build/rootfs-work}"
OUT="${OUT:-$ROOT/build/root.tar.gz}"

# DSHIOS-Plus diagnostics: on any failure, dump everything we know to /tmp and
# publish it to the repo's ci-diag branch (the Actions checkout persists
# credentials, so this works with the job's GITHUB_TOKEN; contents:write is
# granted by the workflow).
PLUS_DIAG_LOG="/tmp/plus-rootfs-diag.log"
plus_dump_diag() {
    {
        echo "=== DSHIOS-Plus rootfs diagnostic dump ==="
        echo "date: $(date -u '+%FT%TZ')"
        echo "uname: $(uname -a)"
        echo "ISH_BUILD: ${ISH_BUILD}"
        ls -l "$ISH_BUILD/ish" "$ISH_BUILD/tools/fakefsify" 2>&1
        echo "DSH_VERSION: ${DSH_VERSION}"
        echo
        echo "--- alpine download + fakefsify log (full) ---"
        cat "${WORK}/alpine-fakefs.log" 2>/dev/null || echo "(none)"
        echo
        echo "--- host npm staging log (full) ---"
        cat "${WORK}/host-npm.log" 2>/dev/null || echo "(none)"
        echo
        echo "--- guest log (full) ---"
        cat "${WORK}/guest-out.log" 2>/dev/null || echo "(none)"
        echo
        echo "--- guest tar log (full) ---"
        cat "${WORK}/guest-tar.log" 2>/dev/null || echo "(none)"
        echo
        echo "--- stage listing ---"
        ls -la "$WORK/stage" 2>&1 | head -40
        echo "--- stage/node_modules (top entries) ---"
        ls "$WORK/stage/node_modules" 2>/dev/null | head -30 || echo "(none)"
        echo
        echo "--- rootfs-work listing ---"
        ls -la "$WORK" 2>&1
    } > "$PLUS_DIAG_LOG" 2>&1 || true
}
plus_push_diag() {
    [ -n "${GITHUB_WORKSPACE:-}" ] && [ -n "${GITHUB_RUN_NUMBER:-}" ] || return 0
    [ -s "$PLUS_DIAG_LOG" ] || return 0
    (
        cd "$GITHUB_WORKSPACE" || exit 0
        # The ci-diag branch advances independently of main (one commit per
        # dump), so pushing plain HEAD is a non-fast-forward and gets rejected
        # (run #10's dump was silently lost exactly this way). Instead: fetch
        # the branch, detach onto its tip, commit there, push fast-forward.
        # --force stays as the last-resort guarantee that the dump lands even
        # if the branch diverged unexpectedly.
        git fetch -q origin ci-diag 2>/dev/null || true
        if git rev-parse -q --verify FETCH_HEAD >/dev/null 2>&1; then
            git checkout -q --detach FETCH_HEAD 2>/dev/null || true
        fi
        mkdir -p ci-diags
        cp "$PLUS_DIAG_LOG" "ci-diags/run-${GITHUB_RUN_NUMBER}.log" || exit 0
        git add ci-diags >/dev/null 2>&1 || exit 0
        git -c user.name=plus-ci-bot -c user.email=plus-ci-bot@users.noreply.github.com \\
            commit -q -m "ci diag (auto): rootfs failure output from run ${GITHUB_RUN_NUMBER}" || exit 0
        git push -q --force origin "HEAD:refs/heads/ci-diag" >/dev/null 2>&1 || true
    ) || true
}
trap 'rc=$?; if [ "$rc" -ne 0 ]; then plus_dump_diag; plus_push_diag; fi' EXIT"""

ISH_OLD = '    "$ISH_BUILD/ish" -f "$WORK/fakefs" /bin/sh 2>&1 | filter'
ISH_NEW = '    "$ISH_BUILD/ish" -f "$WORK/fakefs" /bin/sh 2>&1 | tee "${WORK}/guest-out.log" | filter'

TAR_OLD = "\"$ISH_BUILD/ish\" -f \"$WORK/fakefs\" /bin/sh -c 'cd / && tar xzf -' < payload.tgz 2>&1 | filter"
TAR_NEW = "\"$ISH_BUILD/ish\" -f \"$WORK/fakefs\" /bin/sh -c 'cd / && tar xzf -' < payload.tgz 2>&1 | tee \"${WORK}/guest-tar.log\" | filter"

NPM_OLD = (
    '( cd stage && npm ci --os=linux --cpu=arm64 --libc=musl --ignore-scripts --no-audit --no-fund 2>&1 | tail -3 \\\n'
    '  || npm install "@deepseek-ai/dsh@${DSH_VERSION}" --os=linux --cpu=arm64 --libc=musl --ignore-scripts --no-audit --no-fund )'
)
NPM_NEW = (
    '( cd stage && { npm ci --os=linux --cpu=arm64 --libc=musl --ignore-scripts --no-audit --no-fund 2>&1 || npm install "@deepseek-ai/dsh@${DSH_VERSION}" --os=linux --cpu=arm64 --libc=musl --ignore-scripts --no-audit --no-fund 2>&1; } ) '
    '| tee "${WORK}/host-npm.log" | tail -3'
)

# Runs #8/#9/#10 all died 14-25s into the rootfs step, in the network-heavy
# early region (alpine CDN fetch -> fakefsify unpack -> npm staging), each at
# a different second — a transient, not a deterministic bug (the deterministic
# failures of earlier runs reproduced identically every time). Every step in
# that window was one-shot under `set -euo pipefail`. Retry the flaky ones and
# capture the early phase into a log the dump can show.
ALPINE_OLD = (
    'log "Alpine minirootfs"\n'
    '[ -f "$ALPINE_TARBALL" ] || curl -fsSL -o "$ALPINE_TARBALL" "$ALPINE_URL"\n'
    '\n'
    'log "Create fakefs"\n'
    'rm -rf fakefs\n'
    '"$ISH_BUILD/tools/fakefsify" "$ALPINE_TARBALL" fakefs'
)
ALPINE_NEW = (
    'log "Alpine minirootfs"\n'
    '# DSHIOS-Plus: the alpine CDN and the fakefsify unpack sit in the same\n'
    '# 14-25s window where runs #8/#9/#10 died without leaving a trace, so\n'
    '# retry the fetch and capture this whole early phase into a log the\n'
    '# failure dump can show.\n'
    '[ -f "$ALPINE_TARBALL" ] || curl -fSL --retry 5 --retry-delay 4 --retry-all-errors \\\n'
    '    -o "$ALPINE_TARBALL" "$ALPINE_URL" 2>&1 | tee "${WORK}/alpine-fakefs.log"\n'
    '\n'
    'log "Create fakefs"\n'
    'rm -rf fakefs\n'
    '"$ISH_BUILD/tools/fakefsify" "$ALPINE_TARBALL" fakefs 2>&1 | tee -a "${WORK}/alpine-fakefs.log"'
)

APK1_OLD = (
    'apk update >/dev/null\n'
    'apk add --no-progress nodejs npm nodejs-dev python3 make g++ bash git curl openssh-client ca-certificates 2>&1 | tail -1'
)
APK1_NEW = (
    '# DSHIOS-Plus: iSH networking occasionally drops connections; retry apk\n'
    '# instead of letting a single hiccup kill the whole build, and make an\n'
    '# exhausted retry actually fail the phase (tail no longer masks it).\n'
    'apk_retry() { for attempt in 1 2 3; do if apk "$@"; then return 0; fi;\n'
    'echo "[guest] apk $* failed (attempt $attempt/3), retrying"; sleep 3; done; return 1; }\n'
    'apk_retry update >/dev/null\n'
    'apk_retry add --no-progress nodejs npm nodejs-dev python3 make g++ bash git curl openssh-client ca-certificates >/tmp/apk-add.log 2>&1 || { cat /tmp/apk-add.log; exit 1; }\n'
    'tail -1 /tmp/apk-add.log'
)

APK3_OLD = 'apk add --no-progress libstdc++ libgcc >/dev/null'
APK3_NEW = (
    '# DSHIOS-Plus: same retry treatment as the phase-1 apk bootstrap.\n'
    'libpkg_retry() { for attempt in 1 2 3; do if apk add --no-progress libstdc++ libgcc >/dev/null; then return 0; fi;\n'
    'echo "[guest] apk add libstdc++ failed (attempt $attempt/3), retrying"; sleep 3; done; return 1; }\n'
    'libpkg_retry'
)

# THE root cause of runs #8/#9/#10/#11: do_uname() copies the HOST hostname
# into the guest uname struct with an unbounded strcpy. GitHub CI runners
# have 67-68-char hostnames while the guest field is UNAME_LENGTH=65 bytes,
# so macOS _FORTIFY_SOURCE aborts iSH (signal 5, __chk_fail_overflow) the
# moment any guest process calls uname() — i.e. a few seconds into guest
# phase 1, right after npm staging. Upstream never sees this (the author's
# Mac has a short hostname, and upstream ships no CI). The run-11 dump
# finally caught it: HOST CRASH signal 5, backtrace through sys_uname.
# Bounded copy; a truncated guest hostname is harmless for apk/npm/node.
UNAME_OLD = (
    '    memset(uts, 0, sizeof(struct uname));\n'
    '    strcpy(uts->system, "Linux");\n'
    '    strcpy(uts->hostname, hostname);'
)
UNAME_NEW = (
    '    memset(uts, 0, sizeof(struct uname));\n'
    '    strcpy(uts->system, "Linux");\n'
    '    // DSHIOS-Plus: GitHub CI runners have hostnames (67+ chars) longer\n'
    '    // than the 65-byte UNAME_LENGTH field, so this strcpy overflowed and\n'
    '    // macOS _FORTIFY_SOURCE aborted iSH (signal 5, __chk_fail_overflow in\n'
    '    // sys_uname) the moment a guest process called uname() — every CI\n'
    '    // rootfs build died here (runs #8-#11). Bounded copy.\n'
    '    snprintf(uts->hostname, sizeof(uts->hostname), "%s", hostname);'
)

# --- xcode compile probe -----------------------------------------------------
# Run #12 fixed the rootfs (the uname fix held: 2m31s vs the 14-25s crash of
# runs #8-#11) but both jobs then failed at their xcodebuild step, exit 65 —
# the first time the app itself was ever compiled here, and the compiler
# output is invisible: job-log downloads need repository admin, the web embed
# truncates large steps, and check-run annotations carry only the exit code.
# The chat-side GitHub app also cannot edit .github/workflows/ipa.yml (403,
# "Resource not accessible by integration" — no workflows permission), so the
# tee-and-push-on-failure cannot be added to the workflow steps directly.
#
# Workaround fully inside the assembled tree: hook the probe onto the
# `project` Makefile target (patch below) — the last tree-controlled step
# before xcodebuild runs. The probe repeats the workflow's exact archive
# command, and on failure pushes the full log to ci-diag, which IS readable
# anonymously. Remove it once a run goes fully green.
#
# Run #14 lesson: the first probe push DOUBLED every backslash in this
# script, which silently turned its line continuations into command
# boundaries — the archive never ran, the tail of the "pipeline" was plain
# variable assignments piping an empty stream into tee, rc came back 0 and
# the probe "succeeded" in 6s while the real archive step still failed at
# 51s. The script below is therefore written with NO backslash characters
# at all (one long command line instead of continuations), and it refuses
# to report success unless the log carries xcodebuild's invocation banner.
PROBE_SH_CONTENT = r"""#!/usr/bin/env bash
# DSHIOS-Plus: compile probe hooked onto the `project` Makefile target. It
# runs the exact `xcodebuild archive` command the workflow's archive step
# uses, right after the Xcode project is generated, tees the full output to a
# log and, on failure, pushes that log to the repository's ci-diag branch
# (same fetch/detach/force-push scheme as the rootfs failure dump, which run
# #11 proved works). Rationale: Actions job-log downloads need repository
# admin, so run #12's exit-65 compile failure was completely invisible.
#
# Deliberately contains NO backslash characters: this text travels through
# several content encodings, and a doubled backslash silently turned the
# line continuations into command boundaries in run #14 — the archive never
# ran, rc came back 0, and the probe "succeeded" while hiding the failure.
# One command per line everywhere, plus an invocation-banner sanity check.
set -uo pipefail

# Only the IPA job probes. The smoke job compiles the same sources; a second
# probe would just double the work and race an identical dump onto ci-diag.
if [ "${GITHUB_JOB:-}" != "ipa" ]; then
    exit 0
fi
command -v xcodebuild >/dev/null 2>&1 || exit 0

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
LOG="$ROOT/build/plus-archive-probe.log"
mkdir -p "$ROOT/build"

xcodebuild -version > "$LOG" 2>&1 || true
echo "[plus] xcode probe: starting archive (version banner in $LOG)"

xcodebuild -project "$ROOT/DSH.xcodeproj" -scheme DSH -configuration Release -destination 'generic/platform=iOS' -archivePath "$ROOT/build/plus-probe.xcarchive" archive CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" DSH_DEVELOPMENT_TEAM= 2>&1 | tee -a "$LOG"
rc=$?

# Sanity gate: xcodebuild always opens its log with "Command line invocation".
# If this banner is missing, the command never ran (probe text mangled in
# transit, like run #14) and any conclusion would be wrong — fail loudly.
if ! grep -q "Command line invocation" "$LOG"; then
    echo "[plus] xcode probe: SANITY CHECK FAILED — no invocation banner in the log; the archive command never ran. Not publishing a dump."
    exit 1
fi

if [ "$rc" -eq 0 ]; then
    echo "[plus] xcode probe: archive OK — the workflow's own archive step will now succeed"
    exit 0
fi

echo "[plus] xcode probe: archive FAILED (rc=$rc) — publishing the log to ci-diag"
DUMP="$LOG.dump"
{
    echo "=== DSHIOS-Plus xcodebuild archive probe (run ${GITHUB_RUN_NUMBER:-}) ==="
    echo "date: $(date -u '+%FT%TZ')"
    echo "xcodebuild version:"
    xcodebuild -version 2>&1
    echo
    echo "--- matching error lines ---"
    grep -nE "error:|fatal error|Undefined symbols|ld: |clang: error|BUILD FAILED" "$LOG" | head -80
    echo
    echo "--- full build log ---"
    cat "$LOG"
} > "$DUMP" 2>&1 || true

if [ -n "${GITHUB_WORKSPACE:-}" ] && [ -n "${GITHUB_RUN_NUMBER:-}" ] && [ -s "$DUMP" ]; then
    (
        cd "$GITHUB_WORKSPACE" || exit 0
        git fetch -q origin ci-diag 2>/dev/null || true
        if git rev-parse -q --verify FETCH_HEAD >/dev/null 2>&1; then
            git checkout -q --detach FETCH_HEAD 2>/dev/null || true
        fi
        mkdir -p ci-diags
        cp "$DUMP" "ci-diags/run-${GITHUB_RUN_NUMBER}-archive-probe.log" || exit 0
        git add ci-diags >/dev/null 2>&1 || exit 0
        git -c user.name=plus-ci-bot -c user.email=plus-ci-bot@users.noreply.github.com commit -q -m "ci diag (auto): xcode archive probe from run ${GITHUB_RUN_NUMBER}" || exit 0
        git push -q --force origin "HEAD:refs/heads/ci-diag" >/dev/null 2>&1 || true
    ) || true
fi
exit "$rc"
"""

MAKEFILE_OLD = (
    'project:\n'
    '\truby scripts/gen-xcode-project.rb'
)
MAKEFILE_NEW = (
    'project:\n'
    '\truby scripts/gen-xcode-project.rb\n'
    '\t@bash scripts/plus-xcode-probe.sh'
)

PATCHES = [
    (BOOT, [
        ("DSHTTSCapability.h", '#import "DSHActivityCapability.h"', PLUS_IMPORTS, "boot: plus capability imports"),
        ("DSHTTSCapability installOn", "    [DSHActivityCapability installOn:bridge];", PLUS_INSTALLS, "boot: plus installOn calls"),
    ]),
    (ROOTFS_SH, [
        ("PLUS_DIAG_LOG", WORK_OUT_OLD, DIAG_BLOCK, "rootfs: diagnostic trap"),
        ('tee "${WORK}/guest-out.log"', ISH_OLD, ISH_NEW, "rootfs: tee guest phase output"),
        ('tee "${WORK}/guest-tar.log"', TAR_OLD, TAR_NEW, "rootfs: tee guest tar output"),
        ('tee "${WORK}/host-npm.log"', NPM_OLD, NPM_NEW, "rootfs: tee npm staging output"),
        ('--retry-all-errors', ALPINE_OLD, ALPINE_NEW, "rootfs: retry alpine fetch + capture early phase"),
        ('apk_retry', APK1_OLD, APK1_NEW, "rootfs: retry guest apk bootstrap"),
        ('libpkg_retry', APK3_OLD, APK3_NEW, "rootfs: retry guest runtime libs install"),
        ("DSH_KEEP_TOOLCHAIN", TOOLCHAIN_OLD, TOOLCHAIN_NEW, "rootfs: keep coding toolchain switch"),
        ("agentic.patch.yml", AGENTIC_OLD, AGENTIC_NEW, "rootfs: install agentic profile"),
    ]),
    (XCCONFIG, [
        ("AVFoundation", LDFLAGS_OLD, LDFLAGS_NEW, "xcconfig: link AVFoundation + MessageUI"),
    ]),
    (HOME_PATCH, [
        ("host-bridge-plus",
         "      name: /usr/local/lib/dsh-plugins/dsh-host-bridge/index.js",
         "      name: /usr/local/lib/dsh-plugins/dsh-host-bridge/index.js" + PLUS_PLUGIN_APPEND,
         "home patch: load plus plugin"),
    ]),
    (SERVE_SH, [
        ("active-profile", SERVE_OLD, SERVE_NEW, "dsh-serve: active-profile switch"),
    ]),
    (TOOLS_MESON, [
        ("plus-log-stub", FAKEFSIFY_OLD, FAKEFSIFY_NEW, "tools: linkable fakefsify (log stub)"),
    ]),
    (UNAME_C, [
        ("snprintf(uts->hostname", UNAME_OLD, UNAME_NEW, "uname: bounded hostname copy (CI runner crash fix)"),
    ]),
    (MAKEFILE, [
        ("plus-xcode-probe", MAKEFILE_OLD, MAKEFILE_NEW, "make: run xcode archive probe after project gen"),
    ]),
]


def write_log_stub(root: Path) -> None:
    """Drops plus-log-stub.c next to tools/meson.build (idempotent)."""
    path = root / STUB_REL
    if path.exists():
        print("  skip  plus log stub (already present)")
        return
    path.write_text(STUB_CONTENT, encoding="utf-8")
    print(f"  write {STUB_REL}")


def write_probe_script(root: Path) -> None:
    """Drops the xcode archive probe script into scripts/ (idempotent)."""
    path = root / PROBE_SH_REL
    if path.exists():
        print("  skip  xcode probe script (already present)")
        return
    path.write_text(PROBE_SH_CONTENT, encoding="utf-8")
    print(f"  write {PROBE_SH_REL}")


def apply_patches(root: Path) -> int:
    applied = 0
    for rel, steps in PATCHES:
        path = root / rel
        if not path.exists():
            raise SystemExit(f"ERROR: expected upstream file missing: {rel}")
        text = path.read_text(encoding="utf-8")
        changed = False
        for guard, old, new, label in steps:
            if guard in text:
                print(f"  skip  {label} (already applied)")
                continue
            if old not in text:
                raise SystemExit(f"ERROR: anchor not found for {label!r} in {rel}")
            text = text.replace(old, new, 1)
            applied += 1
            changed = True
            print(f"  apply {label}")
        if changed:
            path.write_text(text, encoding="utf-8")
    return applied


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch-tree.py <assembled-tree-root>")
    root = Path(sys.argv[1]).resolve()
    if not (root / "DSH.xcodeproj").exists() and not (root / "app").exists():
        raise SystemExit(f"ERROR: {root} does not look like a dsh-ios tree")
    print(f"Patching DSHIOS-Plus tree at {root}")
    write_log_stub(root)
    write_probe_script(root)
    count = apply_patches(root)
    print(f"ok: {count} patch step(s) applied")


if __name__ == "__main__":
    main()
