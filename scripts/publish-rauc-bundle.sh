#!/bin/bash
# Publish a RAUC bundle, the EdgeFirst root CA and optionally a full-disk image
# to the EdgeFirst repo.
#
#   publish-rauc-bundle.sh [--version VERSION] MACHINE DEPLOY_DIR [VENDOR]
#
# Layout under the vendor prefix:
#
#   phytec/edgefirst-root.crt.pem                   trust anchor, for reference
#   phytec/<machine>/<bundle>.raucb                 immutable, content-addressed
#   phytec/<machine>/latest.json                    the pointer devices poll
#
# With --version, the release image is published as well, keyed on the release
# version rather than the build stamp so the bytes behind a URL never change:
#
#   phytec/<machine>/<version>/<image>-<version>.rootfs.partup
#   phytec/<machine>/<version>/<image>-<version>.rootfs.partup.sha256
#
# The image is how a board is brought onto RAUC in the first place. RAUC writes
# the inactive slot of an existing A/B layout and cannot repartition a running
# system, so a board not already running the layout has to be installed from
# the .partup with `partup install`. There is no .wic.xz: the RAUC distro drops
# wic from IMAGE_FSTYPES and sets PARTUP_LAYOUT_CONFIG to layout-rauc.yaml.
#
# Devices install updates straight from https://repo.edgefirst.ai/... : RAUC
# streams the bundle over HTTP range requests, so the bucket needs no update
# server. The prefix is anonymously readable, which is why no signed URLs are
# involved -- CloudFront re-evaluates a signed URL's expiry on every range
# request, and a streamed install is thousands of them.
set -euo pipefail

usage() {
    echo "usage: publish-rauc-bundle.sh [--version VERSION] MACHINE DEPLOY_DIR [VENDOR]" >&2
    exit 1
}

VERSION=""
while [ $# -gt 0 ]; do
    case "$1" in
        --version) VERSION="${2:?--version needs a value}"; shift 2 ;;
        --version=*) VERSION="${1#--version=}"; shift ;;
        -h|--help) usage ;;
        --) shift; break ;;
        -*) echo "unknown option: $1" >&2; usage ;;
        *) break ;;
    esac
done

MACHINE="${1:-}"; DEPLOY_DIR="${2:-}"; VENDOR="${3:-phytec}"
[ -n "$MACHINE" ] && [ -n "$DEPLOY_DIR" ] || usage

# A release version names a directory and goes into latest.json, so keep it to
# what the artifact map defines: YYYY.MM.PATCH with an optional -rcN.
if [ -n "$VERSION" ] && ! [[ "$VERSION" =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]+(-rc[0-9]+)?$ ]]; then
    echo "version '$VERSION' is not YYYY.MM.PATCH[-rcN]" >&2
    exit 1
fi

BUCKET="s3://edgefirst-repo/$VENDOR"
BASE_URL="https://repo.edgefirst.ai/$VENDOR"
DISTRIBUTION_ID="ENV44D23AY6RF"
CA_DIR="${EDGEFIRST_CERT_PATH:-$HOME/edgefirst-ca}"

BUNDLE_STEM="phytec-headless-bundle"
IMAGE_STEM="phytec-headless-image"

# Resolve the newest real bundle, not the unversioned symlink.
BUNDLE="$(readlink -f "$DEPLOY_DIR/$BUNDLE_STEM-$MACHINE.raucb")"
[ -f "$BUNDLE" ] || { echo "no bundle for $MACHINE in $DEPLOY_DIR" >&2; exit 1; }
BUNDLE_NAME="$(basename "$BUNDLE")"

SHA="$(sha256sum "$BUNDLE" | cut -d' ' -f1)"
SIZE="$(stat -c%s "$BUNDLE")"
BUILD="$(sed -n 's/.*-\([0-9]\{14\}\)\.raucb$/\1/p' <<<"$BUNDLE_NAME")"
NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

echo "==> $BUNDLE_NAME  ($(numfmt --to=iec "$SIZE"), sha256 ${SHA:0:16}...)"

IMAGE=""
if [ -n "$VERSION" ]; then
    IMAGE="$(readlink -f "$DEPLOY_DIR/$IMAGE_STEM-$MACHINE.rootfs.partup")"
    [ -f "$IMAGE" ] || { echo "no .partup image for $MACHINE in $DEPLOY_DIR" >&2; exit 1; }
    IMAGE_NAME="$IMAGE_STEM-$MACHINE-$VERSION.rootfs.partup"
    IMAGE_KEY="$MACHINE/$VERSION/$IMAGE_NAME"

    # A published release is never rewritten; a fix is the next PATCH.
    if [ -n "$(aws s3 ls "$BUCKET/$IMAGE_KEY" 2>/dev/null)" ]; then
        echo "$BASE_URL/$IMAGE_KEY already published; use the next version" >&2
        exit 1
    fi

    IMAGE_SHA="$(sha256sum "$IMAGE" | cut -d' ' -f1)"
    IMAGE_SIZE="$(stat -c%s "$IMAGE")"
    echo "==> $IMAGE_NAME  ($(numfmt --to=iec "$IMAGE_SIZE"), sha256 ${IMAGE_SHA:0:16}...)"
fi

# The bundle filename carries its build stamp, so it never changes under a
# given URL and can be cached forever.
aws s3 cp "$BUNDLE" "$BUCKET/$MACHINE/$BUNDLE_NAME" \
    --content-type application/octet-stream \
    --cache-control "public, max-age=31536000, immutable" \
    --only-show-errors

if [ -n "$IMAGE" ]; then
    aws s3 cp "$IMAGE" "$BUCKET/$IMAGE_KEY" \
        --content-type application/octet-stream \
        --cache-control "public, max-age=31536000, immutable" \
        --only-show-errors

    # Named for the published file so `sha256sum -c` works on the download.
    TMPSUM="$(mktemp -d)"; trap 'rm -rf "$TMPSUM"' EXIT
    printf '%s  %s\n' "$IMAGE_SHA" "$IMAGE_NAME" > "$TMPSUM/sha256"
    aws s3 cp "$TMPSUM/sha256" "$BUCKET/$IMAGE_KEY.sha256" \
        --content-type text/plain \
        --cache-control "public, max-age=31536000, immutable" \
        --only-show-errors
fi

aws s3 cp "$CA_DIR/root/edgefirst-root.crt.pem" "$BUCKET/edgefirst-root.crt.pem" \
    --content-type application/x-pem-file \
    --cache-control "public, max-age=300" \
    --only-show-errors

# latest.json is the only mutable object, so it gets a short TTL. Cache it like
# the bundle and devices keep installing the previous release.
TMP="$(mktemp -d)"
{
    echo '{'
    echo "  \"machine\": \"$MACHINE\","
    echo "  \"compatible\": \"$MACHINE\","
    [ -n "$VERSION" ] && echo "  \"version\": \"$VERSION\","
    echo "  \"build\": \"$BUILD\","
    echo "  \"bundle\": \"$BASE_URL/$MACHINE/$BUNDLE_NAME\","
    echo "  \"sha256\": \"$SHA\","
    echo "  \"size\": $SIZE,"
    if [ -n "$IMAGE" ]; then
        echo "  \"image\": {"
        echo "    \"url\": \"$BASE_URL/$IMAGE_KEY\","
        echo "    \"sha256\": \"$IMAGE_SHA\","
        echo "    \"size\": $IMAGE_SIZE"
        echo "  },"
    fi
    echo "  \"published\": \"$NOW\","
    echo "  \"keyring\": \"$BASE_URL/edgefirst-root.crt.pem\""
    echo '}'
} > "$TMP/latest.json"
python3 -m json.tool "$TMP/latest.json" >/dev/null

aws s3 cp "$TMP/latest.json" "$BUCKET/$MACHINE/latest.json" \
    --content-type application/json \
    --cache-control "public, max-age=60, must-revalidate" \
    --only-show-errors
rm -rf "$TMP"

# Only the mutable paths need invalidating; the bundle and image URLs are new
# every build and every release.
aws cloudfront create-invalidation \
    --distribution-id "$DISTRIBUTION_ID" \
    --paths "/$VENDOR/$MACHINE/latest.json" "/$VENDOR/edgefirst-root.crt.pem" \
    --query 'Invalidation.Id' --output text

echo "==> published $BASE_URL/$MACHINE/$BUNDLE_NAME"
[ -n "$IMAGE" ] && echo "    image     $BASE_URL/$IMAGE_KEY"
echo "    pointer   $BASE_URL/$MACHINE/latest.json"
