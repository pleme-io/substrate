{ pkgs, goToolchain ? null }:
let
  lib = pkgs.lib;
  buildGo = if goToolchain == null then pkgs.buildGo126Module else pkgs.buildGo126Module.override { go = goToolchain; };

  runner = buildGo {
    pname = "kind-run";
    version = "0.1.0";
    src = ./kind-run;
    vendorHash = null;
    env.CGO_ENABLED = "0";
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postInstall = ''
      wrapProgram $out/bin/kind-run --prefix PATH : ${lib.makeBinPath [ pkgs.kind pkgs.kubernetes-helm pkgs.kubectl ]}
    '';
    meta = {
      description = "Run Helm charts on a throwaway kind cluster: create, load images, install, wait, diagnose, delete";
      mainProgram = "kind-run";
    };
  };

  valuesFile = name: v:
    if builtins.isAttrs v && !(lib.isDerivation v) then pkgs.writeText "${name}-values.json" (builtins.toJSON v)
    else v;

  mkKindRun =
    {
      name,
      releases,
      images ? [ ],
      timeout ? "300s",
      nodeImage ? "",
      keep ? false,
      artifacts ? "",
    }:
    let
      config = pkgs.writeText "kind-run-${name}.json" (builtins.toJSON {
        cluster = name;
        inherit timeout nodeImage keep artifacts;
        images = map toString images;
        releases = map (r: {
          inherit (r) name;
          namespace = r.namespace or "default";
          chart = toString r.chart;
          values = lib.imap0 (i: v: toString (valuesFile "${r.name}-${toString i}" v)) (r.values or [ ]);
        }) releases;
      });
    in
    pkgs.runCommand "kind-run-${name}"
      {
        nativeBuildInputs = [ pkgs.makeWrapper ];
        passthru = { inherit config runner; };
        meta.mainProgram = "kind-run-${name}";
      }
      ''
        makeWrapper ${lib.getExe runner} $out/bin/kind-run-${name} --add-flags "--config ${config}"
      '';

  mkKindRunApp = args: {
    type = "app";
    program = lib.getExe (mkKindRun args);
  };
in
{
  inherit runner mkKindRun mkKindRunApp;
}
