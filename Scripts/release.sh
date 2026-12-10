#!/usr/bin/env bash
#
# release.sh [TAG]: builds `session` for macOS and Linux on this Mac and for Windows on the Windows VM, packs the
# archives the installers download (install/session.sh: session-<arch>-<os>.tar.gz, install/session.ps1:
# session-<arch>-pc-windows-msvc.zip, and SHA256SUMS) and writes what Dev publishes. It publishes nothing
# itself and holds no token: Dev's in-process GitHub publish (the Git app's sign-in, GitHubKit) reads the request this
# script names on its `::publish github <file>` line, asks, and uploads. Run it from Dev (Workflows ▸ Release in
# session).
#
# TAG defaults to v<major>.<minor> of the version in crates/session-cli/Cargo.toml, with .<patch> when it isn't 0
# (1.0.0 → v1.0, 1.0.1 → v1.0.1).
#
# Windows builds over SSH on WINDOWS_HOST (user@host), else on UTM's running "Windows" VM (v57@<its address>), in
# C:\rel\session, with the Rust in the user's .cargo and the MSVC Build Tools. With neither, the release has no
# Windows archives and says so. Publishing makes the tag, and the tag starts .github/workflows/release.yml, which
# builds every platform on GitHub again and replaces the archives and SHA256SUMS with its own.
#
# The release is made on HEAD, which must be pushed (GitHub can only tag a commit it has) and clean.
# CARGO_TARGET_DIR moves the build folder (default: target/).
set -euo pipefail

# Dev, like any app, runs this without the shell's PATH: rustup's tools and UTM's utmctl are named here.
PATH="$HOME/.cargo/bin:$PATH:/usr/local/bin:/opt/homebrew/bin:/Applications/UTM.app/Contents/MacOS"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
REPOSITORY=v57/session
TARGETS="aarch64-apple-darwin x86_64-apple-darwin aarch64-unknown-linux-musl x86_64-unknown-linux-musl"

fail() { echo "::fail release $*"; exit 1; }
json() { python3 -c 'import json, sys; print(json.dumps(sys.argv[1]))' "$1"; }

version=$(awk -F'"' '/^version = /{print $2; exit}' crates/session-cli/Cargo.toml)
[ -n "$version" ] || fail "no version in crates/session-cli/Cargo.toml"
TAG="${1:-v$(echo "$version" | sed -E 's/\.0$//')}"
OUT="$ROOT/build/release/$version"
TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/target}"

[ -z "$(git status --porcelain)" ] || fail "uncommitted changes: commit them first"
commit=$(git rev-parse HEAD)
remote=$(git ls-remote "https://github.com/$REPOSITORY.git" refs/heads/main | cut -f1)
if [ "$remote" != "$commit" ] && ! git merge-base --is-ancestor "$commit" "${remote:-none}" 2>/dev/null; then
  fail "HEAD (${commit:0:7}) isn't on GitHub's main (${remote:0:7}): push it first"
fi

echo "::step build"
# shellcheck disable=SC2086
rustup target add $TARGETS 2>&1 || fail "rustup couldn't add the targets"
# musl links a static binary with the linker Rust ships: no C compiler or cross toolchain.
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER=rust-lld
export CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER=rust-lld
rm -rf "$OUT"
mkdir -p "$OUT"
for target in $TARGETS; do
  echo "building $target"
  cargo build --release --locked --target "$target" --target-dir "$TARGET_DIR"
  stage=$(mktemp -d)
  cp "$TARGET_DIR/$target/release/session" LICENSE "$stage/"
  # The binary runs outside any app, so Gatekeeper never checks it; an ad-hoc signature is what arm64 needs to run.
  case "$target" in *apple-darwin) codesign --force --sign - "$stage/session" 2>/dev/null ;; esac
  COPYFILE_DISABLE=1 tar -czf "$OUT/session-$target.tar.gz" -C "$stage" session LICENSE
  rm -rf "$stage"
done

windows_host="${WINDOWS_HOST:-}"
if [ -z "$windows_host" ] && command -v utmctl >/dev/null 2>&1; then
  address=$(utmctl ip-address Windows 2>/dev/null | grep -m1 -E '^[0-9]+(\.[0-9]+){3}$' || true)
  [ -n "$address" ] && windows_host="v57@$address"
fi
windows="no Windows archives: no WINDOWS_HOST and UTM's Windows VM isn't running"
if [ -n "$windows_host" ]; then
  ssh_windows() { ssh -o BatchMode=yes -o ConnectTimeout=10 "$windows_host" "$@"; }
  ssh_windows 'exit 0' || fail "no SSH to the Windows host $windows_host"
  source_tar=$(mktemp)
  git archive --format=tar -o "$source_tar" HEAD
  # The target folder stays between releases (the build cache); the sources are replaced.
  ssh_windows 'New-Item -ItemType Directory -Force C:\rel\session | Out-Null; Get-ChildItem C:\rel\session -Force -Exclude target | Remove-Item -Recurse -Force'
  scp -q "$source_tar" "$windows_host:C:/rel/session/src.tar"
  rm -f "$source_tar"
  ssh_windows 'cd C:\rel\session; tar -xf src.tar; Remove-Item src.tar'
  for target in aarch64-pc-windows-msvc x86_64-pc-windows-msvc; do
    echo "building $target on $windows_host"
    # cmd runs cargo: PowerShell 5.1 turns a native command's stderr lines into error records.
    ssh_windows "\$env:PATH=\"\$env:USERPROFILE\\.cargo\\bin;\$env:PATH\"; cd C:\\rel\\session; cmd /c \"rustup target add $target 2>&1 && cargo build --release --locked --target $target 2>&1\"; exit \$LASTEXITCODE" ||
      fail "the $target build failed on $windows_host"
    stage=$(mktemp -d)
    scp -q "$windows_host:C:/rel/session/target/$target/release/session.exe" "$stage/session.exe"
    cp LICENSE "$stage/"
    (cd "$stage" && zip -q -X "$OUT/session-$target.zip" session.exe LICENSE)
    rm -rf "$stage"
  done
  windows="Windows built on $windows_host"
fi

built=$("$TARGET_DIR/aarch64-apple-darwin/release/session" --version)
[ "$built" = "session $version" ] || fail "the build reports '$built', not 'session $version'"
(cd "$OUT" && shasum -a 256 session-*.tar.gz $(ls session-*.zip 2>/dev/null) >SHA256SUMS)
echo "::done build"

files=""
for file in "$OUT"/session-*.tar.gz "$OUT"/session-*.zip "$OUT/SHA256SUMS"; do
  [ -f "$file" ] || continue
  files="$files${files:+,}
    {\"path\": $(json "$file")}"
  echo "::artifact package $(basename "$file" | sed -E 's/.*(darwin).*/macos/; s/.*(linux).*/linux/; s/.*(windows).*/windows/; s/SHA256SUMS/all/') $file"
done
REQUEST="$OUT/github-release.json"
cat >"$REQUEST" <<JSON
{
  "format": 1,
  "repository": "$REPOSITORY",
  "tag": $(json "$TAG"),
  "title": $(json "session ${TAG#v}"),
  "version": $(json "$version"),
  "generateNotes": true,
  "draft": false,
  "target": "$commit",
  "files": [$files
  ]
}
JSON
(cd "$OUT" && ls -l session-* && cat SHA256SUMS)
echo "session $version at ${commit:0:7}: release $TAG on $REPOSITORY, macOS and Linux; $windows"
echo "::publish github $REQUEST"
