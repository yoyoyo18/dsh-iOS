#!/usr/bin/env bash
# Pushes one diagnostic file to the repo's ci-diag branch so the failure is
# readable anonymously through the contents API (Actions logs need sign-in).
# Same scheme as the rootfs trap dump: fetch ci-diag, detach onto its tip,
# commit there, push fast-forward (--force as the last-resort guarantee).
# Usage: push-diag-file.sh <source-file> <target-name-under-ci-diags>
set -uo pipefail
SRC="${1:?usage: push-diag-file.sh <source-file> <target-name>}"
NAME="${2:?target name required}"
[ -n "${GITHUB_WORKSPACE:-}" ] && [ -n "${GITHUB_RUN_NUMBER:-}" ] || exit 0
[ -s "$SRC" ] || exit 0
(
    cd "$GITHUB_WORKSPACE" || exit 0
    git fetch -q origin ci-diag 2>/dev/null || true
    if git rev-parse -q --verify FETCH_HEAD >/dev/null 2>&1; then
        git checkout -q --detach FETCH_HEAD 2>/dev/null || true
    fi
    mkdir -p ci-diags
    cp "$SRC" "ci-diags/${NAME}" || exit 0
    git add ci-diags >/dev/null 2>&1 || exit 0
    git -c user.name=plus-ci-bot -c user.email=plus-ci-bot@users.noreply.github.com \
        commit -q -m "ci diag (auto): ${NAME} from run ${GITHUB_RUN_NUMBER}" || exit 0
    git push -q --force origin "HEAD:refs/heads/ci-diag" >/dev/null 2>&1 || true
) || true
