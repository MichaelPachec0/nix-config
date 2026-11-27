# Home-manager module: claude-statusline, the Claude Code statusLine command
# (a native port of the Python status line script, without its interpreter
# startup cost on every refresh). Exposes the package as the module arg
# `claudeStatusline` (bin: claude-statusline). ~/.claude/settings.json stays
# a user file: point statusLine.command at the binary by hand.
# Logic: the Rust crate in this directory. The check phase runs the unit
# tests and the golden tests (tests/fixtures, outputs captured from the
# Python script), so it needs no Python. scripts/ (the differential harness
# and the vendored reference script) and target/ stay out of the source.
{
  pkgs,
  lib,
  ...
}: let
  claudeStatusline = pkgs.rustPlatform.buildRustPackage {
    pname = "claude-statusline";
    version = "0.1.0";
    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [
        ./Cargo.toml
        ./Cargo.lock
        ./src
        ./tests
      ];
    };
    cargoLock.lockFile = ./Cargo.lock;
    meta.mainProgram = "claude-statusline";
  };
in {
  _module.args.claudeStatusline = claudeStatusline;
  home.packages = [claudeStatusline];
}
