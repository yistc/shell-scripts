#!/usr/bin/env bash
set -euo pipefail

# Package a large model directory into encrypted, split archives with rage.
#
# Each batch is an independent tar.age stream (files relative to the model's
# parent, so restoring keeps <dest>/<model>/...). Symlinks are dereferenced so
# restored models contain real files (works with HF cache snapshot dirs).
# Empty directories are not archived (file list is built from regular files).
#
# Originals are NOT deleted unless --delete is given. --delete requires
# -i <identity> so every batch is decrypted and verified before its source
# files are removed, and refuses targets containing symlinks.

PUBKEY='age1pq14r5vl5a30z29kqmqku5p35ves7a4pr6ytukq522hhqnuv9xthgwpt4xvy200v8ls7z89gj4car68n5tuk45qvphpfvrp5qzepstu0upcddkeng7hsnzjyx4vuetm7pejznspd9f8wr9a7z7sq3u56xvr80qy5k780wexga7x9zcsv0vztegh3ynacp4gh449hs5jaufq3du6cy0suukp054hk5gpaye50zp3y3ne7tqhlunh9l2zggw3y6nnx79zf2xt4trw977petuh8njwj3dh9qmtwkr58d2v8n5u2tns2h9czenzjqx94jt669gvxf8gch0gedfxvz7zhqrv5arj4wh0snlnjnp66adq3seej5zekccr3855fwz32gf4e3t8p3992vharwyfdzh03sg8f4k2auyv9lsasadnkzmde34fhwagwzfh4ssl8yplufjxxa9ptmrxmyfkgkypklejdj0kgnpqt4ghq0695mehg65ypt8dw7mual6rku6nfw2p92nmzzj342d49ac539myyjuk5zs0egw0wczq26q9aw6rykg2n29emzhkq76t9reh0sy48dqevqmysjh6nwwtt3u85fc6qz5urwyf4x884qz9e6upsxtv9gwnzhw0qj3p5hpe7g2vyeekseavpf9rtqnh0xpcqhvv9qg4j56zn25f56wggmpaak4ceyc2n4ncw99dp92neqxzeyx2s0ltg4u7k308a9yy7vj8ead40gg5yu7gyztays7nsfmljpdpqf4yfgkk25ps5ys6dep0a7v48emkvwkpt8au70zqyrrlrra637s4kwuvg7c6a8zqqx2upvnrwzs5v95sc0jek8z3pja6vd7y57d8ckljz42mw8rvqfn4grdsqxuyvzakj94npwgfvfz59jryq70ed70wkzpt33fp0y4c6mz5lmc6kh7kkwp3ksnxzumf07a4s48h3cw6vcnnlvgzjxmwjxpx4709pd4fvuqkax0zc6dy07vga0lm257l8xv0v6ljf7ktezkvd5npgu3ldvc9pqu297trukgk9zhe4r8yzqrd27ma8vr5y65jljcksa5nz3a54ghkhwt8jz4r4988cv53xxf4edtn3xgqqmu44qrhkeevykpa9q7ypfsd6pkfctp2krc6j7x4rysv38zdku4veqshgk5j5knprxgm9a6kgq6rqryt3kfkvhacw0prcffph8nvv23rge08np2amg3k5ct0cx2p9nrrthd6xryy6zlwpa5wfcnsemcjpdm3tj6aktpgy2svjr4yq4ekt6h5v575ls50qdw2ty463euq59x0cj6snplfw355dnzyvrgk5f78stetwek90w3qel3j0acze399frcds5ajmpxtljp4kgsf0f3z48f5wkt9ts4rad3nlkeky2q6s97dgpcfyfgllcqzt2urqneck6dyvf3smf7ymxun7s9xja8wyr9cn9wcwxa2mgm855vy4qz8n3hpzrxtgvsrysa27f8nkvakssdt5cuwwlq2gx446tmssnj4dxs5vwj3wj4sk26nteyk0357n30jzadhr5q8zjcevlercnekk4zakwv9lw4kees5ln6xwuu9wtsy4dxkuen6hw9rvvaxkldes2hsjuvhcqn8yw4s3rfnr9tpqt3yz20dg2j60up9x08vz8vxzjq0ueyldcp5yxezjxr89p6yrvzujves6h93xtryur7skrkzdtezef9d39tmg8rnwqe5q8cdnw7as3k8pqry8d3yrgqvvagk9zsrdx94kxp4dx5h38m3zv09gkeksg8qxyxwswqx6jj99w69clgd8qkwkqjw5qnxt48gfxuts0e9rtpzs8mx7pvkg3tyjdetnsup0ryjpprq8pplyg976f3hsfja0mtxm6s86yrxtu72pyue5mfcjajq8dmmvqxjlxk5'

BATCH_LIMIT_GB="${BATCH_LIMIT_GB:-30}"
SPLIT_SIZE="${SPLIT_SIZE:-4000m}"
SKIP_SPACE_CHECK="${SKIP_SPACE_CHECK:-0}"

usage() {
  cat <<'EOF'
Usage:
  pack_model.sh [options] <model-dir>

Options:
  -r, --recipient KEY   age recipient or SSH public key (default: baked-in PUBKEY)
  -i, --identity FILE   rage identity (private key) used to verify each batch
  -o, --out-dir DIR     empty output directory (default: ./<name>_packed_<UTC timestamp>)
      --delete          delete source files after each batch is verified
                        (requires -i; refuses target containing symlinks)
  -n, --dry-run         plan batches and print sizes, write nothing
  -h, --help            show this help

Environment:
  BATCH_LIMIT_GB        max uncompressed size per batch (default 30, GiB)
  SPLIT_SIZE            max size of each .part file (default 4000m)
  SKIP_SPACE_CHECK=1    skip the free-space check on the output directory
EOF
}

die() {
  echo "❌ $*" >&2
  exit 1
}

human_bytes() {
  awk -v b="$1" 'BEGIN {
    split("B KiB MiB GiB TiB", u, " ");
    i = 1;
    while (b >= 1024 && i < 5) { b /= 1024; i++ }
    printf (i == 1 ? "%.0f %s" : "%.2f %s"), b, u[i];
  }'
}

RECIPIENT="$PUBKEY"
IDENTITY=""
OUT_DIR=""
DELETE=0
DRY_RUN=0

while (( $# > 0 )); do
  case "$1" in
    -r|--recipient)
      [[ $# -ge 2 ]] || die "missing argument for $1"
      RECIPIENT="$2"
      shift 2
      ;;
    -i|--identity)
      [[ $# -ge 2 ]] || die "missing argument for $1"
      IDENTITY="$2"
      shift 2
      ;;
    -o|--out-dir)
      [[ $# -ge 2 ]] || die "missing argument for $1"
      OUT_DIR="$2"
      shift 2
      ;;
    --delete)
      DELETE=1
      shift
      ;;
    -n|--dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      die "unknown option: $1 (try --help)"
      ;;
    *)
      break
      ;;
  esac
done

if (( $# != 1 )); then
  usage >&2
  exit 1
fi

TARGET_ARG="$1"
TARGET="${TARGET_ARG%/}"
[[ -n "$TARGET" ]] || TARGET="/"

[[ "$BATCH_LIMIT_GB" =~ ^[0-9]+$ ]] || die "BATCH_LIMIT_GB must be an integer: $BATCH_LIMIT_GB"
(( BATCH_LIMIT_GB > 0 )) || die "BATCH_LIMIT_GB must be > 0"
[[ "$SPLIT_SIZE" =~ ^[0-9]+[A-Za-z]{0,2}$ ]] || die "invalid SPLIT_SIZE: $SPLIT_SIZE"

# ========= DEPENDENCY CHECK =========
for cmd in rage split tar find sort stat df awk date mktemp cat rm wc tr realpath ls; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "❌ Required command not found: $cmd" >&2
    exit 1
  fi
done

if command -v sha256sum >/dev/null 2>&1; then
  SHA256_STYLE=gnu
elif command -v shasum >/dev/null 2>&1; then
  SHA256_STYLE=bsd
else
  die "need sha256sum or shasum for manifests"
fi
# ====================================

[[ -d "$TARGET" ]] || die "not a directory: $TARGET_ARG"

TARGET_ABS="$(cd "$TARGET" && pwd -P)"
BASE="$(basename "$TARGET_ABS")"
PARENT="$(dirname "$TARGET_ABS")"

[[ "$TARGET_ABS" != "/" ]] || die "refusing to pack /"
[[ "$TARGET_ABS" != "$HOME" ]] || die "refusing to pack \$HOME"

if (( DELETE )) && [[ -z "$IDENTITY" ]]; then
  die "--delete requires -i <identity> so archives can be verified before removing originals"
fi
if [[ -n "$IDENTITY" && ( ! -f "$IDENTITY" || ! -r "$IDENTITY" ) ]]; then
  die "identity file not readable: $IDENTITY"
fi

if [[ -n "$IDENTITY" ]]; then
  IDENTITY_ARG_ABS="$(cd "$(dirname "$IDENTITY")" && pwd -P)/$(basename "$IDENTITY")"
  IDENTITY_ABS="$(realpath "$IDENTITY")"
  for identity_path in "$IDENTITY_ARG_ABS" "$IDENTITY_ABS"; do
    case "$identity_path" in
      "$TARGET_ABS"/*) die "identity file is inside target and would be archived: $identity_path" ;;
    esac
  done
fi

if [[ "$(stat -f '%z' /dev/null 2>/dev/null || true)" =~ ^[0-9]+$ ]]; then
  STAT_BSD=1
else
  STAT_BSD=0
fi

file_size_bytes() {
  if (( STAT_BSD )); then
    stat -L -f '%z' "$1"
  else
    stat -L -c '%s' "$1"
  fi
}

sha256_file() {
  local out
  if [[ "$SHA256_STYLE" == "gnu" ]]; then
    out="$(sha256sum "$1")"
  else
    out="$(shasum -a 256 "$1")"
  fi
  printf '%s\n' "${out%% *}"
}

WORK="$(mktemp -d)"
CREATED_OUT=0
OUTPUT_COMPLETE=0
COMPLETED_BATCHES=0
ACTIVE_PREFIX=""
ACTIVE_BATCH_COMPLETE=0
VERIFY_DIR=""
MANIFEST=""
SHA256SUMS=""
cleanup() {
  if [[ -n "$VERIFY_DIR" ]]; then rm -rf -- "$VERIFY_DIR"; fi
  if [[ -n "$ACTIVE_PREFIX" ]] && (( ! ACTIVE_BATCH_COMPLETE )); then
    find "$OUT_DIR_ABS" -maxdepth 1 -type f -name "$(basename "$ACTIVE_PREFIX")*" -delete
  fi
  if (( ! OUTPUT_COMPLETE && COMPLETED_BATCHES == 0 )); then
    [[ -z "$MANIFEST" ]] || rm -f -- "$MANIFEST"
    [[ -z "$SHA256SUMS" ]] || rm -f -- "$SHA256SUMS"
    if (( CREATED_OUT )); then rm -rf -- "$OUT_DIR_ABS"; fi
  fi
  rm -rf -- "$WORK"
}
trap cleanup EXIT

printf 'x' > "$WORK/probe"
if ! AGE_PQC_REQUIRED=ALLOW_ONLY_DECRYPT rage -r "$RECIPIENT" < "$WORK/probe" > "$WORK/probe.age" 2>"$WORK/rage.err"; then
  cat "$WORK/rage.err" >&2
  die "rage rejected recipient key (pass -r or fix PUBKEY in the script)"
fi
if [[ -n "$IDENTITY" ]]; then
  if ! rage -d -i "$IDENTITY" < "$WORK/probe.age" > "$WORK/probe.out" 2>"$WORK/rage.err"; then
    cat "$WORK/rage.err" >&2
    die "failed to decrypt probe with identity file: $IDENTITY"
  fi
  if [[ "$(cat "$WORK/probe.out")" != "x" ]]; then
    die "identity does not match recipient key"
  fi
fi

echo "🔍 Scanning: $TARGET_ABS"

if ! find "$TARGET_ABS" -type l -print0 > "$WORK/symlinks.nul" 2>"$WORK/find.err"; then
  cat "$WORK/find.err" >&2
  die "error while scanning symlinks"
fi
symlink_count="$(tr -cd '\0' < "$WORK/symlinks.nul" | wc -c | tr -d ' ')"
if [[ "$symlink_count" =~ ^[0-9]+$ ]] && (( symlink_count > 0 )); then
  if (( DELETE )); then
    die "target contains $symlink_count symlink(s); refusing --delete (would risk deleting shared blobs)"
  fi
  echo "⚠️  Found $symlink_count symlink(s); their target contents will be archived, not the links"
  echo "   (if this is an HF cache, consider packing a snapshot dir or using --local-dir to avoid duplicate blobs)"
fi

if ! find -L "$TARGET_ABS" -type l -print0 > "$WORK/broken-symlinks.nul" 2>"$WORK/find.err"; then
  cat "$WORK/find.err" >&2
  die "error while checking broken symlinks"
fi
broken_count=0
while IFS= read -r -d '' p; do
  broken_count=$((broken_count + 1))
  if (( broken_count <= 10 )); then
    printf '  broken symlink: %q\n' "${p#"$TARGET_ABS"/}" >&2
  fi
done < "$WORK/broken-symlinks.nul"
if (( broken_count > 0 )); then
  die "found $broken_count broken symlink(s); fix or remove them before packing"
fi

safe_base="${BASE//[^A-Za-z0-9._-]/_}"
[[ -n "$safe_base" && "$safe_base" != "." && "$safe_base" != ".." ]] || safe_base="model"
if (( ${#safe_base} > 80 )); then
  safe_base="${safe_base:0:80}"
fi

BATCH_LIMIT_BYTES=$((BATCH_LIMIT_GB * 1024 * 1024 * 1024))
BATCH_DIR="$WORK/batches"
mkdir -p "$BATCH_DIR"

batch_idx=0
batch_bytes=0
batch_files=0
CURRENT_LIST=""

new_batch() {
  batch_idx=$((batch_idx + 1))
  batch_bytes=0
  batch_files=0
  CURRENT_LIST="$BATCH_DIR/batch_${batch_idx}.nul"
    : > "$CURRENT_LIST"
}

TOTAL_BYTES=0
FILE_COUNT=0
if ! find -L "$TARGET_ABS" -type f -print0 > "$WORK/files.unsorted.nul" 2>"$WORK/find.err"; then
  cat "$WORK/find.err" >&2
  die "error while scanning target"
fi
if ! sort -z "$WORK/files.unsorted.nul" > "$WORK/files.nul"; then
  die "could not sort scanned file list"
fi

while IFS= read -r -d '' f; do
  rel="${f#"$TARGET_ABS"/}"
  sz="$(file_size_bytes "$f")"

  if (( batch_idx == 0 )); then
    new_batch
  elif (( batch_bytes > 0 && batch_bytes + sz > BATCH_LIMIT_BYTES )); then
    new_batch
  fi

  printf '%s\0' "$BASE/$rel" >> "$CURRENT_LIST"
  batch_bytes=$((batch_bytes + sz))
  batch_files=$((batch_files + 1))
  BATCH_BYTES[$batch_idx]=$batch_bytes
  BATCH_FILES[$batch_idx]=$batch_files
  TOTAL_BYTES=$((TOTAL_BYTES + sz))
  FILE_COUNT=$((FILE_COUNT + 1))
done < "$WORK/files.nul"

if (( FILE_COUNT == 0 )); then
  echo "Nothing to archive (no files in $TARGET_ABS)."
  exit 0
fi

BATCH_COUNT="$batch_idx"

batch_prefix() {
  local i="$1"
  if (( BATCH_COUNT == 1 )); then
    printf '%s.tar.age.part-' "$safe_base"
  else
    printf '%s_batch%sof%s.tar.age.part-' "$safe_base" "$i" "$BATCH_COUNT"
  fi
}

if (( DRY_RUN )); then
  echo "=============================="
  echo "Target:  $TARGET_ABS"
  echo "Files:   $FILE_COUNT"
  echo "Total:   $(human_bytes "$TOTAL_BYTES") ($TOTAL_BYTES bytes)"
  echo "Limit:   ${BATCH_LIMIT_GB} GiB per batch"
  echo "Split:   $SPLIT_SIZE"
  echo "Batches: $BATCH_COUNT"
  echo "=============================="
  for ((i = 1; i <= BATCH_COUNT; i++)); do
    echo "Batch $i/$BATCH_COUNT: ${BATCH_FILES[$i]} files, $(human_bytes "${BATCH_BYTES[$i]}") -> $(batch_prefix "$i")*"
  done
  exit 0
fi

if [[ -z "$OUT_DIR" ]]; then
  OUT_DIR="$PWD/${safe_base}_packed_$(date -u +%Y%m%d-%H%M%S)"
fi

# Resolve without creating anything yet, so a bad -o path does not leave dirs behind.
resolve_out_path() {
  local p="$1"
  if [[ "$p" != /* ]]; then
    p="$PWD/$p"
  fi
  while [[ "$p" == */ && "$p" != / ]]; do
    p="${p%/}"
  done
  if [[ -e "$p" ]]; then
    (cd "$p" 2>/dev/null && pwd -P)
    return 0
  fi
  local parent suffix parent_abs
  parent="$(dirname "$p")"
  suffix="$(basename "$p")"
  while [[ ! -e "$parent" && "$parent" != / ]]; do
    suffix="$(basename "$parent")/$suffix"
    parent="$(dirname "$parent")"
  done
  parent_abs="$(cd "$parent" 2>/dev/null && pwd -P)" || return 1
  if [[ "$parent_abs" == "/" ]]; then
    printf '/%s\n' "$suffix"
  else
    printf '%s/%s\n' "$parent_abs" "$suffix"
  fi
}
OUT_DIR_ABS="$(resolve_out_path "$OUT_DIR")" || die "invalid output directory: $OUT_DIR"

case "$OUT_DIR_ABS/" in
  "$TARGET_ABS/"*)
    die "output directory must not be inside target directory: $OUT_DIR_ABS"
    ;;
esac

if [[ -e "$OUT_DIR_ABS" ]]; then
  [[ -d "$OUT_DIR_ABS" ]] || die "output path is not a directory: $OUT_DIR_ABS"
  if ! ls -A "$OUT_DIR_ABS" > "$WORK/out-list"; then
    die "could not inspect output directory: $OUT_DIR_ABS"
  fi
  [[ ! -s "$WORK/out-list" ]] || die "output directory must be empty (split would overwrite existing parts): $OUT_DIR_ABS"
else
  mkdir -p "$OUT_DIR_ABS"
  CREATED_OUT=1
fi

if [[ "$SKIP_SPACE_CHECK" != "1" ]]; then
  MAX_BATCH_BYTES=0
  for ((i = 1; i <= BATCH_COUNT; i++)); do
    if (( BATCH_BYTES[i] > MAX_BATCH_BYTES )); then MAX_BATCH_BYTES=$((BATCH_BYTES[i])); fi
  done
  VERIFY_BYTES=0
  if [[ -n "$IDENTITY" ]]; then VERIFY_BYTES="$MAX_BATCH_BYTES"; fi
  if (( DELETE )) && [[ "$(df -Pk "$OUT_DIR_ABS" | awk 'NR==2 {print $1}')" == "$(df -Pk "$TARGET_ABS" | awk 'NR==2 {print $1}')" ]]; then
    NEEDED_BYTES=$((MAX_BATCH_BYTES * 2))
  else
    NEEDED_BYTES=$((TOTAL_BYTES + VERIFY_BYTES))
  fi
  NEEDED_KIB=$(( (NEEDED_BYTES / 1024) * 105 / 100 + 262144 ))
  AVAIL_KIB="$(df -Pk "$OUT_DIR_ABS" | awk 'NR==2 {print $4}')"
  if ! [[ "$AVAIL_KIB" =~ ^[0-9]+$ ]]; then
    die "could not determine free space on $OUT_DIR_ABS"
  fi
  if (( AVAIL_KIB < NEEDED_KIB )); then
    echo "❌ Not enough free space on $OUT_DIR_ABS" >&2
    echo "   need ~$(human_bytes $((NEEDED_KIB * 1024))) (with slack), available $(human_bytes $((AVAIL_KIB * 1024)))" >&2
    echo "   hint: use --delete with -i to remove each batch after verification, or set SKIP_SPACE_CHECK=1" >&2
    exit 1
  fi
fi

NEED_HASH=0
if [[ -n "$IDENTITY" ]] || (( DELETE )); then NEED_HASH=1; fi
if (( NEED_HASH )); then
  for ((i = 1; i <= BATCH_COUNT; i++)); do
    hash_list="$BATCH_DIR/batch_$i.hashes.nul"
    : > "$hash_list"
    while IFS= read -r -d '' archive_path; do
      hash="$(sha256_file "$PARENT/$archive_path")" || die "could not hash source file: $archive_path"
      printf '%s\0%s\0' "$hash" "$archive_path" >> "$hash_list"
    done < "$BATCH_DIR/batch_$i.nul"
  done
fi

if [[ -n "$IDENTITY" ]]; then
  VERIFY_DIR="$(mktemp -d "$OUT_DIR_ABS/.pack_model_verify.XXXXXX")"
fi

MANIFEST="$OUT_DIR_ABS/MANIFEST.txt"
SHA256SUMS="$OUT_DIR_ABS/SHA256SUMS"
: > "$SHA256SUMS"
{
  echo "# Encrypted model archive"
  echo "source=$TARGET_ABS"
  echo "base=$BASE"
  echo "created=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "recipient=$RECIPIENT"
  echo "files=$FILE_COUNT"
  echo "bytes=$TOTAL_BYTES"
  echo "batches=$BATCH_COUNT"
  echo "split_size=$SPLIT_SIZE"
  echo
  echo "# Restore one batch (repeat for each batch below):"
    echo "#   cat '<prefix>'* | rage -d -i '<identity>' | tar -xf - -C '<dest>'"
  echo "# Parts must be concatenated in filename order (part-000, part-001, ...)."
  echo "# Check part integrity: $( [[ "$SHA256_STYLE" == "gnu" ]] && echo "sha256sum" || echo "shasum -a 256" ) -c SHA256SUMS"
  echo
} > "$MANIFEST"

echo "=============================="
echo "Target:    $TARGET_ABS"
echo "Output:    $OUT_DIR_ABS"
echo "Files:     $FILE_COUNT"
echo "Total:     $(human_bytes "$TOTAL_BYTES") ($TOTAL_BYTES bytes)"
echo "Batches:   $BATCH_COUNT (limit ${BATCH_LIMIT_GB} GiB)"
echo "Split:     $SPLIT_SIZE"
echo "Delete:    $([[ "$DELETE" == "1" ]] && echo yes || echo no)"
echo "Verify:    ${IDENTITY:-skipped (pass -i <identity> to verify)}"
echo "=============================="

for ((i = 1; i <= BATCH_COUNT; i++)); do
  list="$BATCH_DIR/batch_${i}.nul"
  prefix="$(batch_prefix "$i")"
  ACTIVE_PREFIX="$OUT_DIR_ABS/$prefix"
  ACTIVE_BATCH_COMPLETE=0

  echo "🔐 Batch $i/$BATCH_COUNT: ${BATCH_FILES[$i]} files, $(human_bytes "${BATCH_BYTES[$i]}")"

  if ! tar -C "$PARENT" --null -T "$list" -h -cf - \
    | AGE_PQC_REQUIRED=ALLOW_ONLY_DECRYPT rage -r "$RECIPIENT" \
    | split -b "$SPLIT_SIZE" -d -a 3 - "$OUT_DIR_ABS/$prefix"; then
    rm -f -- "$OUT_DIR_ABS/${prefix}"*
    die "encryption failed for batch $i; incomplete parts removed, originals NOT deleted"
  fi

  parts=("$OUT_DIR_ABS/${prefix}"*)
  if [[ ! -e "${parts[0]}" ]]; then
    die "no output parts created for batch $i"
  fi

  if [[ -n "$IDENTITY" ]]; then
    echo "🔎 Verifying batch $i (decrypt + file contents)..."
    verify_batch="$VERIFY_DIR/batch_$i"
    mkdir -m 700 "$verify_batch"
    if ! cat "${parts[@]}" | rage -d -i "$IDENTITY" | tar -xf - -C "$verify_batch"; then
      die "decryption/extraction verification failed for batch $i; originals NOT deleted"
    fi
    while IFS= read -r -d '' expected_hash && IFS= read -r -d '' archive_path; do
      actual_hash="$(sha256_file "$verify_batch/$archive_path")" || die "missing archived file: $archive_path"
      [[ "$actual_hash" == "$expected_hash" ]] || die "archived file contents differ from scan: $archive_path"
    done < "$BATCH_DIR/batch_$i.hashes.nul"
    rm -rf -- "$verify_batch"
  fi

  {
    echo "# Batch $i/$BATCH_COUNT"
    echo "# files=${BATCH_FILES[$i]} bytes=${BATCH_BYTES[$i]} prefix=$prefix"
    echo "# cat -- '${prefix}'* | rage -d -i '<identity>' | tar -xf - -C '<dest>'"
  } >> "$MANIFEST"
  parts_bytes=0
  for f in "${parts[@]}"; do
    b="$(basename "$f")"
    h="$(sha256_file "$f")"
    parts_bytes=$((parts_bytes + $(file_size_bytes "$f")))
    printf '%s  %s\n' "$h" "$b" >> "$SHA256SUMS"
    printf '%s\n' "$b" >> "$MANIFEST"
  done
  echo >> "$MANIFEST"
  ACTIVE_BATCH_COMPLETE=1
  COMPLETED_BATCHES=$((COMPLETED_BATCHES + 1))

  echo "✅ Batch $i done: ${#parts[@]} part(s), $(human_bytes "$parts_bytes")"
  if (( DELETE )); then
    sync
    echo "🧹 Deleting source files of batch $i..."
    while IFS= read -r -d '' expected_hash && IFS= read -r -d '' archive_path; do
      actual_hash="$(sha256_file "$PARENT/$archive_path")" || die "source file missing after scan: $archive_path"
      [[ "$actual_hash" == "$expected_hash" ]] || die "source changed after scan: $archive_path"
    done < "$BATCH_DIR/batch_$i.hashes.nul"
    while IFS= read -r -d '' rel; do
      rm -f -- "$PARENT/$rel"
    done < "$list"
  fi
done

if (( DELETE )); then
  find "$TARGET_ABS" -type d -empty -delete 2>/dev/null || true
  if [[ -d "$TARGET_ABS" ]]; then
    echo "ℹ️  Target directory kept (contains remaining files): $TARGET_ABS"
  else
    echo "🗑️  Removed empty target directory: $TARGET_ABS"
  fi
fi

rm -rf -- "$VERIFY_DIR"
VERIFY_DIR=""
OUTPUT_COMPLETE=1
echo "✅ All batches complete."
echo "Output:   $OUT_DIR_ABS"
echo "Manifest: $MANIFEST"
echo "Restore:"
for ((i = 1; i <= BATCH_COUNT; i++)); do
  echo "  cat -- '$OUT_DIR_ABS/$(batch_prefix "$i")'* | rage -d -i '<identity>' | tar -xf - -C '<dest>'"
done
