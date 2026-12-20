{
  inputs,
  lib,
  config,
  pkgs,
  ...
}: let
in {
  # thanatos has a discrete GPU -- opt into the heavier visual effects (full blur).
  gpu.strong.enable = true;

  # Claude sessions compile and boot VMs outside nix, so that load used to land
  # in the terminal's scope among the apps. Children inherit their cgroup, so
  # starting the session in agents.slice covers everything it runs. The cap
  # itself is in nixos/thanatos/memory.nix. Full paths, not runtimeInputs: this
  # PATH would leak into every command a session runs.
  #
  # Inside agents.slice, everything a session starts goes one level lower, into
  # agents-tools.slice, so the session stays responsive while compilers,
  # language servers, MCP servers and hooks wait. claude-exec-hook.c is an
  # LD_PRELOAD library: Bun spawns through libc execve(), and the hook moves
  # each child into the agents-tools-pool cgroup right before it runs (one
  # write to cgroup.procs, microseconds). Children get LD_PRELOAD removed and
  # inherit the cgroup. The session's own exec chain keeps one pid, passed as
  # CLAUDE_EXEC_HOOK_PID, and is left alone. If the pool is not there, children
  # stay in the session scope.
  home.packages = let
    claude = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.claude-code;
    real = "${claude}/bin/claude";
    # The test (claude-exec-hook-test.c) runs /bin/sh -c cases through the
    # built hook; a failure fails the build.
    execHook = pkgs.runCommandCC "claude-exec-hook" {} ''
      mkdir -p $out/lib
      $CC -shared -fPIC -O2 -Wall -Wextra -Werror -o $out/lib/claude-exec-hook.so ${./claude-exec-hook.c} -ldl
      $CC -O2 -Wall -Wextra -Werror -o hook-test ${./claude-exec-hook-test.c}
      ./hook-test $out/lib/claude-exec-hook.so
    '';
  in [
    (lib.hiPrio (pkgs.writeShellScriptBin "claude" ''
      uid=$(${pkgs.coreutils}/bin/id -u)
      export CLAUDE_EXEC_HOOK_CGROUP=/sys/fs/cgroup/user.slice/user-$uid.slice/user@$uid.service/agents.slice/agents-tools.slice/agents-tools-pool.service/cgroup.procs
      export CLAUDE_EXEC_HOOK_PID=$$
      if [ -n "''${LD_PRELOAD:-}" ]; then
        export CLAUDE_EXEC_HOOK_RESTORE="LD_PRELOAD=$LD_PRELOAD"
      fi
      export LD_PRELOAD=${execHook}/lib/claude-exec-hook.so''${LD_PRELOAD:+:$LD_PRELOAD}
      read -r cg </proc/self/cgroup
      case $cg in
        */agents.slice/*) exec ${real} "$@" ;;
      esac
      # No user manager here (su, early boot): run uncapped rather than fail.
      [ -S "''${XDG_RUNTIME_DIR:-/nonexistent}/systemd/private" ] || exec ${real} "$@"
      # Writeback off: a reclaimed session page stays in the zswap pool and
      # comes back in microseconds, never from disk. The session scope has no
      # cap of its own, so an incompressible page just stays resident; the
      # writeback-denied hang in memory.nix needs a cap on the same cgroup.
      exec ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect \
        -p MemoryZSwapWriteback=no \
        --slice=agents.slice --unit="claude-$$" -- ${real} "$@"
    ''))
  ];

  # TEMPORARY: forensics for the slow/failing first firefox launch after the
  # compositor starts. Shadows firefox-devedition on PATH. Set false when done.
  services.ffFirstStart.enable = false;
  services.storePreload.enable = true;

  wayland.windowManager.sway = let
    extraSessionCommands = ''

      # Needed
      export XDG_CURRENT_DESKTOP="sway";
      export WLR_DRM_NO_MODIFIERS="1";
      # export WLR_DRM_NO_ATOMIC="1";
      export NIXOS_OZONE_WL="1";

      export XDG_SESSION_TYPE="wayland";
      export QT_QPA_PLATFORM="wayland";
      # have sway handle decoration
      export QT_WAYLAND_DISABLE_WINDOWDECORATION="1";
      export _JAVA_AWT_WM_NONREPARENTING="1";

      # QT stuff technically optional unless hiDPI
      export QT_AUTO_SCREEN_SCALE_FACTOR=1;
      export QT_ENABLE_HIGHDPI_SCALING=1;
      # export QT_QPA_PLATFORM="wayland;xcb";
      # export QT_QPA_PLATFORMTHEME="gnome";

      # XDG_CURRENT_DESKTOP="sway:GNOME:Unity:"
      XDG_CURRENT_DESKTOP="sway:gnome"
      # NOTE: this is optional, want to run vulkan
      # not using for now
      # export WLR_RENDERER="vulkan,gles2";

      # MOZ env, optional
      export MOZ_ENABLE_WAYLAND="1";
      export MOZ_DBUS_REMOTE="1";

      # GTK stuff
      export GTK_USE_PORTAL="1"

      # SDL
      # export SDL_VIDEODRIVER="wayland,x11,kmsdrm,windows,directx";
      # export SDL_VIDEO_DRIVER="wayland,x11,kmsdrm,windows";
      export SDL_VIDEODRIVER="wayland";
      export SDL_VIDEO_DRIVER="wayland";

      # Display stuff
      export XCURSOR_SIZE=24
      export QT_FONT_DPI=96

      # electron
      export ELECTRON_OZONE_PLATFORM_HINT="auto";

      export CLUTTER_BACKEND="wayland";

      export ANKI_WAYLAND="1";
      export WLR_BACKEND="vulkan";
      # export MESA_LOADER_DRIVER_OVERRIDE=zink;

      # Let sway have access to your nix profile
      # source "${pkgs.nix}/etc/profile.d/nix.sh"
    '';
    sway = pkgs.nw.swayfx.override {inherit extraSessionCommands;};
  in {
    package = lib.mkForce sway;
    config = {
      output.eDP-1.scale = lib.mkForce "1.0";
      input = lib.mkForce {
        "input \"2:10:TPPS/2_Elan_TrackPoint\"" = {
          accel_profile = "flat";
          pointer_accel = "-0.3";
        };
        "2:7:SynPS/2_Synaptics_TouchPad" = {
          dwt = "enabled";
          dwtp = "enabled";
          drag_lock = "disabled";
          # tap enabled
          tap = "enabled";
          accel_profile = "flat";
          pointer_accel = "0.4";
          natural_scroll = "enabled";
        };
      };
    };
  };
  programs.kitty.font.size = lib.mkForce 7.3;
}
