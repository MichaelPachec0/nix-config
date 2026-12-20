# Hyprland compositor configuration (Lua config via home-manager configType).
#
# Keybinds come from ./common.nix via the generatedLuaBinds module arg (the
# shared sway keybindings translated through toLua). configType = "lua" makes
# home-manager serialize `settings` to ~/.config/hypr/hyprland.lua: each
# top-level settings key becomes an hl.<key>(...) call, and once the .lua
# exists Hyprland ignores hyprland.conf entirely (lua vs hyprlang is
# all-or-nothing). See the home-manager hyprland module lib.nix for the
# serializer, and the parity notes in ./common.nix (toLua).
{
  config,
  lib,
  pkgs,
  theme,
  generatedHyprglass,
  generatedLuaBinds,
  generatedSwayBinds,
  appRun,
  qsBarLaunch,
  ...
}: let
  firefox = "${lib.getExe config.programs.firefox.package}";
  inherit (lib.generators) mkLuaInline;
  luaStr = s: lib.generators.toLua {} s;

  # activate-linux watermark params -- single source of truth also consumed by
  # quickshell-lock.nix's config.json (see LockConfig.qml / LockSurface.qml).
  wm = config.quickshellLock.watermark;
  activateLinuxCmd = ''${lib.getExe pkgs.activate-linux} -t "${wm.title}" -m "${wm.message}" -x ${toString wm.width} -y ${toString wm.height} -c "${wm.color}"'';

  # hy3 dispatcher binds with no sway equivalent (appended to generatedLuaBinds).
  # Wrapped in `function() ...() end`: hl.plugin.hy3.* is nil at config-parse
  # time (registers only after the plugin loads at startup), and hl.plugin.hy3.fn
  # RETURNS a dispatcher closure that the trailing () must invoke -- without it
  # the bind is a silent no-op. Arg shapes verified against hy3 src/dispatchers.cpp.
  hy3ExtraBinds = [
    # Toggle the focused group between a tab stack and a plain split.
    {_args = ["SUPER + g" (mkLuaInline ''function() hl.plugin.hy3.change_group("toggletab")() end'')];}
    # Toggle variants of the (non-toggle) Super+b/v/x/z make_group binds: create
    # the group, or dissolve it when the focused node is the sole child of a
    # group of that layout (with 2+ windows it nests instead).
    {_args = ["SUPER + SHIFT + b" (mkLuaInline ''function() hl.plugin.hy3.make_group("h", { toggle = true })() end'')];}
    {_args = ["SUPER + SHIFT + v" (mkLuaInline ''function() hl.plugin.hy3.make_group("v", { toggle = true })() end'')];}
    {_args = ["SUPER + SHIFT + x" (mkLuaInline ''function() hl.plugin.hy3.make_group("tab", { toggle = true })() end'')];}
    {_args = ["SUPER + SHIFT + z" (mkLuaInline ''function() hl.plugin.hy3.make_group("tab", { toggle = true })() end'')];}

    # Explicit (non-toggle) force the focused window's group to tabbed / untabbed.
    {_args = ["SUPER + SHIFT + t" (mkLuaInline ''function() hl.plugin.hy3.change_group("tab")() end'')];}
    {_args = ["SUPER + SHIFT + u" (mkLuaInline ''function() hl.plugin.hy3.change_group("untab")() end'')];}
    # Toggle focus between the tiled and floating layers (default warps cursor).
    {_args = ["SUPER + CONTROL + f" (mkLuaInline ''function() hl.plugin.hy3.toggle_focus_layer()() end'')];}
    # Select all the way up (outermost group) / drop all the way back to the
    # leaf window. Shift variants of Super+a/Super+d (raise/lower one level).
    {_args = ["SUPER + SHIFT + a" (mkLuaInline ''function() hl.plugin.hy3.change_focus("top")() end'')];}
    {_args = ["SUPER + SHIFT + d" (mkLuaInline ''function() hl.plugin.hy3.change_focus("bottom")() end'')];}
    # Cycle tabs within the focused tab group (wraps around).
    {_args = ["SUPER + bracketright" (mkLuaInline ''function() hl.plugin.hy3.focus_tab({ direction = "r", wrap = true })() end'')];}
    {_args = ["SUPER + bracketleft" (mkLuaInline ''function() hl.plugin.hy3.focus_tab({ direction = "l", wrap = true })() end'')];}
    # Expand the focused node over its siblings; Shift+e resets it.
    {_args = ["SUPER + e" (mkLuaInline ''function() hl.plugin.hy3.expand("expand")() end'')];}
    {_args = ["SUPER + SHIFT + e" (mkLuaInline ''function() hl.plugin.hy3.expand("base")() end'')];}
    # Re-balance every split on the workspace back to equal (workspace scope is
    # required; group scope is a no-op in hy3 0.55 -- see ./common.nix).
    {_args = ["SUPER + SHIFT + equal" (mkLuaInline ''function() hl.plugin.hy3.equalize({ scope = "workspace" })() end'')];}

    # Move a window to the NEIGHBOUR group only, without descending into its
    # subgroups (hy3 movewindow `once`). Plain Super+Shift+hjkl (generated)
    # moves into/out of groups directionally, diving into nested groups; this
    # "once" variant keeps the move at the top level -- useful for shuffling a
    # window past a group instead of getting pulled inside it.
    {_args = ["SUPER + SHIFT + CONTROL + h" (mkLuaInline ''function() hl.plugin.hy3.move_window("l", { once = true })() end'')];}
    {_args = ["SUPER + SHIFT + CONTROL + l" (mkLuaInline ''function() hl.plugin.hy3.move_window("r", { once = true })() end'')];}
    {_args = ["SUPER + SHIFT + CONTROL + k" (mkLuaInline ''function() hl.plugin.hy3.move_window("u", { once = true })() end'')];}
    {_args = ["SUPER + SHIFT + CONTROL + j" (mkLuaInline ''function() hl.plugin.hy3.move_window("d", { once = true })() end'')];}

    # Enter the group_with submap (defined under submaps.groupwith below): wrap
    # the focused node TOGETHER with a neighbour into a NEW group. Leader sits
    # next to Super+g (toggletab) -- both are "g for group". `hl.dsp.submap` is a
    # native dispatcher (resolved at parse time), so no function() wrapper.
    {_args = ["SUPER + SHIFT + g" (mkLuaInline ''hl.dsp.submap("groupwith")'')];}

    # Space-cadet paren/brace chords. kmonad emits F13-F16 on cadet taps and
    # us_cadet (see nixos/thanatos/amd.nix) maps them to UNSHIFTED
    # parenleft/parenright/braceleft/braceright -- so these are distinct from the
    # generated Super+Shift+9/0 workspace-move binds (which carry Shift). Wired
    # as no-ops (empty Lua fn registers + consumes the chord) to reserve them.
    {_args = ["SUPER + parenleft" (mkLuaInline ''function() end'')];}
    {_args = ["SUPER + parenright" (mkLuaInline ''function() end'')];}
    {_args = ["SUPER + braceleft" (mkLuaInline ''function() end'')];}
    {_args = ["SUPER + braceright" (mkLuaInline ''function() end'')];}
  ];

  # Mouse binds -- sway's `floating_modifier $mod` equivalent (a sway setting,
  # not a keybind, so nothing in swayKeybindings translates it; defined here).
  # Super + left-drag moves the window under the cursor, Super + right-drag
  # resizes it (floating windows move/resize freely; tiled ones resize the
  # split). The Lua config manager has no `bindm`: a mouse bind is a normal bind
  # with { mouse = true; }. drag()/resize() take no args -> the interactive,
  # held-button move/resize (not a one-shot).
  mouseBinds = [
    {_args = ["SUPER + mouse:272" (mkLuaInline "hl.dsp.window.drag()") {mouse = true;}];}
    {_args = ["SUPER + mouse:273" (mkLuaInline "hl.dsp.window.resize()") {mouse = true;}];}
  ];

  # hy3 plugin setup at startup. Two constraints:
  #  - hy3's config keys (plugin:hy3:*) only register once the plugin loads, so
  #    they can't be set at config-parse time ("unknown config key").
  #  - `hyprctl keyword` is REJECTED under the Lua manager ("use eval"), so the
  #    config must be applied with hl.config, not hyprctl keyword.
  # hl.config DOES work at runtime once the keys are registered. So: load hy3
  # (async, via hyprctl plugin load) and defer hl.config to a one-shot timer
  # that fires after the load completes. general.layout = "hy3" is set in
  # settings.config below, so no re-assert is needed here.
  hy3so = "${pkgs.latest.hy3}/lib/libhy3.so";
  hy3SetupHook = mkLuaInline ''
    function()
      hl.exec_cmd("hyprctl plugin load ${hy3so}")
      hl.timer(function()
        hl.config({
          plugin = {
            hy3 = {
              tabs = {
                height = 22,
                padding = 6,
                render_text = true,
                text_center = true,
                text_font = "${theme.fonts.ui}",
                -- hy3 moved tab colors under a `colors` subtable with renamed keys
                -- (active/focused/inactive/urgent + _border/_text). The old flat
                -- col.active / col.text.active keys are unknown here, so they were
                -- silently dropped and the selected tab fell back to hy3's default
                -- light-blue fill + border. Set every visible state to a gruvbox
                -- color -- fill, 2px border, and text -- so nothing defaults. The
                -- selected tab is `active` (and `focused` while it has keyboard
                -- focus); both map to accent.
                colors = {
                  active = "rgba(${theme.palette.accent}ff)",
                  active_border = "rgba(${theme.palette.accent}ff)",
                  active_text = "rgba(${theme.palette.textOnAccent}ff)",
                  focused = "rgba(${theme.palette.accent}ff)",
                  focused_border = "rgba(${theme.palette.accent}ff)",
                  focused_text = "rgba(${theme.palette.textOnAccent}ff)",
                  inactive = "rgba(${theme.palette.bgItem}ff)",
                  inactive_border = "rgba(${theme.palette.borderInactive}ff)",
                  inactive_text = "rgba(${theme.palette.textPrimary}ff)",
                  urgent = "rgba(${theme.palette.accentRed}ff)",
                  urgent_border = "rgba(${theme.palette.accentRed}ff)",
                  urgent_text = "rgba(${theme.palette.textOnAccent}ff)",
                  locked = "rgba(${theme.palette.accentYellow}ff)",
                  locked_border = "rgba(${theme.palette.accentYellow}ff)",
                  locked_text = "rgba(${theme.palette.textOnAccent}ff)",
                  -- active tab on a non-focused monitor: dark like inactive but
                  -- ringed in accent so it still reads as "active over there".
                  active_alt_monitor = "rgba(${theme.palette.bgItem}ff)",
                  active_alt_monitor_border = "rgba(${theme.palette.accent}ff)",
                  active_alt_monitor_text = "rgba(${theme.palette.textPrimary}ff)",
                },
              },
              autotile = { enable = true, ephemeral_groups = true },
            },
          },
        })
      end, { type = "oneshot", timeout = 1000 })
    end
  '';

  # exec-once -> a single hl.on("hyprland.start", ...) handler.
  #
  # Every entry is fronted by app-run (./app-run.nix) so it lands in its own
  # systemd scope instead of the compositor's cgroup. Two slices are used:
  #   -s b  background-graphical.slice -- the shell and the watermark overlay.
  #         They are session furniture, not apps; keeping them out of
  #         app-graphical.slice means a blanket `systemctl --user stop
  #         app-graphical.slice` (or an oomd sweep of it) does not take the bar
  #         down with the browser.
  #   (default a)  app-graphical.slice -- the actual applications.
  # The Hyprland window-rule prefix has to stay in FRONT of the wrapper:
  # Hyprland strips "[...]" off the exec string itself and hands the remainder
  # to /bin/sh, so the rule applies to whatever window eventually appears.
  autostartHook = mkLuaInline ''
    function()
      -- Not app-run directly: qs-bar-launch (./hypr-wl-debug.nix) is the same
      -- launch plus one conditional, so the Wayland-debug session entry can
      -- start the shell under WAYLAND_DEBUG=client without a second config.
      hl.exec_cmd("${qsBarLaunch}/bin/qs-bar-launch")
      ${lib.optionalString wm.enable ''hl.exec_cmd(${luaStr "${appRun}/bin/app-run -s b -a activate-linux ${activateLinuxCmd}"})''}
      hl.exec_cmd("[workspace special:magic silent] ${appRun}/bin/app-run keepassxc")
      hl.exec_cmd("[workspace special:magic silent] ${appRun}/bin/app-run Windscribe")
      -- The binary is "Telegram", capital T (/run/current-system/sw/bin/Telegram);
      -- the old lowercase "telegram" here was never on PATH, so this autostart
      -- has been silently doing nothing.
      hl.exec_cmd("[workspace 3 silent] ${appRun}/bin/app-run Telegram")
    end
  '';
  # hl.exec_cmd(${luaStr "[workspace 2 silent] ${firefox}"})
  # hl.exec_cmd(${luaStr "[workspace 3 silent] ${firefox} --private-window google.com"})
  # hl.exec_cmd("[workspace 3 silent] legcord")

  # hl.env("KEY", "VALUE") -- split "KEY,VALUE" (value may itself contain commas,
  # e.g. GDK_BACKEND,wayland,x11).
  toEnv = e: let
    p = lib.splitString "," e;
  in {
    _args = [(lib.head p) (lib.concatStringsSep "," (lib.tail p))];
  };
  envPairs = lib.mapAttrsToList (k: v: "${k},${v}");

  # ---- session environment -------------------------------------------------
  # Hyprland's `env` only ever reached the compositor's own children, which was
  # every app back when Hyprland fork()ed them directly. Once launches go
  # through the uwsm runner (see ./app-run.nix) that stops being true: a scope
  # started by systemd inherits the SYSTEMD USER MANAGER's environment, not the
  # compositor's. Verified against the live manager -- NIXOS_OZONE_WL and
  # EDITOR were there (they arrive via home.sessionVariables -> ~/.profile,
  # which uwsm's prepare-env sources), but MOZ_ENABLE_WAYLAND, GDK_BACKEND,
  # QT_QPA_PLATFORM, SDL_VIDEODRIVER, CLUTTER_BACKEND, _JAVA_AWT_WM_NONREPARENTING
  # and TERMINAL were NOT. Wrapping launches without fixing this would have
  # quietly dropped Firefox onto XWayland and un-fixed the Java grey-window
  # workaround.
  #
  # So the values live here once and are emitted twice:
  #   - as hl.env(...) below, for a Hyprland started WITHOUT uwsm; and
  #   - as ~/.config/uwsm/env-hyprland, which uwsm's prepare-env sources from
  #     $XDG_CONFIG_HOME/uwsm/env-<lowercased desktop name> before the
  #     compositor starts, so the manager, the compositor and every app scope
  #     all agree.
  # The uwsm file is strictly the better of the two: it is applied before
  # compositor startup, whereas hl.env only lands at config-parse time.
  sessionEnv = {
    NIXOS_OZONE_WL = "1";
    MOZ_ENABLE_WAYLAND = "1";
    QT_WAYLAND_DISABLE_WINDOWDECORATION = "1";
    EDITOR = "vim";
    _JAVA_AWT_WM_NONREPARENTING = "1";
    QT_AUTO_SCREEN_SCALE_FACTOR = "1";
    QT_ENABLE_HIGHDPI_SCALING = "1";
    SDL_VIDEO_DRIVER = "wayland";
    XCURSOR_SIZE = "24";
    QT_FONT_DPI = "96";
    GDK_BACKEND = "wayland,x11";
    QT_QPA_PLATFORM = "wayland;xcb";
    SDL_VIDEODRIVER = "wayland";
    CLUTTER_BACKEND = "wayland";
    TERMINAL = "kitty";
  };

  # Compositor-scoped only, and NOT written to the uwsm env file: uwsm's
  # prepare-env exports the three XDG_* ones itself from the session's
  # DesktopNames, and re-declaring them in an env file that is sourced
  # afterwards would just be a chance to disagree with it.
  #
  # AQ_NO_MODIFIERS stays UNSET on purpose. The old "1" (a 2023 wlroots
  # carry-over) made aquamarine render every monitor into LINEAR buffers:
  # 75-95% GPU on video, and with direct scanout the client format flapped
  # XR30 <-> AB30 each frame (black screen). Renoir handles modifiers fine.
  compositorEnv = {
    XDG_CURRENT_DESKTOP = "Hyprland";
    XDG_SESSION_DESKTOP = "Hyprland";
    XDG_SESSION_TYPE = "wayland";
  };

  # A resize-submap bind: hl.bind("<key>", <dispatcher>, <opts>).
  submapBind = key: dispatcher: opts: {
    _args = ["${key}" (mkLuaInline dispatcher)] ++ lib.optional (opts != {}) opts;
  };

  # ---- Keybind cheatsheet (Super+/) -------------------------------------
  # Rendered with rofi (-dmenu, so it inherits the launcher theme; Esc closes,
  # type to filter). The "Core" rows are DERIVED from generatedSwayBinds -- the
  # same single source the binds themselves come from (common.nix) -- so the
  # sheet can't drift; the hyprland-only hy3 binds and the submaps are curated
  # below. Pure reference: selecting a row does nothing. chDescribe mirrors
  # common.nix's toLuaAction classification, humanised for display.
  chPrettyMods = {
    Mod4 = "Super";
    shift = "Shift";
    Shift = "Shift";
    SHIFT = "Shift";
    alt = "Alt";
    Alt = "Alt";
    ALT = "Alt";
    control = "Ctrl";
    Control = "Ctrl";
    CONTROL = "Ctrl";
    ctrl = "Ctrl";
    Ctrl = "Ctrl";
  };
  chPrettyKeys = {
    minus = "-";
    equal = "=";
    bracketleft = "[";
    bracketright = "]";
    slash = "/";
  };
  chCombo = combo: let
    parts = lib.splitString "+" combo;
    key = lib.last parts;
    mods = lib.init parts;
  in
    lib.concatStringsSep "+" ((map (m: chPrettyMods.${m} or m) mods) ++ [(chPrettyKeys.${key} or key)]);
  chPad = n: s: let
    len = lib.stringLength s;
  in
    s
    + lib.concatStrings (lib.genList (_: " ") (
      if n > len
      then n - len
      else 0
    ));
  chRow = key: desc: "${chPad 24 key}${desc}";
  # Drop the app-run wrapper (and any -s/-a flags) from a bind's command before
  # describing it: the sheet should read "kitty", not the store path of the
  # uwsm launcher that fronts it. See ./app-run.nix.
  chStripAppRun = toks:
    if toks == [] || !(lib.hasSuffix "/app-run" (builtins.head toks))
    then toks
    else let
      dropFlags = ts:
        if builtins.length ts >= 2 && builtins.elem (builtins.head ts) ["-s" "-a"]
        then dropFlags (builtins.tail (builtins.tail ts))
        else ts;
    in
      dropFlags (builtins.tail toks);
  chDescribe = cmd:
    if lib.hasInfix "grim" cmd
    then "Screenshot region"
    else if lib.hasInfix "swaynag" cmd
    then "Exit session (prompt)"
    else if lib.hasPrefix "exec " cmd
    then
      (let
        toks = chStripAppRun (lib.splitString " " (lib.removePrefix "exec " cmd));
      in
        builtins.baseNameOf (builtins.head toks)
        + lib.optionalString (builtins.length toks > 1) " ${lib.concatStringsSep " " (builtins.tail toks)}")
    else if cmd == "kill"
    then "Close focused (group-aware)"
    else if cmd == "reload"
    then "Reload config"
    else if cmd == "focus parent"
    then "Focus parent group"
    else if cmd == "focus child"
    then "Focus child node"
    else if lib.hasPrefix "focus " cmd
    then "Focus ${lib.removePrefix "focus " cmd}"
    else if lib.hasPrefix "workspace number " cmd
    then "Workspace ${lib.removePrefix "workspace number " cmd}"
    else if lib.hasPrefix "move container to workspace number " cmd
    then "Move to workspace ${lib.removePrefix "move container to workspace number " cmd}"
    else if cmd == "move scratchpad"
    then "Move to scratchpad"
    else if lib.hasPrefix "move " cmd
    then "Move ${lib.removePrefix "move " cmd}"
    else if cmd == "floating toggle"
    then "Toggle floating"
    else if cmd == "fullscreen toggle"
    then "Toggle fullscreen"
    else if cmd == "scratchpad show"
    then "Show scratchpad"
    else if cmd == "splith"
    then "Split: new horizontal group"
    else if cmd == "splitv"
    then "Split: new vertical group"
    else if cmd == "layout toggle split"
    then "Toggle split orientation"
    else if cmd == "layout stacking"
    then "Tabbed group"
    else if cmd == "layout tabbed"
    then "Tabbed group"
    else if cmd == "mode 'resize'"
    then "Resize mode"
    else cmd;
  chCoreRows = lib.mapAttrsToList (k: v: chRow (chCombo k) (chDescribe v)) generatedSwayBinds;
  cheatText = lib.concatStringsSep "\n" (
    ["KEYBINDS   --   type to filter, Esc to close" "" "-- Core (window manager) --"]
    ++ chCoreRows
    ++ [
      ""
      "-- hy3 groups / focus --"
      (chRow "Super+g" "Toggle tab <-> split")
      (chRow "Super+Shift+b / +v" "Make h / v group (toggle)")
      (chRow "Super+Shift+x / +z" "Make tab group (toggle)")
      (chRow "Super+Shift+t / +u" "Force tab / untab")
      (chRow "Super+a / Super+d" "Focus raise / lower a level")
      (chRow "Super+Shift+a / +d" "Focus outermost / leaf")
      (chRow "Super+e / Shift+e" "Expand focused / reset")
      (chRow "Super+[ / Super+]" "Cycle tab left / right")
      (chRow "Super+Ctrl+f" "Toggle tiled/floating focus")
      (chRow "Super+Shift+=" "Equalize workspace splits")
      (chRow "Super+Shift+Ctrl+hjkl" "Move past neighbour (once)")
      ""
    ]
    ++ (submapCheatRows "group_with submap (Super+Shift+g)" "groupwith")
    ++ [""]
    ++ (submapCheatRows "resize submap (Super+r)" "resize")
    ++ [
      ""
      "-- scratchpad --"
      (chRow "Super+=" "Pull scratchpad window here")
      ""
      "-- help --"
      (chRow "Super+/" "This cheatsheet")
    ]
  );
  cheatFile = pkgs.writeText "keybinds-cheatsheet.txt" cheatText;
  # Bare `rofi` (not pkgs.rofi) so it uses the same themed rofi as `menu`.
  cheatsheetScript = pkgs.writeShellScriptBin "keybind-cheatsheet" ''
    exec rofi -dmenu -i -no-custom -p "keybinds" -mesg "Esc to close" < ${cheatFile}
  '';
  # Fronted by app-run for the same reason Super+Space is (common.nix): rofi is
  # a GUI surface the compositor forks, so unwrapped it accumulates in the
  # compositor's cgroup. The stdin redirect lives inside the script, so wrapping
  # at the bind is enough. Store path rather than a bare name because the
  # compositor evaluates this string; the cheatsheet's own "Super+/" row is
  # hand-written (chRow), so it never shows the wrapper.
  cheatBind = {_args = ["SUPER + slash" (mkLuaInline ''hl.dsp.exec_cmd("${appRun}/bin/app-run ${cheatsheetScript}/bin/keybind-cheatsheet")'')];};

  # Submap hint data -- SINGLE SOURCE for both the mode pill's hover popup
  # (emitted as JSON below, read by lib/HyprSubmapService.qml) and the Super+/
  # cheatsheet's submap rows (derived via submapCheatRows). icon is a FontAwesome
  # codepoint as a hex string so this source stays ASCII; the bar renders it with
  # String.fromCharCode(parseInt(icon, 16)).
  submapHints = {
    resize = {
      icon = "f424"; # fa up-right-and-down-left-from-center
      label = "RESIZE";
      keys = [
        {
          k = "hjkl";
          d = "Resize";
        }
        {
          k = "Shift+hjkl";
          d = "Nudge / move";
        }
        {
          k = "r";
          d = "Equalize workspace";
        }
        {
          k = "Esc / Return";
          d = "Exit";
        }
      ];
    };
    groupwith = {
      icon = "f247"; # fa object-group
      label = "GROUP";
      keys = [
        {
          k = "hjkl";
          d = "Group w/ neighbour -> vertical";
        }
        {
          k = "Shift+hjkl";
          d = "Group w/ neighbour -> tabbed";
        }
        {
          k = "Ctrl+hjkl";
          d = "Group w/ neighbour -> horizontal";
        }
        {
          k = "d";
          d = "Ungroup this window only";
        }
        {
          k = "Shift+d";
          d = "Dissolve group (children move up)";
        }
        {
          k = "Esc / Return";
          d = "Cancel";
        }
      ];
    };
  };
  # Cheatsheet rows for a submap, derived from submapHints (no drift with the pill).
  submapCheatRows = header: name:
    ["-- ${header} --"]
    ++ map (e: chRow "  ${e.k}" e.d) submapHints.${name}.keys;

  # ---- hy3-project: open a project layout on the active workspace ----------
  # Builds T[H[a,{T[b],T[c]}]] -- two kitty shells (cwd=PATH) + a browser; a
  # re-run appends another unit as a sibling root tab (generalises to N).
  # writeShellApplication enforces runtimeInputs on PATH, sets -euo pipefail,
  # and runs shellcheck at build. The standalone hy3-project.sh is read in
  # verbatim (shebang stripped; its bash ${...} are data, not Nix interpolation)
  # and the default browser is injected as an absolute path. runtimeInputs pin
  # only what the script itself runs; kitty/rofi/the browser are launched by the
  # compositor/session (rofi stays the themed one resolved from PATH, and
  # --browser overrides the injected default).
  hy3ProjectScript = pkgs.writeShellApplication {
    name = "hy3-project";
    runtimeInputs = [pkgs.jq pkgs.coreutils pkgs.findutils pkgs.latest.hyprland];
    text = ''
      HY3_PROJECT_DEFAULT_BROWSER=${lib.escapeShellArg firefox}
      export HY3_PROJECT_DEFAULT_BROWSER
      ${lib.concatStringsSep "\n" (lib.tail (lib.splitString "\n" (builtins.readFile ./hy3-project.sh)))}
    '';
  };
  hy3ProjectBind = {_args = ["SUPER + SHIFT + P" (mkLuaInline ''hl.dsp.exec_cmd("${hy3ProjectScript}/bin/hy3-project --pick")'')];};

  # Quickshell Hub toggle. The `global` dispatch fires the GlobalShortcut the
  # shell registers as "quickshell:hubToggle" (quickshell/task-bar/shell.qml).
  # SUPER + Right Alt (Alt_R). NOTE: binding a modifier keysym while another mod
  # is held can be flaky in Hyprland, and Alt_R is ISO_Level3_Shift (AltGr) on
  # some layouts -- if it doesn't fire, rebind to a normal key or use Alt_R's
  # actual keysym for this layout.
  hubBind = {_args = ["SUPER + Alt_R" (mkLuaInline ''hl.dsp.global("quickshell:hubToggle")'')];};

  # ---- hy3-layout: compile the hy3 notation to/from a live layout -----------
  # `hy3-layout build '<notation>'` constructs the layout live; `show` prints the
  # active (or --wk N / --wk all) workspace as notation; --visualize prints an
  # ASCII tree. stdlib-only Python -- only hyprctl is shelled out to (kitty/the
  # browser are launched by the compositor via hl.exec_cmd, so _launch_string
  # fronts them with app-run to get them out of the compositor's cgroup, the
  # same way hy3-project.sh does). Wrapped via
  # writeShellApplication (python3 on the .py) rather than writePython3Bin to
  # skip the build-time flake8 gate.
  hy3LayoutScript = pkgs.writeShellApplication {
    name = "hy3-layout";
    runtimeInputs = [pkgs.python3 pkgs.latest.hyprland];
    text = ''exec python3 -P ${./hy3_layout.py} "$@"'';
  };
  # NOTE: no keybind yet (deferred). hy3-layout is on PATH via home.packages. To
  # add one later, mirror hy3ProjectBind and append it to the `bind = ...` list
  # -- e.g. a non-destructive "show current layout" notification:
  #   hl.dsp.exec_cmd("sh -c 'notify-send hy3-layout \"$(hy3-layout show --visualize)\"'")
  # or a rofi notation picker that pipes the choice into `hy3-layout build`.

  # hy3-layout-tui: Textual TUI over the engine. Needs the third-party `textual`
  # dep (so python3.withPackages, not the stdlib wrapper) and all four modules
  # importable together -- assemble them into one store dir and run the entry
  # from there so `import hy3_layout*` resolves via sys.path[0].
  hy3LayoutTuiSrc = pkgs.runCommand "hy3-layout-tui-src" {} ''
    mkdir -p "$out"
    cp ${./hy3_layout.py}           "$out/hy3_layout.py"
    cp ${./hy3_layout_apps.py}      "$out/hy3_layout_apps.py"
    cp ${./hy3_layout_tui_model.py} "$out/hy3_layout_tui_model.py"
    cp ${./hy3_layout_tui.py}       "$out/hy3_layout_tui.py"
  '';
  hy3LayoutTuiPython = pkgs.python3.withPackages (ps: [ps.textual]);
  hy3LayoutTuiScript = pkgs.writeShellApplication {
    name = "hy3-layout-tui";
    runtimeInputs = [hy3LayoutTuiPython pkgs.latest.hyprland];
    text = ''exec python3 ${hy3LayoutTuiSrc}/hy3_layout_tui.py "$@"'';
  };

  # scratchpad-cycle: sway-style cycling scratchpad (special:magic). Super+-
  # (rebound below) reveals the next parked window and hides the previous, one
  # at a time; Super+Shift+- (rebound below) runs `send` (force-float + park the
  # focused window); Super+= runs `pull`. Fast path: hand the command to the
  # resident guard's FIFO (no python startup). Fallback: a one-shot python run
  # when the daemon isn't up (stdlib; request socket via hypr_ipc on PYTHONPATH,
  # notify-send for the empty toast). Pure rotation logic in scratchpad_cycle_test.py.
  hyprIpc = import ./hypr-ipc-py.nix {inherit pkgs;};
  scratchpadCycleScript = pkgs.writeShellApplication {
    name = "scratchpad-cycle";
    runtimeInputs = [pkgs.python3 pkgs.libnotify pkgs.coreutils];
    text = ''
      # No-arg invocation means `cycle` (matches the one-shot default).
      [ "$#" -gt 0 ] || set -- cycle
      # Resident fast path: one line to the guard's command FIFO, no python
      # startup. `timeout` guards a stale FIFO (daemon down, no reader).
      fifo="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/hypr-scratchpad.cmd"
      if [ -p "$fifo" ] && printf '%s\n' "$*" | timeout 0.25 tee "$fifo" >/dev/null; then
        exit 0
      fi
      # Fallback: one-shot run when the daemon isn't up.
      export PYTHONPATH=${hyprIpc}''${PYTHONPATH:+:$PYTHONPATH}
      exec python3 -P ${./scratchpad_cycle.py} "$@"
    '';
  };
in {
  config = {
    # xray on: glass samples a windowless capture instead of the live
    # framebuffer, so stacked windows stop invalidating each other's glass.
    # The option defaults to false in hyprglass.nix (matching the plugin's
    # own default, since xray changes what the effect shows); this config is
    # where the look is defined, so it opts in here.
    hyprglass.xray = true;

    # Off. Hyprland core already drops every decoration, glass included, for
    # a true FSMODE_FULLSCREEN window (Renderer.cpp decoration gate), so the
    # hyprglass_disabled tag saves nothing there. Worse, the tag would also
    # kill glass on FSMODE_FULLSCREEN_DECORATOR windows (local patch
    # overlays/hyprland-fullscreen-decorator-mode.patch), whose whole point is
    # glass in full-monitor fullscreen. kitty and firefox opt into that mode
    # through the decorate_fullscreen tag (window rules below).
    hyprglass.disableOnFullscreen = false;

    # `keybind-cheatsheet` on PATH so it's runnable from a terminal too (the
    # Super+/ bind invokes it by store path regardless).
    home.packages = [cheatsheetScript hy3ProjectScript hy3LayoutScript hy3LayoutTuiScript scratchpadCycleScript];

    # Submap hint data for the bar's mode pill. Emitted OUTSIDE ~/.config/quickshell
    # (that dir is a repo symlink); read by lib/HyprSubmapService.qml via FileView.
    xdg.configFile."quickshell-modes/hints.json".text = builtins.toJSON submapHints;

    # The uwsm half of sessionEnv (see the let block). uwsm's prepare-env
    # sources $XDG_CONFIG_HOME/uwsm/env-<desktop> -- lowercased XDG_CURRENT_DESKTOP,
    # so "env-hyprland" -- as a POSIX shell fragment, before starting the
    # compositor, and exports the result into the systemd user manager. That is
    # what puts these in the environment of every app scope; the
    # compositor inherits them too, so this is the earlier and broader of the
    # two paths. Values are escapeShellArg'd because several contain shell
    # metacharacters (QT_QPA_PLATFORM=wayland;xcb).
    xdg.configFile."uwsm/env-hyprland".text =
      ''
        # Generated by home-manager (features/hm/wayland/hyprland.nix).
        # Sourced by uwsm's prepare-env; keep it POSIX sh.
      ''
      + lib.concatMapStrings
      (k: "export ${k}=${lib.escapeShellArg sessionEnv.${k}}\n")
      (lib.attrNames sessionEnv);

    # Keep floating windows that drift on resize pinned in place. Windscribe
    # (Qt, empty app_id) shoves its own window up when the Locations panel
    # expands and never restores it -- Hyprland has no declarative fix, so the
    # keeper daemon (./hypr-window-keeper.nix) re-centers it. Pairs with the
    # scratch-windscribe window_rule below (float + special:magic); the rule
    # parks it, the keeper handles position while it's out of the pad.
    services.hyprWindowKeeper = {
      enable = true;
      rules = [
        {
          match = {title = "^Windscribe$";};
          position = "center";
        }
      ];
    };

    # Re-arrange layer surfaces (wallpaper, bar) after a monitor is unplugged.
    # Hyprland core migrates them to a surviving monitor but skips the arrange
    # pass, stranding them at the dead monitor's origin -- the daemon
    # (./hypr-monitor-arrange.nix) runs `hyprctl reload` on `monitorremoved`.
    services.hyprMonitorArrange.enable = true;

    # Keep the scratchpad (special:magic) float-only: evict a member that is
    # un-floated, and float a tiled window moved into the pad. Daemon:
    # ./hypr-scratchpad-guard.nix. Pairs with the float-forcing send/pull binds.
    services.hyprScratchpadGuard.enable = true;

    # Release keys the kernel wrongly believes are held: the i8042 matrix drops
    # RELEASE scancodes when many keys go down at once, and since
    # disable_while_typing gates touchpads but not pointing sticks, the symptom
    # is a dead touchpad with a working trackpoint. A daemon rather than a
    # keybind on purpose -- a stuck trigger key never re-fires (libinput drops
    # kernel autorepeat) and a stuck modifier makes every bind misfire.
    services.fixStuckKeys.enable = true;

    wayland = {
      windowManager.hyprland = {
        enable = true;
        package = pkgs.latest.hyprland;
        configType = "lua";

        # hy3 (i3/sway-style manual tiling, from nixpkgs' hyprlandPlugins,
        # ABI-matched to pkgs.latest.hyprland) is loaded + configured via the
        # hy3SetupHook start hook below, NOT home-manager's `plugins` -- the
        # plugin's config keys must be applied in the same ordered command as
        # the load (see hy3SetupHook). pkgs.latest.hy3 stays in the closure via
        # the hy3so path reference.
        systemd.enable = false;
        xwayland.enable = true;

        # nwg-displays hand-off. The GUI writes ~/.config/hypr/monitors.lua as a
        # series of hl.monitor() calls. home-manager appends `extraConfig`
        # verbatim AFTER the generated body -- including the settings.monitor
        # baseline below -- so sourcing monitors.lua here lets nwg-displays
        # override the declarative layout for any connected output (later
        # hl.monitor() wins per output). On a machine where the file does not
        # exist yet, pcall falls back silently to the nix baseline. `require`
        # (not dofile) mirrors the loader the hyprland module itself uses for
        # extraLuaFiles; the package.loaded reset forces re-exec on `hyprctl
        # reload` in case the Lua state is reused. When you settle on a layout,
        # copy monitors.lua's values back into settings.monitor to re-baseline.
        extraConfig = ''
          package.path = package.path .. ";${config.xdg.configHome}/hypr/?.lua"
          package.loaded["monitors"] = nil
          pcall(require, "monitors")
        '';

        settings = {
          # hl.config({...}) -- all "variable"-style settings nest under one key.
          config = {
            general = {
              layout = "hy3";
              gaps_in = 2;
              gaps_out = 4;
              border_size = 3;
              resize_on_border = false;
              allow_tearing = false;
              # Three-stop gruvbox gradient. The window.active hook below
              # re-sends the same table with a random angle on each focus.
              "col.active_border" = mkLuaInline ''
                {
                  colors = {
                    "rgba(${theme.palette.accentYellow}ff)",
                    "rgba(${theme.palette.accentOrange}ff)",
                    "rgba(${theme.palette.accentRed}ff)"
                  },
                  angle = 30
                }'';
              "col.inactive_border" = "rgba(${theme.palette.borderInactive}aa)";
            };

            decoration = {
              rounding = 8;
              active_opacity = 1.0;
              inactive_opacity = 0.95;
              dim_inactive = true;
              dim_strength = 0.25;
              dim_around = 0.6;

              blur = {
                enabled = true;
                # size bumped 5 -> 8 for a stronger frosted-glass look behind the
                # quickshell bar. Blur strength is global in Hyprland (layerrule
                # only toggles blur on/off, no per-layer size), so this also
                # deepens window/popup blur.
                size = 2;
                # Heavy blur (4 passes + xray) only on strong-GPU hosts (thanatos);
                # everything else falls back to a lighter 3-pass, no-xray blur.
                passes =
                  if config.gpu.strong.enable
                  then 3
                  else 2;
                new_optimizations = true;
                xray = true;
                popups = false;
                vibrancy = 0.35;
                vibrancy_darkness = 0.4;
                brightness = 0.75;
                contrast = 1.5;
              };

              shadow = {
                enabled = true;
                range = 40;
                render_power = 3;
                color = "rgba(${theme.palette.black}ff)"; # active: stronger
                color_inactive = "rgba(${theme.palette.bgMain}22)"; # inactive: recede
              };
            };

            # Hyprland's own logging, UNCONDITIONALLY on.
            #
            # This used to be gated on HYPR_WL_DEBUG so only the Wayland-debug
            # session paid for it. That gate cost two investigations. When the
            # compositor posts a protocol error and destroys the quickshell
            # client, the ONLY compositor-side record is Hyprland's own log
            # line naming the interface -- and with logging off, hyprland.log
            # is 99.8% aquamarine chatter (measured 2026-08-16: 11021 of 11043
            # lines; the 22 Hyprland lines were all emitted before this option
            # was parsed). So a death in the normal session cannot be
            # attributed at all, and the flag is latched at startup:
            # `hyprctl eval 'hl.config({debug = {disable_logs = false}})'`
            # reports success, getoption then reads false, and no new lines
            # appear. Verified by adding and removing an output and counting.
            #
            # The cost is nothing like WAYLAND_DEBUG's line per request and
            # event -- this is a few thousand lines over a session, and
            # hyprland.log already lives in the runtime dir and dies with it.
            # Paying that always is a far better trade than losing the next
            # incident, which is what happened on 2026-08-16.
            debug = {
              disable_logs = false;
            };

            misc = {
              disable_hyprland_logo = true;
              animate_manual_resizes = true;
              enable_swallow = false; # keep GUI apps in their own window; don't hide the launching terminal
              # Let a relaunched Quickshell re-acquire (then release) a stranded
              # ext-session-lock -- the escape hatch's recovery path
              # (lock-escape / QS_LOCK_ESCAPE). See quickshell-lock.nix.
              allow_session_lock_restore = true;
              # 3: VRR only for fullscreen windows with video/game content type.
              vrr = 3;
            };

            render = {
              cm_enabled = true;
              # Flip an HDR-capable output (KTC, VG259QM) to HDR only while a
              # fullscreen client presents PQ/HLG; SDR desktop otherwise.
              cm_auto_hdr = 2;
              # Local patch (overlays/hyprland-cm-auto-hdr-advertise.patch): let
              # those outputs tell clients they are HDR while idling in SDR, so
              # Firefox/mpv detect an HDR display and trigger the flip without
              # their force-source switches (gfx.color_management.hdr.force_enabled,
              # --target-colorspace-hint-mode=source).
              cm_auto_hdr_advertise = true;
              cm_sdr_eotf = "gamma22";
              # 2: direct scanout only for fullscreen game/video content.
              direct_scanout = 2;
              new_render_scheduling = false;
            };

            group = {
              # Teal dropped (spec 12.2): group node border now uses the Gruvbox
              # accent. hy3 draws its own tab bar (colored in hy3SetupHook), so the
              # native groupbar greys below are inert under hy3 but kept
              # seam-derived for consistency if the layout ever changes.
              "col.border_active" = "rgba(${theme.palette.accent}ee)";
              groupbar = {
                "col.inactive" = "rgba(${theme.palette.bgItem}ff)";
                "col.active" = "rgba(${theme.palette.accent}ff)";
              };
            };

            input = {
              # Cadet paren/brace: kmonad emits F13-16 on the space-cadet taps and
              # the cadet:parens XKB option (nixos/thanatos/amd.nix cadetXkbDir)
              # maps them to UNSHIFTED paren/brace, so Super+( is distinct from
              # Super+Shift+9. Must be an option, not a layout -- inet(evdev)
              # claims FK13-24 in the layout slot and would clobber it.
              kb_layout = "us";
              kb_options = "cadet:parens";
              # repeat_delay 400: ordinary typing holds some keys 150-310ms
              # (measured from a kanata --trace of a bad session: 354 keys, max
              # *letter* hold 311ms -- S/C/A all ~310ms mid-word). Wayland
              # client-side key-repeat fires the instant a hold crosses
              # repeat_delay, so the old 200 turned those normal long-ish presses
              # into duplicate chars (the "stuck key" bug). 400 sits above the
              # hold tail, so repeat only fires on deliberate holds. Proven NOT a
              # kanata/compositor/scheduling issue -- kanata emits in ~0.3ms and
              # the Hyprland IPC loop answers in ~0.1ms; the release is on time,
              # the press was just long enough to legitimately trigger repeat.
              repeat_rate = 40;
              repeat_delay = 400;
              # accel_profile is global in Hyprland; "adaptive" is the libinput
              # default, so the mouse is unaffected -- this mirrors sway.
              accel_profile = "adaptive";
              # Touchpad parity with sway's type:touchpad block.
              touchpad = {
                natural_scroll = true;
                disable_while_typing = true;
                # disable tap to click, too many false positives
                tap_to_click = false;
                drag_lock = false;
              };
            };

            # hl.config animations only toggles `enabled`; the curves and
            # per-leaf animations are separate hl.curve / hl.animation calls
            # (settings.curve / settings.animation below).
            animations.enabled = true;
            experimental = {
              wp_cm_1_2 = true;
            };
          };

          # hl.curve(name, {...}) -- bezier curves referenced by the animations.
          curve = [
            {
              _args = [
                "md3_standard"
                {
                  type = "bezier";
                  points = [[0.2 0.0] [0.0 1.0]];
                }
              ];
            }
            {
              _args = [
                "md3_decel"
                {
                  type = "bezier";
                  points = [[0.05 0.7] [0.1 1.0]];
                }
              ];
            }
            {
              _args = [
                "md3_accel"
                {
                  type = "bezier";
                  points = [[0.3 0.0] [0.8 0.15]];
                }
              ];
            }
            {
              _args = [
                "linear"
                {
                  type = "bezier";
                  points = [[1 1] [1 1]];
                }
              ];
            }
          ];

          # hl.animation({...}) -- per-leaf animations (lua leaf names, verified
          # via --verify-config; "leaf" replaces the hyprlang animation name,
          # "speed" the duration, "style" the trailing style).
          animation = [
            {
              leaf = "windows";
              enabled = true;
              speed = 3;
              bezier = "md3_standard";
              style = "popin 85%";
            }
            {
              leaf = "windowsIn";
              enabled = true;
              speed = 3;
              bezier = "md3_decel";
              style = "popin 85%";
            }
            {
              leaf = "windowsOut";
              enabled = true;
              speed = 3;
              bezier = "md3_accel";
              style = "popin 85%";
            }
            {
              leaf = "windowsMove";
              enabled = true;
              speed = 3;
              bezier = "md3_standard";
              style = "slide";
            }
            {
              leaf = "fade";
              enabled = true;
              speed = 2;
              bezier = "md3_standard";
            }
            {
              leaf = "workspaces";
              enabled = true;
              speed = 3;
              bezier = "md3_decel";
              style = "slidefade 15%";
            }
            # WIP, off: border colour cross-fade and borderangle spin. With
            # these on the random-angle hook below rotates the gradient into
            # place instead of snapping it. Enable once the hy3 tab gradient
            # spin lands, so both use the same borderangle leaf.
            # {
            #   leaf = "border";
            #   enabled = true;
            #   speed = 1;
            #   bezier = "linear";
            # }
            # {
            #   leaf = "borderangle";
            #   enabled = true;
            #   speed = 100;
            #   bezier = "linear";
            #   style = "loop";
            # }
          ];

          # hl.env("KEY", "VALUE") -- see sessionEnv / compositorEnv above.
          # This list is the NON-uwsm path only; the same values reach
          # uwsm-launched apps through ~/.config/uwsm/env-hyprland.
          env = map toEnv (envPairs (compositorEnv // sessionEnv));

          # hl.monitor({...}) -- the sway desc rules split into fields.
          monitor = [
            # Left to right: VG279 | VG259QM | KTC | eDP, all top-aligned.
            {
              # Internal panel (EDID reports Lenovo 0x40A9; the old rule named
              # "LG Display 0x0676" and no longer matched, so eDP fell to the
              # catch-all auto placement).
              output = "desc:Lenovo Group Limited 0x40A9";
              mode = "1920x1080@60";
              position = "6400x0";
              scale = 1.0;
            }
            {
              # KTC native max is 2560x1440@165, but all outputs share one
              # Renoir DCN 2.1 display budget; the kernel rejects an over-budget
              # mix with EINVAL and Hyprland falls back to 59.95. Measured
              # 2026-10-07 (KTC on its own DP cable, VG279 on the dock, eDP on,
              # modifier/DCC swapchains): VG279 144 + VG259QM 120 + KTC 144 fits,
              # 10-bit included. VG259QM at 144 is what breaks it: KTC then falls
              # to 60 unless VG279 drops to ~85. @165 did not fit at all, not
              # even with VG279 at 640x480@60. These rates are the best mix
              # with every output >=120.
              output = "desc:Shenzhen KTC Technology Group H27S17 0x00000001";
              mode = "2560x1440@144";
              position = "3840x0";
              scale = 1.0;
              bitdepth = 10;
              # -1: report no HDR support, so cm_auto_hdr never flips this output.
              supports_hdr = -1;
            }
            {
              # VG279 native panel max is 1920x1080@144 (over the dock MST link).
              # Fits at 144 only while VG259QM stays at 120; see the KTC rule.
              output = "desc:ASUSTek COMPUTER INC VG279 K5LMQS018158";
              mode = "1920x1080@144";
              position = "0x0";
              scale = 1.0;
            }
            {
              # VG259QM is on the laptop's native HDMI (not the dock). Its panel
              # does 1920x1080@240, but it shares the DCN budget with the other
              # externals: at 144 (325 MHz) it pushes KTC down to 60. 120 (VIC
              # 63, 297 MHz) leaves room for KTC and VG279 at 144 (measured
              # 2026-10-07; 10-bit holds). Before 2026-09-20 it ran 240 with the
              # others at 144, so the budget shrank with that day's switch to
              # modifier/DCC swapchains or that day's flake update (unsplit).
              output = "desc:ASUSTek COMPUTER INC VG259QM S1LMQS002054";
              mode = "1920x1080@120";
              position = "1920x0";
              scale = 1.0;
              bitdepth = 10;
              # -1: report no HDR support, so cm_auto_hdr never flips this output.
              supports_hdr = -1;
            }
            {
              output = "";
              mode = "preferred";
              position = "auto";
              scale = 1;
            }
          ];

          # hl.gesture({...}) -- 3-finger horizontal swipe to switch workspaces.
          gesture = [
            {
              fingers = 3;
              direction = "horizontal";
              action = "workspace";
            }
          ];

          # hl.device({...}) -- PS4 controller touchpad override (parity with
          # sway's 1356:2508 rule). Hyprland matches by lowercased, hyphenated
          # libinput name; verify with `hyprctl devices` (a wrong name no-ops).
          device = [
            {
              name = "sony-interactive-entertainment-wireless-controller-touchpad";
              disable_while_typing = false;
              tap_to_click = true;
            }
          ];

          # hl.bind(...) -- generated from swayKeybindings (toLua) + hy3 extras
          # + the Super+/ cheatsheet bind.
          # Super+- normally maps (via toLua) to toggle_special("magic"); drop
          # that generated bind and rebind Super+- to the cycling scratchpad.
          # Super+Shift+- is likewise filtered out of the generated binds and
          # rebound to `send` (force-float + park). Super+Ctrl+- resets (send the
          # pulled-out member back to the pad); Super+= runs `pull` (extract the
          # focused member onto the current workspace).
          bind =
            (builtins.filter (b: let
              k = builtins.elemAt b._args 0;
            in
              k
              != "SUPER + minus"
              && k != "SUPER + SHIFT + minus"
              && k != "SUPER + SHIFT + f")
            generatedLuaBinds)
            ++ hy3ExtraBinds
            ++ mouseBinds
            ++ [
              {_args = ["SUPER + minus" (mkLuaInline ''hl.dsp.exec_cmd("${scratchpadCycleScript}/bin/scratchpad-cycle")'')];}
              {_args = ["SUPER + SHIFT + minus" (mkLuaInline ''hl.dsp.exec_cmd("${scratchpadCycleScript}/bin/scratchpad-cycle send")'')];}
              {_args = ["SUPER + CONTROL + minus" (mkLuaInline ''hl.dsp.exec_cmd("${scratchpadCycleScript}/bin/scratchpad-cycle reset")'')];}
              {_args = ["SUPER + equal" (mkLuaInline ''hl.dsp.exec_cmd("${scratchpadCycleScript}/bin/scratchpad-cycle pull")'')];}
              # Super+Shift+f: "floating toggle" is filtered out above and rebound
              # here to `toggle-float` -- it toggles floating like before AND, when
              # that un-floats a pad member, evicts it. Hyprland emits no socket2
              # event on float changes, so the guard cannot do this; the keybind must.
              {_args = ["SUPER + SHIFT + f" (mkLuaInline ''hl.dsp.exec_cmd("${scratchpadCycleScript}/bin/scratchpad-cycle toggle-float")'')];}
              cheatBind
              hy3ProjectBind
              hubBind
              # Escape hatch for a stuck XDG InputCapture session, which sends
              # every pointer and key event to the capturing client over libei:
              # no cursor, nothing reaches any window, compositor otherwise
              # fine. kdeconnectd's share-input-devices plugin strands one on
              # every Release (see the xdph release-without-activation-id
              # patch), and the only other way out is a monitor hotplug.
              #
              # allow_input_capture is REQUIRED: KeybindManager skips every
              # bind during a capture unless it opts in, so without the flag
              # this bind is dead exactly when it is needed.
              {
                _args = [
                  "SUPER + CONTROL + ALT + i"
                  (mkLuaInline ''hl.dsp.release_input_capture()'')
                  {allow_input_capture = true;}
                ];
              }
            ]
            # Dev escape hatch: recover a stranded/crashed session lock. LOCKED
            # bind (locked=true) so it fires WHILE the ext-session-lock holds
            # input -- a plain bind is suppressed under lock. Gated by the same
            # failOpenOnCrash flag as the watchdog (quickshell-lock.nix); dropped
            # at v2. `lock-escape` is on PATH via that module.
            ++ lib.optional config.quickshellLock.failOpenOnCrash {
              _args = [
                "SUPER + CONTROL + ALT + u"
                (mkLuaInline ''hl.dsp.exec_cmd("lock-escape")'')
                {locked = true;}
              ];
            };

          # hl.on("hyprland.start", function() ... end). hy3 setup runs first
          # (load + config), then the autostart apps, then hyprglass (a
          # decoration plugin with no dependency on either, so last is the
          # safe slot). The lib.optional gate is what keeps a disabled host
          # clean: the hook string is never forced, so the store-path
          # interpolation never happens and the plugin never enters the
          # closure. The same laziness scopes pkgs.latest.hy3.
          on =
            [
              {_args = ["hyprland.start" hy3SetupHook];}
              {_args = ["hyprland.start" autostartHook];}
              # Seed the RNG once at startup. Without a seed math.random()
              # replays the same sequence each boot, so the "random" angles
              # repeat run to run.
              {_args = ["hyprland.start" (mkLuaInline ''function() math.randomseed(os.time()) end'')];}
              # Random active-border gradient angle on each focus change.
              # col.active_border is one gradient VALUE, not merged fields, so
              # the whole table (colors + angle) goes each time; {angle=...}
              # alone would wipe the colors. The border snaps to the new angle
              # until the borderangle animation (WIP block above) is enabled.
              {
                _args = [
                  "window.active"
                  (mkLuaInline ''
                    function()
                      hl.config({
                        general = {
                          ["col.active_border"] = {
                            colors = {
                              "rgba(${theme.palette.accentYellow}ff)",
                              "rgba(${theme.palette.accentOrange}ff)",
                              "rgba(${theme.palette.accentRed}ff)"
                            },
                            angle = math.random(0, 359)
                          }
                        }
                      })
                    end
                  '')
                ];
              }
            ]
            ++ lib.optional config.hyprglass.enable
            {_args = ["hyprland.start" generatedHyprglass.setupHook];};

          # hl.window_rule({...}) -- parity with sway's floating.criteria, the
          # Firefox-share nofocus, and the opacity/blur for_window rules (#3).
          #
          # CAVEAT: `match.class` is Hyprland's class, which differs from sway's
          # X11 `class` for Wayland-native apps. These strings are a faithful
          # port of the sway values; verify each against `hyprctl clients -j`
          # with the app open and adjust as needed (a wrong match just no-ops).
          #
          # NOT ported (no Hyprland equivalent): sway's window_role (pop-up,
          # bubble, task_dialog, Preferences) and window_type (dialog, menu)
          # float criteria -- Hyprland has no role/type match.
          window_rule =
            [
              # -- Floating (title) --
              {
                name = "float-ff-share";
                match = {title = "Firefox.*Sharing Indicator";};
                float = true;
                no_focus = true;
              }
              {
                name = "float-pip";
                match = {title = "Picture-in-Picture";};
                float = true;
              }
              {
                name = "float-ff-dropdown";
                match = {title = "Dropdown";};
                float = true;
              }
              {
                name = "float-ff-about";
                match = {title = "^About.*[Ff]irefox.*$";};
                float = true;
              }
              {
                name = "float-complete-install";
                match = {title = "^Complete Installation$";};
                float = true;
              }
              {
                name = "float-steam-news";
                match = {title = "^Steam - News";};
                float = true;
              }
              {
                name = "float-steam-update";
                match = {title = "^Steam - Update";};
                float = true;
              }
              {
                name = "float-steam-selfupd";
                match = {title = "^Steam - Self Updater$";};
                float = true;
              }
              {
                name = "float-steam-guard";
                match = {title = "^Steam Guard";};
                float = true;
              }
              {
                name = "float-zoom";
                match = {title = "^zoom$";};
                float = true;
              }

              # -- Floating (class / app_id -> Hyprland class) --
              {
                name = "float-keepassxc";
                match = {class = "^org.keepassxc.KeePassXC$";};
                center = true;
                float = true;
                size = "800 600";
                workspace = "special:magic"; # park in the cycling scratchpad
              }
              {
                name = "float-mpv";
                match = {class = "^Mpv$";};
                float = true;
              }
              {
                name = "float-pavucontrol";
                match = {class = "[Pp]avucontrol";};
                float = true;
              }
              {
                name = "float-launcher";
                match = {class = "launcher";};
                float = true;
              }
              {
                name = "float-nm-editor";
                match = {class = "^nm-connection-editor$";};
                float = true;
              }
              {
                name = "float-ibus";
                match = {class = "Ibus-ui-gtk3";};
                float = true;
              }
              {
                name = "float-pinentry";
                match = {class = "Pinentry";};
                float = true;
              }
              {
                name = "float-force-float";
                match = {class = ".*force_float.*";};
                float = true;
              }
              {
                name = "float-zenity";
                match = {class = "zenity";};
                float = true;
              }
              {
                name = "float-floating-update";
                match = {class = "floating_update";};
                float = true;
              }
              # Windscribe VPN mini-window + scratchpad. Matched by TITLE --
              # Windscribe is a Qt app that sets no Wayland app_id (empty class),
              # so a class rule never fires; title is the only reliable key.
              # Fixed 350x240 mini-window, no border/rounding, tearing on; floated
              # so it never tiles when cycled onto a workspace, and parked in the
              # cycling scratchpad (special:magic). Centering while it's out of the
              # pad is handled live by hypr-window-keeper -- Windscribe shoves its
              # own window up when the Locations panel expands, and app-driven
              # resizes emit no rule event. Opacity 1.0 lives in the
              # opacity-exceptions block below (must beat opacity-all).
              {
                name = "scratch-windscribe";
                match = {title = "^Windscribe$";};
                float = true;
                size = "350 240";
                min_size = "1 1";
                border_size = 0;
                rounding = 0;
                immediate = true;
                workspace = "special:magic";
              }

              # -- Floating (Anki child windows: class + title) --
              {
                name = "float-anki-profiles";
                match = {
                  class = "Anki";
                  title = "Profiles";
                };
                float = true;
              }
              {
                name = "float-anki-add";
                match = {
                  class = "Anki";
                  title = "Add";
                };
                float = true;
              }
              {
                name = "float-anki-browse";
                match = {
                  class = "Anki";
                  title = "^Browse.*";
                };
                float = true;
              }

              # -- Opacity (sway "for_window opacity set"). The global 0.9 mirrors
              # sway's translucency; drop it if you prefer opaque windows on
              # Hyprland (the decoration block above keeps active/inactive at 1.0).
              # Per-app 1.0 exceptions must follow the global rule to override
              # it: the generated colorCritical rules below splice in AFTER this
              # entry, never at the head of the list.
              {
                name = "opacity-all";
                match = {class = ".*";};
                opacity = "0.9 0.9";
              }
            ]
            # colorCritical (hyprglass.nix): apps whose colour fidelity must not
            # be touched. One six-entry list expands to opacity 1.0, no_blur and
            # a hyprglass_disabled tag per app, replacing the hand-written
            # opacity-*/noblur-* rules that used to live here so the three
            # families cannot drift apart. Emitted on every host (the tag is
            # inert without the plugin) so nyx and thanatos keep identical rule
            # lists.
            ++ generatedHyprglass.colorCriticalRules
            # glassOptOut (hyprglass.nix): windows expensive or pointless to
            # glass (opaque full-motion content): noglass tag only, opacity
            # and blur untouched. Includes the fullscreen rule (gated on
            # hyprglass.disableOnFullscreen): a fullscreen window is the
            # largest possible sampling area with all of its glass occluded,
            # the worst cost-to-benefit ratio the plugin can hit, and it is
            # also what catches games whose class cannot be enumerated.
            ++ generatedHyprglass.glassOptOutRules
            # hyprglass.apps (hyprglass.nix): per-app opacity / preset / theme /
            # mask / glass / videoRect, one rule or tag per field. The opacity
            # entries rely on splicing in after opacity-all above.
            ++ generatedHyprglass.appRules
            # decorate_fullscreen tag: the local FSMODE_FULLSCREEN_DECORATOR
            # patch (overlays/hyprland-fullscreen-decorator-mode.patch) turns a
            # fullscreen request on a tagged window into the decorator mode:
            # full-monitor coverage, but decorations (the glass backing) keep
            # rendering, no border, no rounding, still composited. The tag is
            # unconditional; the upgrade happens only when the window goes
            # fullscreen. hyprglass.disableOnFullscreen is off above for the
            # same reason.
            ++ [
              {
                name = "kitty-decorate-fullscreen";
                match = {class = "kitty";};
                tag = "+decorate_fullscreen";
              }
              {
                name = "firefox-decorate-fullscreen";
                match = {class = "firefox-dev.*";};
                tag = "+decorate_fullscreen";
              }
            ];

          # hl.layer_rule({...}) -- frost the bar. blur enables wallpaper blur
          # behind the bar layer; ignore_alpha 0.5 restricts it to pixels with
          # alpha >= 0.5, so the >=0.64-alpha frosted pills blur while the
          # transparent gaps (and ghost pill interiors) show sharp wallpaper.
          # Scoped to the bar's namespace (Taskbar.qml sets
          # WlrLayershell.namespace = "quickshell:bar") so popups/toasts
          # (namespace "quickshell") are unaffected.
          layer_rule = [
            {
              name = "blur-quickshell-bar";
              match = {namespace = "quickshell:bar";};
              blur = true;
              ignore_alpha = 0.5;
            }
          ];

          # hy3 plugin config (tabs look + autotile) is applied at startup by
          # hy3SetupHook (see the let block) -- it can't be set via hl.config at
          # parse time because hy3's keys only register once the plugin loads.
        };

        systemd.variables = ["--all"];

        # Resize submap -- parity with sway's `resize` mode (structured Lua form
        # via hl.define_submap). common.nix's toLua maps Super+r to
        # `hl.dsp.submap("resize")`; this defines that submap. vim hjkl resizes,
        # Shift+hjkl nudges (relative move, floating-friendly), `r` equalizes the
        # workspace, and Escape / Return / Super+r exit. `binde` (repeating) ->
        # the { repeating = true } opt.
        submaps.resize.settings.bind = [
          (submapBind "h" "hl.dsp.window.resize({ x = -10, y = 0, relative = true })" {repeating = true;})
          (submapBind "l" "hl.dsp.window.resize({ x = 10, y = 0, relative = true })" {repeating = true;})
          (submapBind "k" "hl.dsp.window.resize({ x = 0, y = -10, relative = true })" {repeating = true;})
          (submapBind "j" "hl.dsp.window.resize({ x = 0, y = 10, relative = true })" {repeating = true;})
          (submapBind "SHIFT + h" "hl.dsp.window.move({ x = -10, y = 0, relative = true })" {repeating = true;})
          (submapBind "SHIFT + l" "hl.dsp.window.move({ x = 10, y = 0, relative = true })" {repeating = true;})
          (submapBind "SHIFT + k" "hl.dsp.window.move({ x = 0, y = -10, relative = true })" {repeating = true;})
          (submapBind "SHIFT + j" "hl.dsp.window.move({ x = 0, y = 10, relative = true })" {repeating = true;})
          # `r` equalizes the whole workspace back to 50/50 (stays in the submap).
          (submapBind "r" ''function() hl.plugin.hy3.equalize({ scope = "workspace" })() end'' {})
          # Exits.
          (submapBind "escape" "hl.dsp.submap(\"reset\")" {})
          (submapBind "return" "hl.dsp.submap(\"reset\")" {})
          (submapBind "SUPER + r" "hl.dsp.submap(\"reset\")" {})
        ];

        # group_with submap (hy3 0002 patch) -- entered via Super+Shift+g. Wraps
        # the focused node TOGETHER with its neighbour in <dir> into a NEW group,
        # adding one nesting level. This is the retrofit make_group (wraps one
        # node) and movewindow (flattens into an existing group) can't do.
        # Direction = vim hjkl; the new group's layout is chosen by modifier:
        #   bare h/j/k/l    -> vertical  (stack the pair)
        #   SHIFT  h/j/k/l  -> tabbed    (tab the pair together)
        #   CONTROL h/j/k/l -> horizontal (side-by-side, nested as a unit)
        # `d` / `SHIFT d` are the inverse (hy3 0005 patch): ungroup just the
        # focused node, or dissolve the whole group.
        # Each bind performs the group then exits the submap; Escape/Return and
        # the Super+Shift+g leader also exit. Waybar's hyprland/submap module
        # surfaces "groupwith mode" while active (parity with sway's resize mode).
        # Invocation: hy3 fns return a Lua CLOSURE, so group_with(...) is called
        # with a trailing (). The submap reset is an hl.dsp dispatcher OBJECT,
        # which CANNOT be called directly ("dispatcher objects cannot be called
        # directly; use hl.dispatch(dispatcher)") -- so it goes through
        # hl.dispatch(), NOT a trailing (). Arg shapes (dir, layout) verified
        # live against the patched plugin (see hy3-groupwith memory note).
        submaps.groupwith.settings.bind = let
          gw = dir: layout: ''function() hl.plugin.hy3.group_with("${dir}", "${layout}")(); hl.dispatch(hl.dsp.submap("reset")) end'';
        in [
          # Vertical (bare).
          (submapBind "h" (gw "l" "v") {})
          (submapBind "j" (gw "d" "v") {})
          (submapBind "k" (gw "u" "v") {})
          (submapBind "l" (gw "r" "v") {})
          # Tabbed (Shift).
          (submapBind "SHIFT + h" (gw "l" "tab") {})
          (submapBind "SHIFT + j" (gw "d" "tab") {})
          (submapBind "SHIFT + k" (gw "u" "tab") {})
          (submapBind "SHIFT + l" (gw "r" "tab") {})
          # Horizontal (Control).
          (submapBind "CONTROL + h" (gw "l" "h") {})
          (submapBind "CONTROL + j" (gw "d" "h") {})
          (submapBind "CONTROL + k" (gw "u" "h") {})
          (submapBind "CONTROL + l" (gw "r" "h") {})
          # Ungroup: the inverse of the group binds above (hy3 0005 patch).
          #   d       -> lift ONLY the focused node out of its group; the group
          #              and its remaining children survive one level down --
          #              ((a - b - c) | d) focused on a becomes ((b - c) | a | d).
          #   Shift+d -> dissolve the WHOLE group; every child takes the group's
          #              slot in the parent -- ((a - b) | c) becomes (a | b | c).
          # Neither is expressible upstream: make_group's `toggle` only collapses
          # a group that is already down to a SINGLE child.
          # A group sitting directly on the workspace has no level above it (the
          # hy3 root node holds exactly one child, drawn at full size), so there
          # `d` first wraps the group in a split of its pre-tab orientation --
          # tabs(a,b,c) focused on a becomes (tabs(b,c) | a) -- and Shift+d just
          # untabs in place. Both are no-ops on a plain top-level split.
          (submapBind "d" ''function() hl.plugin.hy3.ungroup("node")(); hl.dispatch(hl.dsp.submap("reset")) end'' {})
          (submapBind "SHIFT + d" ''function() hl.plugin.hy3.ungroup("group")(); hl.dispatch(hl.dsp.submap("reset")) end'' {})
          # Exits.
          (submapBind "escape" "hl.dsp.submap(\"reset\")" {})
          (submapBind "return" "hl.dsp.submap(\"reset\")" {})
          (submapBind "SUPER + SHIFT + g" "hl.dsp.submap(\"reset\")" {})
        ];
      };
    };
  };
}
