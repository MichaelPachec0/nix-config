{inputs, ...}: let
  # Patch stacks live in overlays/<project>/series (+ project.toml); see
  # helpers/patch-series.nix and the patch-migrate tool.
  patchSeries = import ./patch-series.nix;
  # A module that applies the given overlay list. Works for both NixOS and
  # home-manager (standalone) since both expose `nixpkgs.overlays`.
  mkOverlayModules = overlays: {nixpkgs.overlays = overlays;};
  # Extra nixpkgs channels reachable as pkgs.stable / pkgs.unstable / ...,
  # instantiated for the host's own platform.
  channels = _final: prev: let
    prepNixpkgs = nixpkgs:
      import nixpkgs {
        config.allowUnfree = true;
        inherit (prev.stdenv.hostPlatform) system;
      };
  in {
    stable = prepNixpkgs inputs.nixpkgs-stable;
    unstable = prepNixpkgs inputs.nixpkgs;
    master = prepNixpkgs inputs.nixpkgs-master;
    legacy = prepNixpkgs inputs.nixpkgs-oldstable;
  };
  # NOTE: pkgs/emmet-ls is a WIP stub (npmDepsHash = lib.fakeHash) that does
  # not build; fall back to the nixpkgs emmet-language-server instead.
  # autotools-language-server comes from nixpkgs too (the vendored copy never
  # evaluated on current nixpkgs).
  lspServers = [inputs.nixd.overlays.default];
  vimPluginsOverlayList = let
    local = final: prev: {
      # WORKAROUND: the neotest lua package fails its tests under nixpkgs, so
      # build it with doCheck off inside neovim's lua set. Drop this override
      # when https://github.com/nvim-neotest/neotest/issues/530 is fixed.
      #
      # tree-sitter query compile patches (ON: set the flag below to false to
      # build neovim against the stock libtree-sitter). nvim compiles a
      # language's queries the first time that language is shown, and nearly
      # all of that time is ts_query__perform_analysis in lib/src/query.c.
      # Measured on tree-sitter 0.26.11 (2026-11-30), instructions to compile
      # all five query kinds nvim-treesitter ships, stock -> patched:
      # typescript 2146 M -> 837 M, cpp 3355 M -> 1103 M, javascript 1176 M
      # -> 424 M, python 762 M -> 330 M, rust 1016 M -> 436 M, nix 98 M ->
      # 63 M. Analysis results compared identical on all 1154 queries of the
      # 320 installed grammars, and the debug traces on 39 of them.
      #   1: cache the parse-table transitions of each subgraph position
      #      instead of recomputing them for every analysis state.
      #   2: skip the sorted-set search for a state that the previous search
      #      found present, as long as nothing was inserted since.
      #   3: parse-table scan: look subgraphs up through a table, and handle
      #      each action list once per state.
      # Only neovim's copy is patched (`.override`), so nothing else that
      # depends on tree-sitter is rebuilt. All three are written against
      # 0.26.11, apply in this order, and need a rebase when query.c changes.
      #
      # tree-sitter-incremental-repeat-reuse.patch (same flag) is upstream
      # tree-sitter PR #6153 (merged 2026-11-16, not in 0.26.11), rebased to
      # 0.26.11. Stock marks every node reduced by a repeat rule (`*_repeat1`)
      # fragile, because the table entry also holds the repetition SHIFT that
      # the parser skips, so an edit inside a long list re-shifts every
      # element. Measured median reparse per one-char edit, stock -> patched:
      # nixpkgs python-packages.nix 16.4 -> 0.05 ms, all-packages.nix 3.4 ->
      # 0.04 ms, maintainer-list.nix 9.3 -> 0.04 ms, 7k-line json 0.64 ->
      # 0.02 ms, 7.5k-line yaml 10.8 -> 0.06 ms; full parses unchanged.
      # Random-edit fuzz (incremental vs fresh parse, nix json lua python
      # yaml): no difference on error-free text; on text with syntax errors
      # error recovery can pick another tree, as stock also does.
      #
      # tree-sitter-changed-ranges-backport.patch (same flag) backports four
      # upstream commits to lib/src/get_changed_ranges.c: df34e2e8 and
      # b5c74b4d (perf: end-byte-only compares, deferred external token
      # lookup) and 0ee93ac8 and 4d790343 (fixes: don't trust a match partway
      # through a node, or on a rebuilt node with errors). nvim diffs old and
      # new tree after every parse, and with the repeat patch that diff was
      # most of the per-keystroke cost. Measured in nvim (LanguageTree:parse
      # after a one-char edit, median), before -> after: python-packages.nix
      # 11 -> 5.7 ms, maintainer-list.nix 7.5 -> 2.6 ms, all-packages.nix
      # 2.6 -> 1.1 ms. Changed ranges checked sound (upstream scope-sequence
      # method) on about 11k reparses in 5 languages; trees unchanged.
      # DROP WHEN nixpkgs' tree-sitter source already has the fixed code (none
      # of it is in v0.27.2, the latest release on 2026-12-01). Check the code,
      # not commit ancestry: patch releases are cherry-picks with new hashes.
      # On each nixpkgs bump, with src=$(nix eval --raw nixpkgs#tree-sitter.src):
      #   grep -c 'shift.repetition) action_count--' $src/lib/src/parser.c
      #   grep -c prev_external_subtree $src/lib/src/get_changed_ranges.c
      # First > 0: drop tree-sitter-incremental-repeat-reuse.patch (upstream
      # d3f46095). Second > 0: drop tree-sitter-changed-ranges-backport.patch
      # (upstream df34e2e8 0ee93ac8 4d790343 b5c74b4d). Both 0 on 0.26.11. If
      # only the first is > 0, the release may already carry df34e2e8 (an
      # ancestor of d3f46095), so expect to trim the changed-ranges patch.
      neovim-unwrapped = let
        enableTreeSitterQueryAnalysisPatches = true;
        base =
          if enableTreeSitterQueryAnalysisPatches
          then
            prev.neovim-unwrapped.override {
              tree-sitter = prev.tree-sitter.overrideAttrs (old: {
                patches =
                  (old.patches or [])
                  ++ (patchSeries.readSeries ../overlays/tree-sitter);
              });
            }
          else prev.neovim-unwrapped;
      in
        base.overrideAttrs (old: {
          # neovim-treesitter-injection-memo.patch: a combined injection
          # (markdown_inline html_tag, markdown html_block) makes nvim rerun
          # the injection query on every parsed tree of that language after
          # any region is parsed, so each markdown scroll rescanned all inline
          # trees seen so far. The patch keeps each injected tree's matches,
          # keyed by the TSTree object (an edit or reparse makes a new one),
          # and replays them. Root trees are not kept: they are reparsed on
          # every change, and on a 66k-line file their entry cost 26 MB of
          # Lua heap. Measured, 90 page scrolls, real UI, 0.12.6, stock ->
          # patched: LuaSnip DOC.md 0.76-0.82 -> 0.49-0.52 s, tokio
          # CHANGELOG 0.63-0.71 -> 0.33-0.40 s, snacks CHANGELOG 1.9 ->
          # 0.8-0.87 s. Injection trees and highlight captures identical to
          # stock on 4 files with edits, sync and async parsing. Not upstream
          # (neovim master 2026-12-01 still scans every tree). DROP WHEN
          # nixpkgs' runtime/lua/vim/treesitter/languagetree.lua no longer
          # sets full_scan from has_combined_injections, or the patch fails
          # to apply.
          #
          # neovim-treesitter-region-index.patch (listed after the memo patch;
          # it also applies without it): LanguageTree:is_valid() and _parse_regions() tested every
          # included region against the requested range. markdown_inline has
          # one region per paragraph, heading and table cell, so an 85k-line
          # markdown buffer walked tens of thousands of regions per call,
          # about 0.8 ms per is_valid() and 2,400 calls per 90 scrolls. The
          # patch looks candidates up in an index of region bounds sorted by
          # start; each candidate still goes through the original test.
          # Measured, 85k-line transcript-shaped markdown in the
          # cc-scrollback viewer, 90 scrolls, event-loop gaps >= 10 ms:
          # 2.8-3.5 s -> 0.56-0.63 s; normal-size files unchanged. Tree
          # state and highlight captures identical to unpatched on 16 files
          # with edits. Not upstream (neovim master 2026-12-01 still has
          # "TODO: Efficiently search for possibly intersecting regions using
          # a binary search" in is_valid). DROP WHEN that loop is gone from
          # nixpkgs' languagetree.lua, or the patch fails to apply. Check, with
          # src=$(nix eval --raw nixpkgs#neovim-unwrapped.src):
          #   grep -c 'TODO: Efficiently search for possibly intersecting' \
          #     $src/runtime/lua/vim/treesitter/languagetree.lua
          # 0 means upstream changed is_valid: read it, then drop or rebase.
          patches =
            (old.patches or [])
            ++ (patchSeries.readSeries ../overlays/neovim);
          lua = old.lua.override {
            packageOverrides = final': prev': {
              neotest = prev'.neotest.overrideAttrs (oa: {
                doCheck = false;
              });
            };
          };
        });
      # The custom vim plugins now live in flake-playground and are injected via
      # inputs.flake-playground.overlays.vimPlugins (added to the list below).
      # Only the one non-moved override remains here.
      vimPlugins =
        prev.vimPlugins
        // {
          # fidget-nvim is pinned to an older rev for compatibility; it's an
          # override of the nixpkgs plugin (not a packaged dir), so not moved.
          fidget-nvim = prev.vimPlugins.fidget-nvim.overrideAttrs (old: {
            version = "2024-02-13-master";
            src = prev.fetchFromGitHub {
              owner = "j-hui";
              repo = "fidget.nvim";
              rev = "60404ba67044c6ab01894dd5bf77bd64ea5e09aa";
              hash = "sha256-cfoz2nGX7yzDLjTitposErJpC8EVX0DBy69kFKY0jps=";
            };
          });
        };
    };
  in [
    inputs.rustaceanvim.overlays.default
    inputs.tch-nvim.overlays.default
    # custom vim plugins (nvfetcher-tracked), moved out of ../pkgs/vimPlugins.
    inputs.flake-playground.overlays.vimPlugins
    local
  ];
  wayland = final: prev: {
    nw = let
      nw = inputs.nixpkgs-wayland.packages.${prev.stdenv.hostPlatform.system};
      swayfx-unwrapped = prev.swayfx-unwrapped.overrideAttrs (old: {
        postPatch = ''
          mv sway.desktop swayfx.desktop
          substituteInPlace swayfx.desktop \
          --replace-fail \
            "Exec=sway" \
            "Exec=swayfx" \
          --replace-fail \
            "Name=Sway" \
            "Name=Swayfx"

          substituteInPlace meson.build \
          --replace-fail \
            "	'sway.desktop'," \
            "	'swayfx.desktop',"
        '';
        postInstall = ''
          mv $out/bin/sway $out/bin/swayfx
        '';
        meta.mainProgram = "swayfx";
      });
    in
      nw
      // {
        inherit swayfx-unwrapped;
        sway = prev.sway.override {inherit (nw) sway-unwrapped;};
        swayidle-test = nw.swayidle.override {systemdSupport = false;};
        swayfx = prev.swayfx.override {inherit swayfx-unwrapped;};
      };
  };

  pam_rssh = final: prev: {
    pam_rssh = prev.callPackage ../overlays/pam_rssh {};
  };
  qsGreeter = final: prev: {
    qs-greeter = prev.callPackage ../pkgs/qs-greeter {};
  };
  latest = final: prev: {
    # Hyprland's backend, patched against permanent loss of every input device
    # present at compositor start: libinput enumerates as soon as it gets its
    # seat, and if the libseat session is not active yet (VT still being handed
    # over from the greeter) logind revokes every fd and nothing re-enumerates
    # afterwards. Leaves the session with no keyboard or touchpad at all.
    # Rebased onto v0.15.1, which braced that branch and added a
    # dispatchLibinputEvents() call after the resume.
    #
    # The second patch (release the CRTC in the kernel when a connector goes
    # away, for the dock-unplug monitors-stuck-at-0x0 bug) is gone: v0.15.1
    # does it upstream in SDRMConnector::disconnect(), committing an
    # enabled = false modeset before releasing the output, and it pauses the
    # commit queue around it, which ours did not.
    aquamarine = prev.aquamarine.overrideAttrs (old: {
      patches =
        (old.patches or [])
        ++ [
          ../overlays/aquamarine-libinput-inactive-session-devices.patch
        ];
    });
    # Hyprland CORE: bumped to the v0.56.2 point release and carrying the two
    # crash patches. Overrides the TOP-LEVEL `hyprland` (not just latest.hyprland
    # below) so the compositor AND hy3 -- which builds against final.hyprland --
    # share the one binary and the plugin hash check still matches.
    #
    # nixpkgs is still on 0.56.0; we already build the compositor from source for
    # the patches, so taking the point release costs nothing extra. Both crash
    # patches re-verified against v0.56.2, and its header diff touches nothing
    # hy3 uses, so the pinned hy3 needs no source change.
    #
    # `.override` (not just `.overrideAttrs`) so the compositor links the patched
    # aquamarine above: `prev.hyprland` was instantiated against the previous
    # overlay stage, where `aquamarine` is still the stock one.
    hyprland = (prev.hyprland.override {inherit (final) aquamarine;}).overrideAttrs (old: {
      version = "0.56.2";
      src = prev.fetchFromGitHub {
        owner = "hyprwm";
        repo = "hyprland";
        fetchSubmodules = true;
        tag = "v0.56.2";
        hash = "sha256-jOcfiv+Zs2iz5oTIQcJXZ0+5MfqW0oLgGxD0cKdmXpE=";
      };
      # `hyprctl version` is fed from nixpkgs' pkgs/by-name/hy/hyprland/info.json,
      # which still describes 0.56.0 -- restate it for the bumped src, or crash
      # reports name a commit we are not running. Note the v0.56.2 tag does NOT
      # sit on the "version: bump to 0.56.2" commit (34170f65); it is one commit
      # later, on the gha inputs update, which is what the src above fetches.
      env =
        (old.env or {})
        // {
          GIT_COMMIT_HASH = "efb50993780079460b0cbed1363e2166a2de1d9f";
          GIT_COMMIT_MESSAGE = "[gha] Nix: update inputs";
          GIT_COMMIT_DATE = "2026-08-05";
          GIT_TAG = "v0.56.2";
        };
      patches =
        (old.patches or [])
        ++ [
          # Compositor SIGSEGV when the session locks while a grabbing xdg_popup
          # (a bar dropdown/menu) is open: newLock is emitted before m_locked is
          # set, so the grab is torn down with isSessionLocked() still false.
          # Still unfixed on main (SessionLock.cpp:198 is unchanged) and the
          # patch still applies there, so this one survives a future bump.
          ../overlays/hyprland-popup-sessionlock-crash.patch
          # Same crash family, different site: a screencopy
          # (ext-image-copy-capture) create_frame that lands after its output
          # was removed derefs a null monitor in CScreenshareFrame::transform.
          # Hit on every resume-with-monitor-unplugged, because the lock's
          # ScreencopyView backdrop captures per Quickshell.screens entry.
          #
          # BACKPORT ONLY: main lost this crash site incidentally in 901881c9
          # ("render: always render in normal transform", #15714), which is not
          # on the 0.56.x branch. The patch therefore does NOT apply past
          # 0.56.x -- DROP it, do not rebase it, when leaving this series.
          ../overlays/hyprland-screencopy-dead-output-crash.patch
          # Third site in that same family and the one that actually kills the
          # bar: create_source posts a FATAL protocol error when the wl_output's
          # monitor is already gone, which the client cannot avoid because the
          # request predates global_remove. Qt answers the killed connection with
          # _exit(1), so it reads as "quickshell crashed" with no core.
          # Unlike the backport above this applies to main too, so it survives a
          # bump and is upstreamable as-is.
          ../overlays/hyprland-capture-source-stale-output.patch
          # Fourth site, same resume race, and the one that survived the patch
          # above: get_lock_surface on an output whose monitor is gone returns
          # WITHOUT constructing anything, stranding the client-allocated new_id.
          # The kill lands later on that proxy's destroy, as
          # wl_display.error(0, "invalid object <id>") -- which is why fixing
          # create_source moved the crash instead of removing it. Still unfixed
          # on main as of 2026-08-20, so upstreamable rather than a backport.
          ../overlays/hyprland-session-lock-surface-stale-output.patch
          # YUV dmabufs (NV12/P010 from a hardware video decoder, e.g. Firefox
          # in HDR mode exporting P010) are bound as GL_TEXTURE_2D and Mesa does
          # the YCbCr->RGB conversion at sample time using the EGLImage's
          # colour-space hint. createEGLImage passed none, so EGL's default
          # BT.601/narrow applied to BT.2020 HDR video: a red hue skew on every
          # frame, windowed or fullscreen, with or without the monitor in HDR.
          # Sets the hint at import (guessed from bit depth: P010/P012/P016 ->
          # BT.2020, 8-bit -> BT.709) and re-imports the buffer with the matrix
          # named by the surface's image description once a surface attaches it
          # (Firefox exports HDR as 8-bit NV12 tagged BT.2020/PQ, so bit depth
          # alone picks wrong). Teaches isFormatYUV about P010/P012/P016. Same
          # gap on main as of 2026-09-05, so upstreamable as-is.
          ../overlays/hyprland-yuv-dmabuf-colorspace-hint.patch
          # Under cm_auto_hdr an HDR-capable output idles in SDR and Hyprland
          # advertises exactly that to clients (output + preferred image
          # description = sRGB, 80 cd/m2), so Firefox, mpv and everything else
          # conclude "SDR display" and never present PQ: auto-HDR can only ever
          # start from a client-side force switch (Firefox
          # gfx.color_management.hdr.force_enabled, mpv
          # --target-colorspace-hint-mode=source). Adds render:cm_auto_hdr_advertise
          # (opt-in): HDR-capable outputs advertise the HDR description they
          # would switch to. Refactors applyCMType into a reusable builder so the
          # advertised description carries the same EDID/rule luminance
          # overrides. Same gap on main as of 2026-09-05.
          ../overlays/hyprland-cm-auto-hdr-advertise.patch
          # wp_color_representation_v1 (wayland-protocols 1.49 staging, which
          # Hyprland already requires): a client names the YCbCr matrix and
          # range of its YUV buffers per surface. Feeds the YUV import hints
          # ahead of the image-description inference in the colorspace-hint
          # patch above, so full-range, BT.601 and BT.2020 content no longer
          # depend on guessing. Advertises premultiplied alpha and
          # identity/bt601/bt709/bt2020; pixel_format mismatches are logged
          # and ignored rather than killing the client. mpv already asks for
          # this protocol and logged its absence. Stacks on the yuv patch.
          ../overlays/hyprland-color-representation.patch
          # Root cause of red video from YUV-exporting clients (Firefox HDR):
          # YUV dmabufs were bound as GL_TEXTURE_2D and sampled with sampler2D,
          # but Mesa only lowers the multi-plane fetch and the YCbCr -> RGB
          # matrix for samplerExternalOES, so a non-native NV12/P010 drew as its
          # luma plane (red monochrome) and the import hints from the two
          # patches above never applied. Binds YUV as GL_TEXTURE_EXTERNAL_OES and
          # adds a USE_EXTERNAL variant of surface.frag (samplerExternalOES) so
          # the full CM/tonemap/blur pipeline runs on video too. Also stops
          # dropping external-only modifiers for YUV formats, so tiled and
          # 10-bit (P010) video buffers can be exported directly instead of
          # falling back to implicit-modifier NV12. Same gap on main as of
          # 2026-09-05.
          ../overlays/hyprland-yuv-external-sampler.patch
          # A window-rule `tag = "+foo"` was never removed once the rule stopped
          # matching: applyDynamicRule stored the effect WITH its "+" in
          # m_dynamicTags, while CTagKeeper strips the prefix and stores
          # "foo*", so removeDynamicTag("+foo") matched nothing. Visible as
          # the noglass-fullscreen tag (hyprglass_disabled) staying on every
          # window that had ever been fullscreen. Stores the bare name. Same
          # bug on main as of 2026-09-06.
          ../overlays/hyprland-dynamic-tag-prefix.patch
          # Third fullscreen mode FSMODE_FULLSCREEN_DECORATOR: full-monitor
          # coverage like FSMODE_FULLSCREEN but keeps decorations rendering, so a
          # decoration-based effect (hyprglass) survives fullscreen. Triggered
          # per-window by the `decorate_fullscreen` tag (see hyprland.nix). Same
          # gap on main as of 2026-09-09.
          ../overlays/hyprland-fullscreen-decorator-mode.patch
        ];
    });
    # xdg-desktop-portal-hyprland past its v1.4.0 tag, for 71ae1a3a
    # "screencopy: don't send bad transform information over wire"
    # (ref hyprwm/hyprland#15714): the portal used to forward the output's
    # transform verbatim, so a screencast could be handed a transform that does
    # not describe the buffer it came with. It now reports NORMAL for region
    # captures, and for output captures only keeps the transform when the frame
    # dimensions are actually swapped relative to the output.
    #
    # Deliberately paired with the 0.56.2 compositor above, which PREDATES
    # #15714 and so still renders transformed buffers. The heuristic is written
    # to straddle both (its own comment: "always fall back to new... 180 will be
    # wrong on old hl"), and on non-rotated outputs -- every monitor here -- both
    # branches yield NORMAL, so the pairing is a no-op today and correct once the
    # compositor moves past 0.56.x. Revisit if a display is ever rotated.
    #
    # The portal takes `hyprland` only to put it on the share-picker's PATH, so
    # it follows the patched compositor above with no extra wiring.
    xdg-desktop-portal-hyprland = prev.xdg-desktop-portal-hyprland.overrideAttrs (old: {
      version = "1.4.0-unstable-b653ab5";
      src = prev.fetchFromGitHub {
        owner = "hyprwm";
        repo = "xdg-desktop-portal-hyprland";
        rev = "b653ab53a435e92cc00f34771e6823bc59f2f740";
        hash = "sha256-sNIGmqZJiOM/lCWUuslV53zuk/p5sGCRcS3kHKfxQvA=";
      };
      # The packaged changelog interpolates v${version} into a releases URL,
      # which does not exist for a between-tags pin.
      meta =
        (old.meta or {})
        // {
          changelog = "https://github.com/hyprwm/xdg-desktop-portal-hyprland/compare/v1.4.0...b653ab53a435e92cc00f34771e6823bc59f2f740";
        };
      # Five separate bugs, all unfixed upstream as of b653ab53. Kept as separate
      # patches so each can be dropped on its own as it lands upstream; each
      # patch header carries the root cause.
      patches =
        (old.patches or [])
        ++ [
          # THE ONE THAT MATTERS. One EIS socket leaked per input-capture client
          # that goes away, each stranding its unread device advertisement as
          # IN-FLIGHT AF_UNIX fds, which sit below the kernel's GC threshold and
          # so are pinned until reboot. Past the per-UID budget every process on
          # the default 1024 RLIMIT_NOFILE loses fd passing, i.e. no GUI app can
          # connect to Wayland at all.
          ../overlays/xdph-input-capture-eis-fd-leak.patch
          # Slow leak, one fd per dmabuf format_table event, so it accumulates
          # over monitor hotplugs. Does not strand in-flight fds.
          ../overlays/xdph-dmabuf-format-table-fd-leak.patch
          # Error-path only: createBuffer's SHM branch abandons its fd where the
          # DMABUF branch above it closes correctly. Fixed for consistency.
          ../overlays/xdph-screencopy-shm-error-path-fd-leak.patch
          # SIGSEGV on EVERY session teardown, from wayland proxies marshalling
          # destroy requests onto an already-gone display at exit. On greetd that
          # is a core dump per login, which masks real portal crashes.
          ../overlays/xdph-exit-wayland-proxy-segv.patch
          # Whole desktop wedges: a Release without activation_id never reaches
          # the compositor, so input capture is never lifted -- no cursor, no
          # keys, compositor otherwise healthy, only a monitor hotplug clears it.
          # kdeconnectd omits that key on every Release.
          ../overlays/xdph-input-capture-release-without-activation-id.patch
        ];
    });
    # KDE Connect's share-input-devices plugin marshals SetPointerBarriers with
    # two wrong D-Bus signatures (`i` for barrier_id where the spec says `u`, and
    # `ai` for position where it says the struct `(iiii)`), so any portal that
    # validates the payload rejects EVERY barrier and the feature is silently
    # inert: crossing a screen edge never triggers input capture. Unfixed
    # upstream as of 26.04.3, and likely invisible on Plasma, whose Qt-based
    # portal demarshals leniently (UNVERIFIED, not tested there).
    #
    # Overriding the scope rather than the leaf so every consumer picks it up:
    # programs.kdeconnect (nixos/nyx/configuration.nix) defaults to
    # pkgs.kdePackages.kdeconnect-kde, and hm/home.nix services.kdeconnect
    # resolves it separately.
    kdePackages = prev.kdePackages.overrideScope (_kfinal: kprev: {
      kdeconnect-kde = kprev.kdeconnect-kde.overrideAttrs (old: {
        patches = (old.patches or []) ++ [../overlays/kdeconnect-inputcapture-barrier-type.patch];
      });
    });
    latest = {
      # nixpkgs ships Hyprland 0.56.0; the `hyprland` attr above bumps it to
      # v0.56.2 and carries the two crash patches. The old 0005 popup-coords
      # SIGSEGV patch is obsolete (fixed upstream in 0.56, #15416) and dropped.
      # nixpkgs' hyprlandPlugins.hy3 is still hl0.55.0, which will not load
      # against a 0.56 compositor, so hy3's src is pinned to the matching
      # hl0.56.0.1 release (see the hy3 attr below) with our patches re-applied.
      inherit (final) hyprland;
      # nixpkgs' hy3 is hl0.55.0; pin the src to the hl0.56.0.1 release (built
      # against final.hyprland, so the plugin hash always matches whatever that
      # attr resolves to -- 0.56.2 now) and re-apply our dispatcher patches --
      # 0004 rebased onto the 0.56 workspace API (getWorkspaceByID ->
      # State::workspaceState()->query().id().run()). hl0.56.0.1 is still hy3's
      # newest tag AND its master HEAD, and neither 0.56.1 nor 0.56.2
      # removes/renames anything it uses (0.56.2 only drops InputMethodPopup
      # internals, a WorkspaceRule member default and a PointerManager signature
      # arg), so there is nothing to resync here for the point releases.
      hy3 = (final.hyprlandPlugins.hy3.override {inherit (final) hyprland;}).overrideAttrs (old: {
        src = final.fetchFromGitHub {
          owner = "outfoxxed";
          repo = "hy3";
          rev = "42b7ed8fd9aefd3f36e5f617afd5071245c67853"; # hl0.56.0.1
          hash = "sha256-iK0vERuy5aXisDXm/bzcJP0dgaIot5MLPoVG62DjqO4=";
        };
        version = "0.56.0.1";
        patches =
          (old.patches or [])
          ++ [
            ../overlays/0001-fix-make-root-node-layout-truly-immutable-in-setLayo.patch
            # hy3:groupwith / hl.plugin.hy3.group_with -- nest the focused node
            # with its neighbour into a new group of a chosen orientation.
            ../overlays/0002-feat-hy3-groupwith-dispatcher.patch
            # hl.plugin.hy3.dump_tree(path)() -- write the active workspace's
            # node tree to <path> as JSON (structure-aware detection for
            # hy3-project; consumed instead of guessing layout from geometry).
            ../overlays/0003-feat-hy3-dump-tree-dispatcher.patch
            # dump_tree(path, ws) optional workspace id + dump_all(path) for all
            # workspaces -- lets hy3-layout `show --wk N/--wk all` read a
            # non-active workspace's tree without switching to it.
            ../overlays/0004-feat-hy3-dump-tree-workspace-scope.patch
            # hy3:ungroup [node|group] / hl.plugin.hy3.ungroup -- lift the
            # focused node out of its group (node, the default) or dissolve the
            # whole group into its parent (group). Upstream has neither:
            # makegroup's `toggle` only collapses a single-CHILD group.
            ../overlays/0005-feat-hy3-ungroup-dispatcher.patch
            # removeTarget left a window's hidden flag set when a non-visible
            # tab was floated (or moved) out of its group: nothing rendered it,
            # it got no frame callbacks, and Firefox reported its documents as
            # hidden. Clears the flag on removal; a group re-applies its own
            # on the next geometry pass. Same on hy3 master as of 2026-09-06.
            ../overlays/0006-fix-hy3-unhide-window-on-remove.patch
            # Tab-bar gradient colors: the 18 fill/border/text color options
            # register as Hyprland's native gradient type, so the Lua config can
            # pass a {colors, angle} table (or a plain rgba string, a 1-stop
            # gradient) and hy3 samples it per-pixel in tab.frag. A single color
            # renders identically to before. WIP: dominant-state render only so
            # far (cross-fade, borderangle spin, and gradient text still to land).
            ../overlays/0007-feat-hy3-tab-gradients.patch
          ];
      });
      # hyprglass: liquid-glass window decoration. NOT in nixpkgs: PR #547498
      # ("hyprlandPlugins.hyprglass: init at 0.7.0") is still open, so the
      # derivation is vendored here from that PR. When it merges, this
      # collapses to `hyprlandPlugins.hyprglass.override {inherit (final)
      # hyprland;}` with the patch kept.
      #
      # mkHyprlandPlugin builds against `hyprland`'s own stdenv, so passing
      # final.hyprland points both the headers and the toolchain at the patched
      # 0.56.2 above rather than nixpkgs' stock build. Without that the
      # plugin's ABI check rejects it at load. Same coupling hy3 above has: a
      # Hyprland patch bump rebuilds both plugins.
      #
      # The xray patch adds plugin:hyprglass:xray (default off): glass samples
      # a windowless per-monitor capture instead of the live framebuffer, so a
      # window's backdrop is the wallpaper rather than the window stack beneath
      # it and window motion stops invalidating other windows' glass. It also
      # re-enables Hyprland's pass simplification and drops live-blur damage
      # expansion whenever xray is active, since neither is needed once glass
      # no longer samples the live framebuffer. Canonical branch: feat/xray on
      # github.com/MichaelPachec0/hyprglass.
      hyprglass = final.hyprlandPlugins.mkHyprlandPlugin (finalAttrs: {
        pluginName = "hyprglass";
        version = "0.7.0";
        hyprland = final.hyprland;
        src = final.fetchFromGitHub {
          owner = "hyprnux";
          repo = "hyprglass";
          tag = "v${finalAttrs.version}";
          hash = "sha256-x/584kY+XXlU/OWKtZAFo89VtowjLXs1DiP9PC0o0Os=";
        };
        patches = [../overlays/hyprglass-xray.patch];
        installPhase = ''
          runHook preInstall
          mkdir -p $out/lib
          mv hyprglass.so "$out/lib/libhyprglass.so"
          runHook postInstall
        '';
        meta = {
          description = "Liquid-glass window decoration effect for Hyprland";
          homepage = "https://github.com/hyprnux/hyprglass";
          license = final.lib.licenses.bsd3;
          platforms = final.lib.platforms.linux;
        };
      });
      firefox-devedition-bin = inputs.firefox.packages.${prev.stdenv.hostPlatform.system}.firefox-devedition-bin.override {
        extraPolicies = {
          DisableTelemetry = true;
        };
      };
    };
  };
  # Quickshell, patched -- deliberately its OWN overlay, and listed in
  # baseDesktop rather than in `latest`.
  #
  # It used to live inside the `latest` overlay, which is only in the two
  # UNSTABLE bundles. But `pkgs.quickshell` has consumers reached from `base`:
  # pkgs/qs-greeter/default.nix puts `quickshell` in the greeter's
  # runtimeInputs, and the qsGreeter overlay is in `base`, i.e. in every bundle
  # including the stable ones. So a stable desktop host resolved a
  # `pkgs.quickshell` that had NONE of this applied -- no qt6.qt5compat, so the
  # config dies at load with `module "Qt5Compat.GraphicalEffects" is not
  # installed`, and no runtime deps on PATH for the shell's helper scripts.
  # baseDesktop is the narrowest list that covers all four desktop bundles
  # (stable/unstable x nixos/homeManager), so NixOS and home-manager now get
  # the same binary by construction rather than by which channel they are on.
  # Overlays are lazy: a host that never references quickshell builds nothing.
  quickshellPatched = final: prev: {
    # Patch Quickshell: the forked PAM subprocess frees the caller's
    # `pam_response**` out-param (a stack address) on any IPC write failure, so
    # a shell that dies while a PAM child is still blocked in pam_fprintd turns
    # into a bogus "quickshell crashed" SIGSEGV report. Unfixed upstream as of
    # 28771c7. Patched at the TOP-LEVEL `quickshell` so the raw `pkgs.quickshell`
    # uses (swayidle.nix, quickshell-lock.nix) and the HM module's own
    # overrideAttrs (features/hm/wayland/quickshell.nix) all stack on the fix.
    #
    # Second patch: a ScreencopyView created before its item is in a scene
    # latches WlBufferManager permanently (the retry guard is a never-reset
    # function-static), so no capture ever starts and no screencopy protocol is
    # bound. That is exactly the lock backdrop's per-output pool, whose
    # delegates are reparented into place only after the lock engages, so the
    # backdrop silently falls back to the wallpaper on every lock until the
    # config is reloaded. Also unfixed upstream as of 28771c7.
    quickshell = prev.quickshell.overrideAttrs (old: {
      buildInputs = (old.buildInputs or []) ++ [final.qt6.qt5compat];
      # wrapQtAppsHook applies these when wrapping bin/qs and bin/quickshell, so the
      # shell's child processes (bash -lc lib/*.sh) inherit the deps on PATH.
      qtWrapperArgs = let
        runtimeDeps = with final; [
          bash
          coreutils
          gnugrep
          gnused
          gawk
          bluez # bluetoothctl
          pipewire # pw-dump
          wireplumber # wpctl
          pulseaudio # pactl
          python3
          systemd # busctl (mpris-extra.sh)
          pbpctrl # Pixel Buds control (btinfo.sh pbp/set)
          wl-clipboard # wl-copy (network widget middle-click copy)
          networkmanager # nmcli (NetworkService)
          iproute2 # ip (NetworkService default-route lookup)
          awww # awww query (LockBackdrop reads per-output wallpaper)
        ];
      in
        (old.qtWrapperArgs or [])
        ++ ["--prefix PATH : ${prev.lib.makeBinPath runtimeDeps}"];
      patches =
        (old.patches or [])
        ++ [
          ../overlays/quickshell-pam-conversation-invalid-free.patch
          ../overlays/quickshell-screencopy-buffer-manager-latch.patch
        ];
    });
  };
  awwwPatched = final: prev: {
    awww = prev.awww.overrideAttrs (old: {
      buildInputs = (old.buildInputs or []) ++ [final.dav1d];
      cargoBuildFeatures = (old.cargoBuildFeatures or []) ++ ["avif"];
    });
  };

  baseDesktop = [
    quickshellPatched
    awwwPatched
    inputs.nix-vscode-extensions.overlays.default
    inputs.nix-your-shell.overlays.default
    inputs.rust-overlay.overlays.default
    wayland
  ];
  base = [
    channels
    inputs.flake-playground.overlays.default
    pam_rssh
    qsGreeter
  ];
  # Overlays the home-manager desktop config needs that the NixOS desktop config
  # does not apply on its own. With useGlobalPkgs = true the integrated home
  # config reuses the system pkgs, so features/nixos/home hoists these up; only
  # for desktop hosts, servers (kore) set desktop = false and never force this.
  hmIntegration =
    vimPluginsOverlayList
    ++ lspServers
    ++ [inputs.llm-agents.overlays.shared-nixpkgs];

  # One bundle set per channel. `desktopExtra` is what the unstable desktop
  # bundles add on top of the shared lists (the `latest` overlay); the stable
  # bundles add nothing.
  mkChannel = {
    desktopExtra ? [],
    nixosDesktopModules ? [],
  }: {
    hmIntegrationOverlays = hmIntegration;
    nixosServer = [(mkOverlayModules base)];
    nixosDesktop =
      [(mkOverlayModules (base ++ baseDesktop ++ desktopExtra))]
      ++ nixosDesktopModules;
    homeManagerMinmal = mkOverlayModules base;
    homeManagerDesktop = [
      (mkOverlayModules (
        base
        ++ baseDesktop
        ++ vimPluginsOverlayList
        ++ desktopExtra
        ++ [inputs.gruvbox-gtk-theme.overlays.default]
        ++ lspServers
      ))
    ];
  };
in {
  stable = mkChannel {};
  unstable = mkChannel {
    desktopExtra = [latest];
    nixosDesktopModules = [inputs.sops-nix.nixosModules.sops];
  };
}
