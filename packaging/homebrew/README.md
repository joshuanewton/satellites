# Homebrew tap

`Formula/satellites.rb` belongs in the tap repository
`joshuanewton/homebrew-tap` (path `Formula/satellites.rb`). In this
repository it is a template: its `sha256` is a placeholder, so it cannot
install anything. After the first release is in the tap, people install and
update with:

```sh
brew install joshuanewton/tap/satellites
brew install mobai-app/tap/simslim          # optional: slim simulators
brew upgrade satellites
```

simslim is a separate, optional install. The formula does not depend on it;
its caveats and `satellites status` tell the user how to get it.

The formula installs the scripts in Homebrew's prefix (`libexec`) and one
command, `satellites`. It writes nothing outside the prefix. The LaunchAgent
plists are files in `scripts/launchd`; `satellites setup` installs them in
`~/Library/LaunchAgents` when the user runs it. The LaunchAgents point at
`$(brew --prefix)/opt/satellites/libexec`, so they keep working after an
upgrade. A user runs `satellites setup` again after an upgrade to reload
them; they keep their modes.

## Before the first release

Do these once, in order:

0. Publish only the release history. Push from a fresh clone of the release
   branch alone (`git clone --single-branch --branch <release branch> <this
   repository> <new folder>`), as `main`, never with `--all` or `--mirror`.
   Then `git ls-remote` on the public repository must list only `main` (and
   tags). Local branches with private work must never reach it.
1. Turn on **Private vulnerability reporting** (repository Settings, Security).
   SECURITY.md and the issue form link to it.
2. Protect the `main` branch (no force pushes; CI must pass).
3. Make sure the maintainer's GitHub profile shows a contact email address:
   CODE_OF_CONDUCT.md sends conduct reports there.
4. Do one real run on a Mac with real work on it, as a person, and read every
   line: `satellites setup` (memguard in observe mode), a re-run of
   `satellites setup` right after it (the LaunchAgents reload),
   `satellites job-sim run check --slim -- true`, a locked `xcodebuild test`
   of a real app (then `lsof` on the build lock's `slot1` file must show
   nothing), `satellites test-change`, `satellites cleanup` (a report), one
   `satellites cleanup delete <path> --apply` (the folder must arrive in the
   Trash, and its printed restore command must put it back),
   `satellites job-sim reap` (a report), and `satellites undo --apply` in a
   test account. For `satellites memguard --apply --once`, use a separate,
   empty state folder, so that the only registered job is the harmless one:
   `export SATELLITES_STATE_DIR=$(mktemp -d)`, then in that shell run
   `satellites capped-run -- python3 -c "import time; b = b'x' * (2 << 30); time.sleep(600)" &`
   and `MEMGUARD_LIMIT_MB=1024 satellites memguard --apply --once`. Check
   simslim's tap name, commands and options against its own README.
   Done so far (macOS 27.2, Xcode 27.2): one smoke check of the 0.1.0
   scripts on a real Mac. All 21 protected simulators were untouched. One
   slim job simulator used 2.35 GB with 76 processes. `capped-run`'s memory
   limit and time limit both fired and stopped their runs. This shows that
   the scripts work on one Mac; it measures nothing to compare. Not yet: the
   rest of this list.
5. Create the tap repository `joshuanewton/homebrew-tap`.

## How a release updates the formula

1. In this repository: set the new version in `VERSION`, and move the
   "Unreleased" lines of `CHANGELOG.md` under a heading for the version.
   Merge to `main`.
2. Tag the merge commit and push the tag:

   ```sh
   git tag v0.1.0 && git push origin v0.1.0
   ```

3. The **Release** workflow (`.github/workflows/release.yml`) runs the lint
   and the tests on macOS first. Then it checks that the tag matches `VERSION`
   and `CHANGELOG.md`, builds `satellites-<version>.tar.gz` with `git
   archive`, attaches it to a new GitHub release, and prints the `url` and
   `sha256` lines (in the log and in the run's summary). It never replaces the
   tarball of a release that exists: to fix a release, make a new version.
4. In `joshuanewton/homebrew-tap`: copy those two lines into
   `Formula/satellites.rb`. Then check it on a Mac:

   ```sh
   brew install --build-from-source ./Formula/satellites.rb
   brew test satellites
   brew audit --strict --online satellites
   ```

5. Commit and push the tap. `brew upgrade satellites` then gets the new
   version.

The release workflow needs `contents: write` only to attach the tarball to the
release. CI keeps a read-only token.
