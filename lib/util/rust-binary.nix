{
  nixpkgs,
  system,
  root,
  fenix ? null,
  binary ? null,
  package ? null,
  target ? null,
  features ? [ ],
  noDefaultFeatures ? false,
  gui ? null,
}:
let
  pkgs = import nixpkgs { inherit system; };
  lib = pkgs.lib;
  rt = import ../build/rust/rust-test-checks.nix { inherit lib; };
  guiDetect = import ../build/rust/gui-detect.nix { inherit lib; };

  r = rt.asPath root;
  manifest = lib.importTOML (r + "/Cargo.toml");
  packageName = if package == null || package == "" then null else package;
  bin =
    if binary != null && binary != "" then binary
    else if packageName != null then packageName
    else manifest.package.name;

  verdict = guiDetect.resolve { src = r; inherit packageName gui; };
  abi = if verdict.isGui then "gnu" else "musl";
  arch = lib.head (lib.splitString "-" (if target == null || target == "" then system else target));
  triple = "${arch}-unknown-linux-${abi}";
  native = triple == pkgs.stdenv.hostPlatform.config;

  targetPkgs =
    if native then pkgs
    else import nixpkgs {
      localSystem = system;
      crossSystem = { config = triple; } // lib.optionalAttrs (abi == "musl") { isStatic = true; };
    };

  toolchain =
    let f = fenix.packages.${system};
    in f.combine [ f.stable.rustc f.stable.cargo f.targets.${triple}.stable.rust-std ];

  rustPlatform =
    if fenix == null then targetPkgs.rustPlatform
    else targetPkgs.makeRustPlatform { cargo = toolchain; rustc = toolchain; };

  decl = rt.declOf r;
  found = rt.inputsIn targetPkgs.buildPackages targetPkgs r decl;

  featureList = if builtins.isList features then features else lib.filter (s: s != "") (lib.splitString " " features);

  interpreter = {
    x86_64 = "/lib64/ld-linux-x86-64.so.2";
    aarch64 = "/lib/ld-linux-aarch64.so.1";
  }.${arch};
in
rustPlatform.buildRustPackage {
  pname = bin;
  version =
    let own = manifest.package.version or null;
    in if lib.isString own then own else manifest.workspace.package.version or "0";
  src = lib.cleanSource r;
  cargoLock = {
    lockFile = r + "/Cargo.lock";
    allowBuiltinFetchGit = true;
  };
  cargoBuildFlags = [ "--bin" bin ] ++ lib.optionals (packageName != null) [ "-p" packageName ];
  buildFeatures = featureList;
  buildNoDefaultFeatures = noDefaultFeatures;
  doCheck = false;
  nativeBuildInputs = found.nativeBuildInputs ++ lib.optional (abi == "gnu") targetPkgs.buildPackages.patchelf;
  buildInputs = found.buildInputs;
  postFixup = lib.optionalString (abi == "gnu") ''
    patchelf --set-interpreter ${interpreter} --remove-rpath "$out/bin/${bin}"
  '';
  passthru = { inherit triple abi verdict bin found; };
  meta.mainProgram = bin;
}
