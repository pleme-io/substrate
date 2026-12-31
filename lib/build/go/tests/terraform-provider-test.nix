# terraform-provider-test.nix — what every provider built here has, whatever its row says.
let
  lib = import <nixpkgs/lib>;
  p = import ../terraform-provider.nix { inherit lib; };
  row = {
    name = "x";
    owner = "o";
    version = "1.2.3";
    hash = "h";
    vendorHash = "v";
  };
  plain = p.providerArgs row;
  odd = p.providerArgs (
    row
    // {
      binary = "x";
      rev = "abc";
      moreRequires."golang.org/x/net" = "v9.9.9";
    }
  );
  made = p.mkTerraformProviders {
    fetchFromGitHub = a: a;
    buildGoModule = a: a // { overrideAttrs = f: a // (f a); };
  } { x = removeAttrs row [ "name" ] // { raiseModules = false; }; };
  cases = [
    { name = "every floor of the house is raised"; expr = plain.floors == p.requires && p.requires != { }; }
    { name = "x/net, x/crypto and grpc are among them"; expr =
        lib.all (m: p.requires ? ${m}) [ "golang.org/x/net" "golang.org/x/crypto" "google.golang.org/grpc" ]; }
    { name = "a row raises a floor of its own"; expr = odd.floors."golang.org/x/net" == "v9.9.9"; }
    { name = "a vendor tree in the source is dropped"; expr = lib.hasInfix "rm -rf vendor" plain.build.postPatch; }
    { name = "the scanner can read the binary (-s is not there)"; expr = !(lib.elem "-s" plain.build.ldflags); }
    { name = "source and rev follow the name and the version"; expr =
        plain.source.repo == "terraform-provider-x" && plain.source.rev == "v1.2.3" && odd.source.rev == "abc"; }
    { name = "another binary name is put right, and only then"; expr =
        lib.hasInfix "bin/x $out/bin/terraform-provider-x" odd.build.postInstall && plain.build.postInstall == ""; }
    { name = "rows become providers by their names"; expr = made.x.pname == "terraform-provider-x"; }
  ];
in
{
  passed = lib.length (lib.filter (c: c.expr) cases);
  total = lib.length cases;
  failed = map (c: c.name) (lib.filter (c: !c.expr) cases);
}
