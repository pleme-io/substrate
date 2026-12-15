{ pkgs, rustfs }:
pkgs.runCommand "rustfs-smoke"
  {
    nativeBuildInputs = [ rustfs pkgs.s5cmd pkgs.curl ];
    meta.timeout = 600;
  }
  ''
    fail() { echo "rustfs-smoke: $1"; cat "$TMPDIR/rustfs.log" || true; exit 1; }

    export HOME=$TMPDIR
    port=$((20000 + $$ % 20000))
    mkdir -p "$TMPDIR/data" "$TMPDIR/logs"
    export RUSTFS_ADDRESS="127.0.0.1:$port"
    RUSTFS_ACCESS_KEY=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
    RUSTFS_SECRET_KEY=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
    export RUSTFS_ACCESS_KEY RUSTFS_SECRET_KEY
    export RUSTFS_CONSOLE_ENABLE=false RUSTFS_OBS_LOG_DIRECTORY="$TMPDIR/logs"

    rustfs --version | grep -q ${rustfs.version} || fail "rustfs --version does not report ${rustfs.version}"
    rustfs server "$TMPDIR/data" > "$TMPDIR/rustfs.log" 2>&1 &
    pid=$!
    trap 'kill $pid 2>/dev/null || true' EXIT

    up=0
    for _ in $(seq 1 120); do
      kill -0 $pid 2>/dev/null || fail "rustfs exited before it was ready"
      if curl -sf "http://$RUSTFS_ADDRESS/health" > /dev/null; then up=1; break; fi
      sleep 0.5
    done
    test "$up" = 1 || fail "rustfs did not answer /health within 60s"

    export AWS_ACCESS_KEY_ID=$RUSTFS_ACCESS_KEY AWS_SECRET_ACCESS_KEY=$RUSTFS_SECRET_KEY AWS_REGION=us-east-1
    s3() { s5cmd --endpoint-url "http://$RUSTFS_ADDRESS" "$@"; }

    s3 mb s3://smoke || fail "make bucket failed"
    echo "rustfs-smoke-payload-$port" > "$TMPDIR/put.txt"
    s3 cp "$TMPDIR/put.txt" s3://smoke/object.txt || fail "put failed"
    s3 cp s3://smoke/object.txt "$TMPDIR/got.txt" || fail "get failed"
    cmp "$TMPDIR/put.txt" "$TMPDIR/got.txt" || fail "the object read back differs from the object written"
    s3 ls s3://smoke/ | grep -q object.txt || fail "list does not show the object"
    if s3 cp s3://smoke/absent.txt "$TMPDIR/absent.txt" 2>/dev/null; then fail "a get of an absent key succeeded"; fi

    mkdir -p $out
    cp "$TMPDIR/got.txt" $out/object.txt
    echo "rustfs-smoke: rustfs ${rustfs.version} served put, get and list over S3 on 127.0.0.1:$port" > $out/result
  ''
