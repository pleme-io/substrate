# A Bluefile's `tool(...)` names as packages: the one resolver behind every
# place a blue project's host tools reach a derivation (`lib.project`'s apps,
# checks and runner, an image's entrypoint tools, a vm_check, and a fleet
# repo's own bidama apps). A name is a dotted nixpkgs attribute path; a name
# with no attribute is refused by name, never dropped. `ofManifest` keeps the
# tools `tool_platforms` allows on this system.
{ pkgs, what ? "a Bluefile" }:
let
  inherit (pkgs) lib;
  platform =
    if pkgs.stdenv.isLinux then "linux"
    else if pkgs.stdenv.isDarwin then "darwin"
    else pkgs.stdenv.hostPlatform.parsed.kernel.name;
  one = t: lib.attrByPath (lib.splitString "." t)
    (throw "${what}: tool `${t}` names no attribute in nixpkgs")
    pkgs;
  onThisPlatform = m: t: !((m.tool_platforms or { }) ? ${t}) || lib.elem platform m.tool_platforms.${t};
  ofManifest = m: map one (lib.filter (onThisPlatform m) (m.tools or [ ]));
in
{
  inherit platform one ofManifest;
  resolve = map one;
  ofLock = lock: ofManifest (builtins.fromJSON (builtins.readFile lock)).manifest;
}
