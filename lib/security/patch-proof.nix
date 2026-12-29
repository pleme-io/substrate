{ pkgs
, records ? (import ./patch-records.nix { inherit (pkgs) lib; }).cpython-3-13
}:
let
  inherit (pkgs) lib;
  inherit (import ./patch-records.nix { inherit lib; }) patchOf;

  carriedBy = interpreter:
    let applied = map toString (interpreter.patches or [ ]);
    in lib.filter (r: lib.elem "${patchOf pkgs.fetchpatch r}" applied) records;

  probe = { interpreter, records }:
    pkgs.runCommand "${interpreter.name}-patch-proof" { nativeBuildInputs = [ pkgs.jq pkgs.openssl ]; } ''
      export HOME=$TMPDIR PROBE_TLS=$TMPDIR/tls
      mkdir -p $PROBE_TLS $out && touch entries
      openssl req -x509 -newkey rsa:2048 -nodes -days 36500 -subj /CN=other.example -addext subjectAltName=DNS:other.example -keyout $PROBE_TLS/key.pem -out $PROBE_TLS/cert.pem 2> tls.log || { cat tls.log; exit 1; }
      version=$(${interpreter.interpreter} -I -c 'import platform; print(platform.python_version())')
      ${lib.concatMapStrings (r: ''
        if timeout 120 ${interpreter.interpreter} -I ${r.probe} > log 2>&1; then result=passed; else result=failed; tail -n 1 log; fi
        jq -n --arg version "$version" --arg result $result --argjson entry ${lib.escapeShellArg (builtins.toJSON {
          inherit (r) cve package proof;
          interpreter = "${interpreter}";
          patch = r.patch.url;
        })} '$entry + {version: $version, result: $result}' >> entries
        echo "${r.cve} on ${interpreter.name}: $result"
      '') records}
      jq -s . entries > $out/proof.json
    '';

  proofOf = interpreter: probe { inherit interpreter; records = carriedBy interpreter; };

  script = ./patch-proof.tlisp;
in
{
  inherit records carriedBy probe proofOf script;

  invoke = { tataraScript, interpreter, report }:
    ''PATH="${lib.makeBinPath [ pkgs.jq ]}:$PATH" ${tataraScript}/bin/tatara-script ${script} ${report} ${proofOf interpreter}/proof.json'';

  unreported = { version, grypeDb }:
    let
      sbom = pkgs.writeText "python-${version}.spdx.json" (builtins.toJSON {
        spdxVersion = "SPDX-2.3";
        dataLicense = "CC0-1.0";
        SPDXID = "SPDXRef-DOCUMENT";
        name = "python-${version}";
        documentNamespace = "https://pleme.io/spdx/patch-proof/python-${version}";
        creationInfo = { created = "2026-12-28T00:00:00Z"; creators = [ "Tool: pleme-io-substrate-patch-proof" ]; };
        packages = [{
          SPDXID = "SPDXRef-Package-python";
          name = "python";
          versionInfo = version;
          downloadLocation = "NOASSERTION";
          filesAnalyzed = false;
          licenseConcluded = "NOASSERTION";
          licenseDeclared = "NOASSERTION";
          copyrightText = "NOASSERTION";
          externalRefs = [{
            referenceCategory = "SECURITY";
            referenceType = "cpe23Type";
            referenceLocator = "cpe:2.3:a:python_software_foundation:python:${version}:*:*:*:*:*:*:*";
          }];
        }];
      });
    in
    pkgs.runCommand "patch-proof-unreported-${version}" { nativeBuildInputs = [ pkgs.grype pkgs.jq pkgs.sqlite ]; env = grypeDb.env; } ''
      export HOME=$TMPDIR
      grype sbom:${sbom} --quiet --output json=report.json
      jq -r '.matches[].vulnerability.id' report.json | sort -u > reported
      printf '%s\n' ${toString (map (r: r.cve) records)} | sort -u > patched
      sqlite3 "file:$GRYPE_DB_CACHE_DIR/6/vulnerability.db?immutable=1" "select distinct v.name from vulnerability_handles v join affected_cpe_handles a on a.vulnerability_id = v.id" | sort -u > ranged
      comm -23 patched reported > unreported
      comm -23 unreported ranged | sed 's/$/: this database has no affected versions for it yet, the patch stays/'
      comm -12 unreported ranged > done
      if [ -s done ]; then sed 's/$/: the scanner no longer reports it for python ${version}; remove its record, probe and patch, and lower ceiling.json/' done; exit 1; fi
      echo "$(comm -12 patched reported | wc -l) of ${toString (lib.length records)} patched CVEs are reported for python ${version}" | tee $out
    '';

  heldUpstream = { version, src }:
    pkgs.runCommand "patch-proof-held-upstream-${version}" { } ''
      mkdir source && tar xf ${src} -C source --strip-components 1 && cd source
      ${lib.concatMapStrings (r: ''
        if patch -p1 -R -f --dry-run < ${patchOf pkgs.fetchpatch r} > /dev/null; then echo "${r.cve}: python ${version} already holds this patch; remove its record, probe and patch, and lower ceiling.json" | tee -a ../held; fi
      '') records}
      if [ -e ../held ]; then exit 1; fi
      echo "python ${version} holds none of the ${toString (lib.length records)} patches" | tee $out
    '';
}
