#!/bin/bash
# Publish one staged stable draft release: turn it public on GitHub, push DMGs
# + latest.json to the site repo, and bump the Homebrew cask.
#
# Gitee was dropped from the pipeline (2026-08-14, v1.8.0): the runner→Gitee
# network path hung the whole workflow three times (v1.7.12 twice, v1.8.0),
# while the primary path (GitHub Pages CDN) never failed and Gitee downloads
# saw no real use. The gitee.com/lifedever/pastememo mirror is left frozen at
# v1.7.14 as a historical archive.
#
# Beta releases bypass this whole flow — `release-stage.sh --beta` pushes DMGs
# straight to the site repo locally. Anything that lands in this script is by
# definition stable.
#
# Called by the auto-release workflow. Expects these env vars:
#   GH_TOKEN         — set by the workflow for ops on this repo
#   CROSS_REPO_PAT   — PAT that can push to lifedever/PasteMemo and lifedever/homebrew-tap
#   REPO             — owner/repo of this repo (the draft lives here)
set -euo pipefail

TAG="${1:?Usage: $0 <tag>}"
VERSION="${TAG#v}"
REPO="${REPO:-lifedever/PasteMemo-app}"
SITE_REPO="lifedever/PasteMemo"
TAP_REPO="lifedever/homebrew-tap"
APP_NAME="PasteMemo"

: "${CROSS_REPO_PAT:?CROSS_REPO_PAT secret not set}"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo "📥 Downloading assets for $TAG..."
gh release download "$TAG" --repo "$REPO" --dir "$WORK/assets"

META="$WORK/assets/release-meta.json"
ARM_DMG="$WORK/assets/$APP_NAME-$VERSION-arm64.dmg"

# 仅校验元数据与 arm64 安装包（已移除 x86_64 构建）
for f in "$META" "$ARM_DMG"; do
    [ -f "$f" ] || { echo "Error: missing asset $f" >&2; exit 1; }
done

NOTES_ZH=$(jq -r .notes_zh "$META")
NOTES_EN=$(jq -r .notes_en "$META")
ARM_SHA=$(jq -r .checksums.arm64.sha256 "$META")
ARM_SIZE=$(jq -r .checksums.arm64.size "$META")

echo "🌐 Updating site repo ($SITE_REPO)..."
SITE_DIR="$WORK/site"
git clone "https://x-access-token:${CROSS_REPO_PAT}@github.com/${SITE_REPO}.git" "$SITE_DIR"
cd "$SITE_DIR"
git config user.name "lifedever-bot"
git config user.email "bot@lifedever.com"

rm -f downloads/PasteMemo-*.dmg
cp "$ARM_DMG" "downloads/"

# Build a fresh latest.json. Carry the existing `beta` field forward only
# if it is STILL strictly newer than the new stable version — i.e. the
# rare case where a beta of the *next* version is staged while the
# current minor is going stable. Otherwise the beta is considered
# promoted/superseded and dropped, so beta-channel clients fall back
# to stable and pick up the upgrade prompt.
python3 - "$VERSION" "$NOTES_ZH" "$NOTES_EN" "$ARM_SHA" "$ARM_SIZE" "latest.json" <<'PY'
import json, sys
from pathlib import Path
version, notes_zh, notes_en, arm_sha, arm_size, path = sys.argv[1:]


def newer(a: str, b: str) -> bool:
    """Return True iff a > b under SemVer 2.0.0 §11 precedence."""
    def split(s):
        i = s.find("-")
        return (s, "") if i < 0 else (s[:i], s[i + 1:])

    ac, ap = split(a)
    bc, bp = split(b)

    def parts(core):
        out = []
        for x in core.split("."):
            try:
                out.append(int(x))
            except ValueError:
                out.append(0)
        return out

    ax, bx = parts(ac), parts(bc)
    n = max(len(ax), len(bx))
    ax += [0] * (n - len(ax))
    bx += [0] * (n - len(bx))
    if ax != bx:
        return ax > bx
    if not ap and not bp:
        return False
    if not ap:
        return True   # a is release, b is pre-release
    if not bp:
        return False  # a is pre-release, b is release
    return ap > bp    # both pre-release: lexical is good enough here


arm_url = f"https://www.lifedever.com/PasteMemo/downloads/PasteMemo-{version}-arm64.dmg"
p = Path(path)
existing = json.loads(p.read_text()) if p.exists() else {}
# 仅写入 arm64 下载地址与校验信息
obj = {
    "version": version,
    "notes_zh": notes_zh,
    "notes_en": notes_en,
    "downloads": {"arm64": arm_url},
    "checksums": {
        "arm64": {"url": arm_url, "size": int(arm_size), "sha256": arm_sha},
    },
}
prev_beta = existing.get("beta")
if prev_beta and newer(prev_beta.get("version", ""), version):
    obj["beta"] = prev_beta
p.write_text(json.dumps(obj, ensure_ascii=False, indent=2) + "\n")
PY

git add latest.json downloads/
if git diff --cached --quiet; then
    echo "   site repo: no changes to commit"
else
    git commit -m "release: v$VERSION"
fi

if ! git rev-parse "v$VERSION" >/dev/null 2>&1; then
    git tag "v$VERSION"
fi

git push origin main
git push origin "v$VERSION"

cd -

echo "🍺 Updating Homebrew cask..."
TAP_DIR="$WORK/tap"
git clone "https://x-access-token:${CROSS_REPO_PAT}@github.com/${TAP_REPO}.git" "$TAP_DIR"
cd "$TAP_DIR"
git config user.name "lifedever-bot"
git config user.email "bot@lifedever.com"

python3 - "$VERSION" "$ARM_SHA" << 'PY'
import re, sys
from pathlib import Path
version, arm_sha = sys.argv[1:]
p = Path("Casks/pastememo.rb")
txt = p.read_text()

# 更新版本号（仅匹配 `version "..."`，保留原有缩进）
txt, n = re.subn(r'version\s+"[^"]*"', f'version "{version}"', txt, count=1)
assert n == 1, f"failed to update version (matched {n} times)"

# 更新 arm64 架构 sha256；若 Cask 仍为双架构格式则收敛为单 sha256
if re.search(r'sha256\s+arm:\s*"[^"]*",\s*\n\s*intel:\s*"[^"]*"', txt):
    txt, n = re.subn(
        r'sha256\s+arm:\s*"[^"]*",\s*\n\s*intel:\s*"[^"]*"',
        f'sha256 "{arm_sha}"',
        txt,
        count=1,
    )
else:
    txt, n = re.subn(r'sha256\s+"[^"]*"', f'sha256 "{arm_sha}"', txt, count=1)
assert n == 1, f"failed to update sha256 (matched {n} times)"

p.write_text(txt)
PY

git add Casks/pastememo.rb
if git diff --cached --quiet; then
    echo "   cask: no changes to commit (already at v$VERSION)"
else
    git commit -m "Update PasteMemo cask to v$VERSION"
    git push origin main
fi
cd -

# Everything downstream succeeded → publish the draft on GitHub and strip
# the internal metadata asset. Done last so any failure above can safely retry.
echo "🚀 Publishing GitHub draft..."
gh release delete-asset "$TAG" "release-meta.json" --repo "$REPO" --yes || true
gh release edit "$TAG" --repo "$REPO" --draft=false

echo "✅ $TAG published everywhere"
