#!/usr/bin/env bash
# Merge upstream into the current fork branch; never silently resolve source conflicts.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
start="$(git rev-parse HEAD)"
git fetch --no-tags https://github.com/Dr1mH4X/FlSpeak.git refs/heads/main
upstream="$(git rev-parse FETCH_HEAD)"
if git merge-base --is-ancestor "$upstream" HEAD; then
  echo "changed=false" >> "$GITHUB_OUTPUT"
  echo "Upstream is already merged." >> "$GITHUB_STEP_SUMMARY"
  exit 0
fi
git config user.name 'github-actions[bot]'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
if ! git merge --no-ff --no-commit "$upstream"; then
  git rev-parse --verify MERGE_HEAD >/dev/null
fi
# These files describe/distribute the fork; never replace them with desktop release workflows.
git restore --source="$start" --staged --worktree -- .github/workflows README.md README.zh.md
# The upstream moved its Chinese README to docs; keep it as upstream documentation.
if git cat-file -e "$upstream:docs/README.zh.md" 2>/dev/null; then
  git restore --source="$upstream" --staged --worktree -- docs/README.zh.md
fi
# Start from upstream's tested dependency resolution; Cargo adds the iOS workspace member.
git restore --source="$upstream" --staged --worktree -- Cargo.lock
if [[ -n "$(git diff --name-only --diff-filter=U)" ]]; then
  echo "::error::Manual resolution required; main remains unchanged."
  git diff --name-only --diff-filter=U
  exit 1
fi
toolchain="$(sed -nE 's/^channel *= *"([^"]+)".*/\1/p' plugins/flspeak_ffi/rust/rust-toolchain.toml)"
test -n "$toolchain"
rustup toolchain install "$toolchain" --profile minimal
cargo "+$toolchain" update --workspace
cargo "+$toolchain" metadata --locked --no-deps --format-version 1 >/dev/null
python3 - <<'PY'
import pathlib, re, tomllib
workspace = tomllib.loads(pathlib.Path("Cargo.toml").read_text())["workspace"]
assert "ios/bridge" in workspace["members"], "iOS bridge missing"
version = workspace["package"]["version"]
assert re.fullmatch(r"\d+\.\d+\.\d+", version)
p = pathlib.Path("ios/project.yml")
s, n = re.subn(r'(?m)^(\s*MARKETING_VERSION:\s*)"[^"]+"', lambda m: m[1] + '"' + version + '"', p.read_text())
assert n == 1, "Cannot synchronize iOS version"
p.write_text(s)
for filename in ("README.md", "README.zh.md"):
    p = pathlib.Path(filename)
    s = p.read_text()
    for name in ("CONTRIBUTING.md", "CONTRIBUTING.zh.md"):
        if pathlib.Path(".github", name).is_file() and not pathlib.Path(name).is_file():
            s = s.replace("(" + name + ")", "(.github/" + name + ")")
    p.write_text(s)
PY
git add Cargo.lock ios/project.yml README.md README.zh.md
git diff --cached --check -- . ':(exclude,glob)plugins/flspeak_ffi/lib/src/rust/**/*.freezed.dart'
git commit -m "Merge upstream FlSpeak $upstream into iOS fork"
candidate="$(git rev-parse HEAD)"
branch="sync/upstream-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}"
git push origin "HEAD:refs/heads/$branch"
echo "changed=true" >> "$GITHUB_OUTPUT"
echo "source_ref=$candidate" >> "$GITHUB_OUTPUT"
echo "candidate_branch=$branch" >> "$GITHUB_OUTPUT"
echo "Candidate $candidate merges upstream $upstream. Main will advance only after the Linux IPA build passes." >> "$GITHUB_STEP_SUMMARY"
