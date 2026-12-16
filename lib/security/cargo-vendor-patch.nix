{ lib }:
{
  withCargoVendorPatch =
    { final, name, lockPatch ? null, crates ? [ ], cratePatch ? null }:
    cargoDeps:
    final.runCommand "${cargoDeps.name}-${name}" { nativeBuildInputs = [ final.jq ]; } (''
      cp -rs ${cargoDeps} $out
      chmod -R u+w $out
      rm $out/Cargo.lock
      cp ${cargoDeps}/Cargo.lock $out/Cargo.lock
      chmod u+w $out/Cargo.lock
    '' + lib.concatMapStrings (c: ''
      rm -r $out/source-registry-0/${c}
      cp -r --no-preserve=mode ${cargoDeps}/source-registry-0/${c} $out/source-registry-0/${c}
      jq -c 'del(.files["Cargo.toml"])' ${cargoDeps}/source-registry-0/${c}/.cargo-checksum.json > $out/source-registry-0/${c}/.cargo-checksum.json
    '') crates + lib.optionalString (lockPatch != null) ''
      patch -d $out -p1 < ${lockPatch}
    '' + lib.optionalString (cratePatch != null) ''
      patch -d $out -p1 < ${cratePatch}
    '');
}
