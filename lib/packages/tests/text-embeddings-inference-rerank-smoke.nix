{ pkgs, text-embeddings-inference, model, expect ? import ./text-embeddings-inference-rerank-expect.nix }:
let
  tei = text-embeddings-inference;
  run = { name, texts, relevant }:
    pkgs.runCommand "text-embeddings-inference-rerank-smoke-${name}"
      {
        nativeBuildInputs = [ tei pkgs.curl pkgs.jq ];
        meta.timeout = 600;
      }
      ''
        fail() { echo "text-embeddings-inference-rerank-smoke: $1"; cat "$TMPDIR/tei.log" || true; exit 1; }

        export HOME=$TMPDIR HF_HUB_OFFLINE=1
        port=$((20000 + $$ % 20000))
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

        curl -sf -H 'Content-Type: application/json' -d @${pkgs.writeText "rerank-${name}.json" (builtins.toJSON { inherit (expect) query; inherit texts; raw_scores = true; })} \
          "http://127.0.0.1:$port/rerank" > "$TMPDIR/rerank.json" || fail "POST /rerank failed"

        jq -e 'length == ${toString (builtins.length texts)}' "$TMPDIR/rerank.json" > /dev/null || fail "POST /rerank did not score every text"
        top=$(jq 'max_by(.score) | .index' "$TMPDIR/rerank.json")
        test "$top" = "${toString relevant}" || fail "the top-ranked text is $top, expected the relevant fixture ${toString relevant}"
        jq -e --argjson m ${toString expect.margin} 'map(.score) | (max - min) >= $m' "$TMPDIR/rerank.json" > /dev/null \
          || fail "the relevant and irrelevant raw scores are closer than ${toString expect.margin}"

        mkdir -p $out
        cp "$TMPDIR/rerank.json" $out/rerank.json
        echo "text-embeddings-inference-rerank-smoke: ${tei.version} on ${model.repo} ranks text $top first: $(jq -c 'map({index, score})' "$TMPDIR/rerank.json")" > $out/result
      '';
  pinned = run { name = "pinned"; texts = [ expect.relevant expect.irrelevant ]; relevant = 0; };
  swapped = run { name = "swapped"; texts = [ expect.relevant expect.irrelevant ]; relevant = 1; };
in
assert pkgs.lib.assertMsg (model.task == "rerank") "text-embeddings-inference-rerank-smoke: ${model.repo} is not a rerank model";
pkgs.runCommand "text-embeddings-inference-rerank-smoke"
  {
    inherit pinned;
    swappedFail = pkgs.testers.testBuildFailure swapped;
  }
  ''
    grep -q 'the top-ranked text is 0, expected the relevant fixture 1' $swappedFail/testBuildFailure.log \
      || { echo "the swapped fixture did not fail on the ranking"; cat $swappedFail/testBuildFailure.log; exit 1; }
    mkdir -p $out
    cat $pinned/result > $out/result
    echo "text-embeddings-inference-rerank-smoke: a fixture naming the irrelevant text as relevant fails" >> $out/result
  ''
