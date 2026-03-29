#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat >&2 <<'EOF'
dig64 — store images in DNS TXT records.

Usage:
  dig64.sh encode <image_file> <name> <domain> [chunk_size]
  dig64.sh decode <record> [--file <zone_file>] [dns_server]

Examples:
  dig64.sh encode cat.webp cat example.com
  dig64.sh decode _meta_cat.example.com
  dig64.sh decode _meta_cat.example.com --file cat_dns_records.txt
  dig64.sh decode _meta_cat.example.com 8.8.8.8
EOF
    exit 1
}

# --- encode ---------------------------------------------------------------

encode() {
    local IMAGE="${1:?encode requires: <image_file> <name> <domain> [chunk_size]}"
    local NAME="${2:?encode requires: <image_file> <name> <domain> [chunk_size]}"
    local DOMAIN="${3:?encode requires: <image_file> <name> <domain> [chunk_size]}"
    local CHUNK_SIZE="${4:-250}"

    if [[ ! -f "$IMAGE" ]]; then
        echo "Error: file '$IMAGE' not found" >&2
        exit 1
    fi

    local FILENAME
    FILENAME=$(basename "$IMAGE")

    # Detect MIME type
    local MIMETYPE
    if command -v file &>/dev/null; then
        MIMETYPE=$(file --brief --mime-type "$IMAGE")
    else
        case "${FILENAME##*.}" in
            png)       MIMETYPE="image/png" ;;
            jpg|jpeg)  MIMETYPE="image/jpeg" ;;
            gif)       MIMETYPE="image/gif" ;;
            webp)      MIMETYPE="image/webp" ;;
            svg)       MIMETYPE="image/svg+xml" ;;
            *)         MIMETYPE="application/octet-stream" ;;
        esac
    fi

    # Base64 encode (single line, no wrapping)
    local B64
    B64=$(base64 < "$IMAGE" | tr -d '\n')
    local TOTAL_LEN=${#B64}
    local NUM_CHUNKS=$(( (TOTAL_LEN + CHUNK_SIZE - 1) / CHUNK_SIZE ))
    local OUTFILE="${NAME}_dns_records.txt"

    {
        echo "; Image: $IMAGE"
        echo "; Name: $NAME"
        echo "; Base64 length: $TOTAL_LEN"
        echo "; Chunks: $NUM_CHUNKS (${CHUNK_SIZE} chars each)"
        echo ""

        echo "_meta_${NAME}.${DOMAIN}.  IN  TXT  \"chunks=${NUM_CHUNKS} filename=${FILENAME} mimetype=${MIMETYPE}\""

        for (( i=0; i<NUM_CHUNKS; i++ )); do
            local OFFSET=$(( i * CHUNK_SIZE ))
            local CHUNK="${B64:OFFSET:CHUNK_SIZE}"
            echo "_${i}._meta_${NAME}.${DOMAIN}.  IN  TXT  \"${CHUNK}\""
        done
    } > "$OUTFILE"

    echo "Wrote ${NUM_CHUNKS} chunk records to ${OUTFILE}" >&2
}

# --- decode ---------------------------------------------------------------

decode() {
    local RECORD="${1:?decode requires: <record> [--file <zone_file>] [dns_server]}"
    shift

    local ZONE_FILE=""
    local DNS_SERVER=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --file)
                ZONE_FILE="${2:?--file requires a path}"
                shift 2
                ;;
            *)
                DNS_SERVER="$1"
                shift
                ;;
        esac
    done

    # Look up a TXT record value by name — from file or DNS
    lookup() {
        local name="$1"
        if [[ -n "$ZONE_FILE" ]]; then
            grep "^${name}\." "$ZONE_FILE" \
                | sed 's/.*TXT  *"//;s/"$//'
        else
            if [[ -n "$DNS_SERVER" ]]; then
                dig +short TXT "$name" "@${DNS_SERVER}"
            else
                dig +short TXT "$name"
            fi | sed 's/^"//;s/"$//' | tr -d ' '
        fi
    }

    # Fetch and parse the meta record
    echo "Querying ${RECORD} ..." >&2
    local META
    META=$(lookup "$RECORD")

    if [[ -z "$META" ]]; then
        echo "Error: no TXT record found at ${RECORD}" >&2
        exit 1
    fi

    local NUM_CHUNKS FILENAME MIMETYPE
    NUM_CHUNKS=$(echo "$META" | grep -oE 'chunks=[0-9]+' | cut -d= -f2)
    FILENAME=$(echo "$META" | grep -oE 'filename=[^ ]+' | cut -d= -f2)
    MIMETYPE=$(echo "$META" | grep -oE 'mimetype=[^ ]+' | cut -d= -f2)

    if [[ -z "$NUM_CHUNKS" || "$NUM_CHUNKS" -eq 0 ]]; then
        echo "Error: could not parse chunks= from record: $META" >&2
        exit 1
    fi

    if [[ -z "$FILENAME" ]]; then
        echo "Error: could not parse filename= from record: $META" >&2
        exit 1
    fi

    echo "Found ${NUM_CHUNKS} chunks. filename=${FILENAME} mimetype=${MIMETYPE:-unknown}" >&2
    echo "Fetching..." >&2

    # Fetch each chunk in order and concatenate
    local B64=""
    for (( i=0; i<NUM_CHUNKS; i++ )); do
        local CHUNK_RECORD="_${i}.${RECORD}"
        local CHUNK
        CHUNK=$(lookup "$CHUNK_RECORD")

        if [[ -z "$CHUNK" ]]; then
            echo "Error: empty response for ${CHUNK_RECORD}" >&2
            exit 1
        fi

        B64+="$CHUNK"
        printf "\r  chunk %d/%d" "$((i+1))" "$NUM_CHUNKS" >&2
    done
    echo "" >&2

    # Decode and write using the original filename
    echo "$B64" | base64 -d > "$FILENAME"
    echo "Decoded ${MIMETYPE:-unknown} written to ${FILENAME} ($(wc -c < "$FILENAME" | tr -d ' ') bytes)" >&2
}

# --- main -----------------------------------------------------------------

COMMAND="${1:-}"
shift || true

case "$COMMAND" in
    encode) encode "$@" ;;
    decode) decode "$@" ;;
    *)      usage ;;
esac
