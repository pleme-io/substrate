{ pkgs, text-embeddings-inference, model, expect ? import ./text-embeddings-inference-expect.nix }:
let
  tei = text-embeddings-inference;
  dims = model.dims;
  fixture = pkgs.writeText "text-embeddings-inference-fixture.json" (builtins.toJSON {
    inputs = [ expect.sentences.a expect.sentences.b expect.sentences.c ];
  });
  run = { dims, cosine, tolerance }:
    pkgs.runCommand "text-embeddings-inference-smoke-${toString dims}"
      {
        nativeBuildInputs = [ tei pkgs.curl pkgs.jq pkgs.patchelf ];
        meta.timeout = 600;
      }
      ''
        fail() { echo "text-embeddings-inference-smoke: $1"; cat "$TMPDIR/tei.log" || true; exit 1; }

        export HOME=$TMPDIR HF_HUB_OFFLINE=1
        port=$((20000 + $$ % 20000))

        text-embeddings-router --version | grep -q ${tei.version} || fail "text-embeddings-router --version does not report ${tei.version}"
        if patchelf --print-needed ${tei}/bin/text-embeddings-router | grep -q '^libssl'; then fail "text-embeddings-router links libssl"; fi
        text-embeddings-router --model-id ${model.path} --hostname 127.0.0.1 --port $port \
          --uds-path "$TMPDIR/tei.sock" --huggingface-hub-cache "$TMPDIR/hub" > "$TMPDIR/tei.log" 2>&1 &
        pid=$!
        trap 'kill $pid 2>/dev/null || true' EXIT

        up=0
        for _ in $(seq 1 240); do
          kill -0 $pid 2>/dev/null || fail "text-embeddings-router exited before it was ready"
          if curl -sf "http://127.0.0.1:$port/health" > /dev/null; then up=1; break; fi
          sleep 0.5
        done
        test "$up" = 1 || fail "text-embeddings-router did not answer /health within 120s"

        curl -sf -H 'Content-Type: application/json' -d @${fixture} "http://127.0.0.1:$port/embed" > "$TMPDIR/embed.json" || fail "POST /embed failed"

        jq -e 'length == 3' "$TMPDIR/embed.json" > /dev/null || fail "POST /embed did not return 3 vectors"
        got=$(jq '[.[] | length] | unique | if length == 1 then .[0] else -1 end' "$TMPDIR/embed.json")
        test "$got" = "${toString dims}" || fail "embedding dimension is $got, expected ${toString dims}"

        cos() {
          jq -r --argjson i "$1" --argjson j "$2" '
            .[$i] as $x | .[$j] as $y
            | ([range(0; $x | length)] | map($x[.] * $y[.]) | add)
              / ((($x | map(. * .) | add) | sqrt) * (($y | map(. * .) | add) | sqrt))
          ' "$TMPDIR/embed.json"
        }
        ab=$(cos 0 1)
        ac=$(cos 0 2)
        jq -n -e --argjson ab "$ab" --argjson want ${toString cosine} --argjson tol ${toString tolerance} \
          '(($ab - $want) | fabs) <= $tol' > /dev/null \
          || fail "cosine(a, b) is $ab, expected ${toString cosine} within ${toString tolerance}"
        jq -n -e --argjson ab "$ab" --argjson ac "$ac" '$ab > $ac' > /dev/null \
          || fail "cosine(a, b) $ab is not above cosine(a, c) $ac"

        mkdir -p $out
        cp "$TMPDIR/embed.json" $out/embed.json
        echo "$ab" > $out/cosine-ab
        echo "$ac" > $out/cosine-ac
        echo "text-embeddings-inference-smoke: ${tei.version} on ${model.repo} returned 3 vectors of $got dims; cosine(a, b) $ab, cosine(a, c) $ac" > $out/result
      '';
  pinned = run { inherit dims; inherit (expect) cosine tolerance; };
  wrongDims = run { inherit (expect) cosine tolerance; dims = dims * 2; };
in
assert pkgs.lib.assertMsg (builtins.isInt dims) "text-embeddings-inference-smoke: the model declares no dims";
pkgs.runCommand "text-embeddings-inference-smoke"
  {
    inherit pinned;
    wrongDimsFail = pkgs.testers.testBuildFailure wrongDims;
  }
  ''
    grep -q 'embedding dimension is ${toString dims}, expected ${toString (dims * 2)}' $wrongDimsFail/testBuildFailure.log \
      || { echo "the wrong-dimension fixture did not fail on the dimension"; cat $wrongDimsFail/testBuildFailure.log; exit 1; }
    mkdir -p $out
    cat $pinned/result > $out/result
    echo "text-embeddings-inference-smoke: a ${toString (dims * 2)}-dimension fixture fails" >> $out/result
  ''
