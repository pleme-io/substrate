{ pkgs, defaultCrateOverrides ? { } }:
{
  internal.crates = {
    "vlib" = {
        crateName = "vlib";
        version = "0.1.0";
    };
  };
  rootCrate.build = "vlib-root-build";
  workspaceMembers.vlib.build = "vlib-member-build";
}
