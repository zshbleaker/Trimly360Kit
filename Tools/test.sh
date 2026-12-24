#!/usr/bin/env bash
# Run the tests of the library on this Mac, or compile it for the other platforms.
#
#   Tools/test.sh                      all tests
#   Tools/test.sh --asan               under AddressSanitizer
#   Tools/test.sh --tsan               under ThreadSanitizer
#   Tools/test.sh --filter ByteSource  further arguments go to `swift test`
#   Tools/test.sh --platforms          compile only, for iOS, tvOS and visionOS devices
#   Tools/test.sh --example            build the example app for macOS and iOS
#
# Each sanitizer builds into a directory of its own under .build, so switching
# between them does not rebuild everything.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARGS=()
BUILD=".build"
SANITIZER=""
PLATFORMS=""
EXAMPLE=""

for argument in "$@"; do
    case "${argument}" in
        --asan | --tsan)
            if [[ -n "${SANITIZER}" ]]; then
                echo "test.sh: --asan and --tsan cannot be combined" >&2
                exit 2
            fi
            SANITIZER="${argument}"
            ;;
        --platforms) PLATFORMS="yes" ;;
        --example) EXAMPLE="yes" ;;
        *) ARGS+=("${argument}") ;;
    esac
done

if [[ -n "${PLATFORMS}" ]]; then
    if [[ -n "${SANITIZER}" || ${#ARGS[@]} -gt 0 ]]; then
        echo "test.sh: --platforms takes no other arguments" >&2
        exit 2
    fi
    cd "${ROOT}"
    for platform in iOS tvOS visionOS; do
        echo "test.sh: build for ${platform}"
        xcodebuild build -quiet -scheme Trimly360Kit -destination "generic/platform=${platform}" \
            -derivedDataPath "${ROOT}/.build/platforms"
    done
    exit 0
fi

if [[ -n "${EXAMPLE}" ]]; then
    if [[ -n "${SANITIZER}" || ${#ARGS[@]} -gt 0 ]]; then
        echo "test.sh: --example takes no other arguments" >&2
        exit 2
    fi
    for platform in macOS iOS; do
        echo "test.sh: build the example for ${platform}"
        # Without signing, so that no certificate is needed.
        xcodebuild build -quiet -project "${ROOT}/Examples/VideoInspector/VideoInspector.xcodeproj" \
            -scheme VideoInspector -destination "generic/platform=${platform}" \
            -derivedDataPath "${ROOT}/.build/example" CODE_SIGNING_ALLOWED=NO
    done
    exit 0
fi

case "${SANITIZER}" in
    --asan) ARGS+=(--sanitize=address); BUILD=".build/asan" ;;
    --tsan)
        ARGS+=(--sanitize=thread)
        BUILD=".build/tsan"
        export TSAN_OPTIONS="suppressions='${ROOT}/Tools/tsan-suppressions.txt'${TSAN_OPTIONS:+:${TSAN_OPTIONS}}"
        ;;
esac

swift test --package-path "${ROOT}" --scratch-path "${ROOT}/${BUILD}" ${ARGS[@]+"${ARGS[@]}"}
