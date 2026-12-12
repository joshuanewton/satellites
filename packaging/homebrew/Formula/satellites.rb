# Homebrew formula for Satellites: the template of the formula in the tap.
# The formula that Homebrew reads is Formula/satellites.rb in the tap repository
# joshuanewton/homebrew-tap. This copy does not install: its url and sha256 are
# placeholders, and each release fills them in there (see
# packaging/homebrew/README.md in the satellites repository). simslim is
# optional; it is not a dependency.
class Satellites < Formula
  desc "Keep a Mac responsive while many Xcode builds and iOS simulators run"
  homepage "https://github.com/joshuanewton/satellites"
  url "https://github.com/joshuanewton/satellites/releases/download/v0.1.0/satellites-0.1.0.tar.gz"
  # Set by the release: the release workflow prints this value.
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"
  license "MIT"

  depends_on :macos

  def install
    # Everything stays inside the prefix. `satellites setup` installs the
    # LaunchAgents and the config in the user's home folder, when the user runs it.
    libexec.install "bin", "scripts", "VERSION"
    (bin/"satellites").write_env_script libexec/"bin/satellites", SATELLITES_ROOT: opt_libexec
    # The pages link to each other, to the license and the policies, and to the
    # scripts (../scripts/setup). Everything that they link to is installed with
    # them, and "scripts" is a link to the installed scripts, so that every
    # link also works in the installed pages.
    doc.install "README.md", "SETUP.md", "CHANGELOG.md", "CONTRIBUTING.md", "SECURITY.md",
                "CODE_OF_CONDUCT.md", "LICENSE", "docs"
    (doc/"packaging/homebrew").install "packaging/homebrew/README.md"
    doc.install_symlink libexec/"scripts"
  end

  def caveats
    <<~EOS
      Satellites changes nothing in your home folder until you run:
        satellites status          # read-only check
        satellites setup --dry-run # what setup would do
        satellites setup           # config, and LaunchAgents (memguard in observe mode)
      After `brew upgrade satellites`, run `satellites setup` again to reload the
      LaunchAgents. They keep their modes.
      Before `brew uninstall satellites`, run `satellites undo --apply`.

      Optional, for slim simulators (third party, MIT license):
        brew install mobai-app/tap/simslim
    EOS
  end

  test do
    assert_match "satellites #{version}", shell_output("#{bin}/satellites --version")
    assert_match "Usage: satellites <command>", shell_output("#{bin}/satellites help")
    system bin/"satellites", "capped-run", "--time", "10", "--", "true"
  end
end
