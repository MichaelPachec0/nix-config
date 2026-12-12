# Readers for overlays/<project>/ folders: `series` (quilt order; '#'
# comments; '#@ key: value' annotations for patch-migrate) and project.toml.
# Plain builtins, no lib, so any module can `import` it.
let
  trim = s: let
    m = builtins.match "[[:space:]]*(.*[^[:space:]])[[:space:]]*" s;
  in
    if m == null
    then ""
    else builtins.head m;
  lines = text: builtins.filter builtins.isString (builtins.split "\n" text);
  groupOf = l: builtins.match "#@[[:space:]]*group:[[:space:]]*(.*)" l;

  # [{name, groups}] in series order. A blank line drops pending annotations,
  # the same rule patch-migrate's parser uses.
  parse = dir: let
    step = acc: raw: let
      l = trim raw;
    in
      if l == ""
      then acc // {groups = [];}
      else if groupOf l != null
      then acc // {groups = acc.groups ++ groupOf l;}
      else if builtins.substring 0 1 l == "#"
      then acc
      else if builtins.match ".*[[:space:]].*" l != null
      then throw "${toString dir}/series: '${l}': a -pN strip level is not supported for a Nix-wired series"
      else
        acc
        // {
          out =
            acc.out
            ++ [
              {
                inherit (acc) groups;
                name = l;
              }
            ];
          groups = [];
        };
  in
    (builtins.foldl' step {
      groups = [];
      out = [];
    } (lines (builtins.readFile (dir + "/series")))).out;

  # `dir` must be a path literal: a string or interpolated path would copy the
  # whole folder to the store and rename every patch's store path (a rebuild).
  checkDir = dir:
    if builtins.isPath dir
    then dir
    else throw "patch-series: expected a path literal, got ${builtins.typeOf dir}";
in rec {
  readSeries = dir: map (e: checkDir dir + "/${e.name}") (parse (checkDir dir));

  readSeriesGroup = dir: group:
    map (e: checkDir dir + "/${e.name}")
    (builtins.filter (e: builtins.elem group e.groups) (parse (checkDir dir)));

  readProject = dir: builtins.fromTOML (builtins.readFile (checkDir dir + "/project.toml"));

  # Warn (never fail) when nixpkgs' version is not the one the stack was last
  # validated on: the reminder to run `patch-migrate scan <project>`.
  checkVersion = dir: version: x: let
    p = readProject dir;
    pre = builtins.head (builtins.split "\\{version}" (p.ref_template or "{version}"));
    cur = p.current;
    n = builtins.stringLength pre;
    bare =
      if builtins.substring 0 n cur == pre
      then builtins.substring n (builtins.stringLength cur) cur
      else cur;
  in
    if bare == version
    then x
    else builtins.trace "warning: overlays/${p.name}: stack validated on ${bare}, nixpkgs has ${version}; run patch-migrate scan ${p.name}" x;
}
