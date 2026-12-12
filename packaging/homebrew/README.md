# Homebrew tap

The formula that Homebrew installs is in the tap repository
`joshuanewton/homebrew-tap` (path `Formula/satellites.rb`). The copy in this
folder is a template: its `sha256` is a placeholder, so it cannot install
anything. People install and update with:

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

## How a release updates the formula

1. In this repository, set the new version in `VERSION` and move the
   "Unreleased" lines of `CHANGELOG.md` under a heading for the version. Run
   the tests once with `SATELLITES_MAINTAINER_CHECK=1`, so that the privacy
   scan also checks the email addresses of the commits. Merge to `main`.
2. Tag the merge commit and push the tag:

   ```sh
   git tag "v$(cat VERSION)" && git push origin "v$(cat VERSION)"
   ```

3. The **Release** workflow (`.github/workflows/release.yml`) runs the lint
   and the tests on macOS first. Then it checks that the tag matches `VERSION`
   and `CHANGELOG.md`, builds `satellites-<version>.tar.gz` with `git
   archive`, attaches it to a new GitHub release, and prints the `url` and
   `sha256` lines (in the log and in the run's summary). It never replaces the
   tarball of a release that exists: to fix a release, make a new version.
4. In `joshuanewton/homebrew-tap`, copy those two lines into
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
