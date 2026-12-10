#!/bin/bash
set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: build_and_run.sh [COMMAND] [Debug|Release] [OPTION] [--universal]

Arguments may appear in any order. Defaults are run and Debug.

  run            Build, check, and open the local ad hoc-signed app.
  build          Build and check without opening the app. Aliases: --build, --build-only.
  signed-build   Build and verify with Apple Development signing, without opening the app.
  signed-run     Build, verify, and open the Apple Development-signed app.
  test           Run the native Xcode tests with testability enabled.

  --debug        Load the app in Xcode's LLDB. Enter run at the debugger prompt.
  --logs         Relaunch and stream app and status service logs.
  --telemetry    Relaunch and stream local logs for the app's logging subsystem.
  --verify       Run native tests, then build, launch, and check exact-path startup.
  --install      Install a verified Apple Development build in /Applications.
  --universal    Build both arm64 and x86_64.
  -h, --help     Show this usage.

Use one of --debug, --logs, --telemetry, or --verify with run.
Use --install only with signed-build or signed-run.
Set APPLE_DEVELOPMENT_TEAM to select a team if Xcode has none configured.

Examples:
  build_and_run.sh Release --universal --build-only
  build_and_run.sh --verify Debug
  build_and_run.sh signed-build Release --install
USAGE
}

usage_error() {
    printf 'error: %s\n\n' "$*" >&2
    usage >&2
    exit 64
}

fail() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

MODE=""
CONFIGURATION=""
OPTION=""
UNIVERSAL=0
for argument in "$@"; do
    case "$argument" in
        run|build|signed-build|signed-run|test|--build|--build-only)
            [[ -z "$MODE" ]] || usage_error "Choose one command."
            case "$argument" in
                --build|--build-only) MODE="build" ;;
                *) MODE="$argument" ;;
            esac
            ;;
        Debug|Release)
            [[ -z "$CONFIGURATION" ]] || usage_error "Choose one configuration."
            CONFIGURATION="$argument"
            ;;
        --debug|--logs|--telemetry|--verify|--install|-h|--help)
            [[ -z "$OPTION" ]] || usage_error "Choose one action option."
            OPTION="$argument"
            ;;
        --universal)
            [[ "$UNIVERSAL" == 0 ]] || usage_error "Pass --universal once."
            UNIVERSAL=1
            ;;
        debug|logs|telemetry|verify|install) usage_error "Use --$argument for this option." ;;
        *) usage_error "Unknown argument: $argument" ;;
    esac
done
MODE="${MODE:-run}"
CONFIGURATION="${CONFIGURATION:-Debug}"
case "$OPTION:$MODE" in
    -h:*|--help:*) usage; exit 0 ;;
    :*|--debug:run|--logs:run|--telemetry:run|--verify:run|--install:signed-build|--install:signed-run) ;;
    --install:*) usage_error "Use --install with signed-build or signed-run." ;;
    *) usage_error "Use $OPTION alone or with run." ;;
esac

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT_DIR"
APP_NAME="iCloudDriveManager"
PUBLIC_BUNDLE_NAME="iCloud Drive Manager.app"
BUNDLE_ID="com.local.iCloudDriveManager"
BUNDLE_DIR="$ROOT_DIR/dist"
DERIVED_DATA="$ROOT_DIR/.build/Xcode"
TEAM=""
SIGNED=0
case "$MODE" in
    signed-build|signed-run)
        SIGNED=1
        BUNDLE_DIR="$ROOT_DIR/dist/signed/$CONFIGURATION"
        DERIVED_DATA="$ROOT_DIR/.build/XcodeSigned"
        ;;
esac
APP_BUNDLE="$BUNDLE_DIR/$PUBLIC_BUNDLE_NAME"
LEGACY_BUNDLE="$BUNDLE_DIR/$APP_NAME.app"
BUILD_ARGS=(
    -project "$ROOT_DIR/iCloudDriveManager.xcodeproj"
    -scheme "$APP_NAME"
    -configuration "$CONFIGURATION"
    -destination 'platform=macOS'
    -derivedDataPath "$DERIVED_DATA"
    -clonedSourcePackagesDirPath "$ROOT_DIR/.build/SourcePackages"
)
if [[ "$UNIVERSAL" == 1 ]]; then
    BUILD_ARGS+=("ARCHS=arm64 x86_64" ONLY_ACTIVE_ARCH=NO)
fi
if [[ "$SIGNED" == 1 ]]; then
    TEAM="${APPLE_DEVELOPMENT_TEAM:-}"
    if [[ -z "$TEAM" ]]; then
        TEAM="$(xcodebuild "${BUILD_ARGS[@]}" -showBuildSettings | awk -v target="$APP_NAME" '
            /^Build settings for / { app = ($0 ~ (" target " target ":$")) }
            app && $1 == "DEVELOPMENT_TEAM" && $2 == "=" { print $3; app = 0 }
        ')"
    fi
    [[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]] ||
        fail "Configure the target's development team in Xcode or set APPLE_DEVELOPMENT_TEAM to a 10-character team ID."
    BUILD_ARGS+=(
        CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES 'CODE_SIGN_IDENTITY=Apple Development'
        "DEVELOPMENT_TEAM=$TEAM" ENABLE_DEBUG_DYLIB=NO 'OTHER_CODE_SIGN_FLAGS=--options runtime --timestamp=none'
    )
fi

require_app_slot() {
    local processes executable bundle identifier purpose="$1"
    processes="$(ps -axww -o comm=)" || fail "Could not check running processes."
    while IFS= read -r executable; do
        [[ "$executable" == */Contents/MacOS/"$APP_NAME" ]] || continue
        bundle="${executable%/Contents/MacOS/"$APP_NAME"}"
        identifier="$(plutil -extract CFBundleIdentifier raw -o - "$bundle/Contents/Info.plist" 2>/dev/null)" || continue
        [[ "$identifier" != "$BUNDLE_ID" ]] || fail "Quit the app at $bundle before $purpose."
    done <<< "$processes"
}

run_tests() {
    require_app_slot "running the hosted Xcode tests"
    xcodebuild "${BUILD_ARGS[@]}" -parallel-testing-enabled NO ENABLE_TESTABILITY=YES test
}

if [[ "$MODE" == "test" ]]; then
    run_tests
    exit
fi

app_pids() {
    local executable="$1/Contents/MacOS/$APP_NAME"
    ps -axww -o pid= -o comm= | while read -r process_id process_path; do
        if [[ "$process_path" == "$executable" ]]; then
            printf '%s\n' "$process_id"
        fi
    done
}

stop_app() {
    local bundle="$1" pids pid attempt
    pids="$(app_pids "$bundle")" || fail "Could not check running processes."
    [[ -n "$pids" ]] || return 0
    for pid in $pids; do
        if [[ "$(ps -p "$pid" -o comm=)" == "$bundle/Contents/MacOS/$APP_NAME" ]]; then
            kill "$pid" 2>/dev/null || true
        fi
    done
    for ((attempt = 0; attempt < 50; attempt++)); do
        pids="$(app_pids "$bundle")" || fail "Could not check whether the app exited."
        [[ -n "$pids" ]] || return 0
        sleep 0.1
    done
    fail "Quit the running app at $bundle before replacing it."
}

stop_staged_app() {
    stop_app "$APP_BUNDLE"
    stop_app "$LEGACY_BUNDLE"
}

require_inactive() {
    local pids
    pids="$(app_pids "$1")" || fail "Could not check running processes."
    [[ -z "$pids" ]] || fail "Quit the running app at $1 before replacing it."
}

verify_bundle() {
    local bundle="$1" service="$1/Contents/XPCServices/ICloudStatusService.xpc" target details
    [[ -x "$bundle/Contents/MacOS/$APP_NAME" ]] || fail "The native build is missing its app executable."
    [[ -x "$service/Contents/MacOS/ICloudStatusService" ]] ||
        fail "The native build is missing its embedded iCloud status service."
    codesign --verify --deep --strict "$bundle"
    if [[ "$SIGNED" == 1 ]]; then
        for target in "$bundle" "$service"; do
            codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$TEAM\"" "$target"
            details="$(codesign -dvv "$target" 2>&1)"
            grep -q '^Authority=Apple Development:' <<< "$details" ||
                fail "No Apple Development signature on $target."
        done
    fi
}

install_app() (
    local installed="$1" staging version differences
    staging="$(mktemp -d "${TMPDIR:-/tmp}/iCloudDriveManager-install.XXXXXXXX")"
    trap 'rm -rf "$staging"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    mkdir "$staging/payload"
    ditto "$APP_BUNDLE" "$staging/payload/$PUBLIC_BUNDLE_NAME"
    version="$(plutil -extract CFBundleVersion raw -o - "$APP_BUNDLE/Contents/Info.plist")"
    cat >"$staging/components.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><array><dict>
    <key>RootRelativeBundlePath</key><string>$PUBLIC_BUNDLE_NAME</string>
    <key>BundleIsRelocatable</key><false/>
    <key>BundleIsVersionChecked</key><false/>
    <key>BundleHasStrictIdentifier</key><true/>
    <key>BundleOverwriteAction</key><string>upgrade</string>
</dict></array></plist>
PLIST
    pkgbuild --root "$staging/payload" --component-plist "$staging/components.plist" \
        --identifier "$BUNDLE_ID.local-install" --version "$version" \
        --install-location /Applications "$staging/$APP_NAME.pkg"
    sudo /usr/sbin/installer -pkg "$staging/$APP_NAME.pkg" -target /
    verify_bundle "$installed"
    differences="$(rsync -rlcni --delete --exclude=.DS_Store -- "$APP_BUNDLE/" "$installed/")"
    [[ -z "$differences" ]] || fail "Installed bundle differs from $APP_BUNDLE: $differences"
    printf 'Verified installed app: %s\n' "$installed"
)

if [[ "$OPTION" == --verify ]]; then
    stop_staged_app
    run_tests
fi
xcodebuild "${BUILD_ARGS[@]}" build
BUILD_APP="$DERIVED_DATA/Build/Products/$CONFIGURATION/$APP_NAME.app"

# Check the staged product before stopping an app or replacing a generated bundle.
STAGING_DIR="$(mktemp -d "$ROOT_DIR/.build/app-staging.XXXXXX")"
CANDIDATE="$STAGING_DIR/$PUBLIC_BUNDLE_NAME"
ditto "$BUILD_APP" "$CANDIDATE"
verify_bundle "$CANDIDATE"
case "$MODE" in
    build|signed-build) require_inactive "$APP_BUNDLE" ;;
    *) stop_staged_app ;;
esac
mkdir -p "$BUNDLE_DIR"
if [[ -e "$APP_BUNDLE" ]]; then
    mv "$APP_BUNDLE" "$STAGING_DIR/previous.app"
fi
if ! mv "$CANDIDATE" "$APP_BUNDLE"; then
    if [[ -e "$STAGING_DIR/previous.app" && ! -e "$APP_BUNDLE" ]]; then
        mv "$STAGING_DIR/previous.app" "$APP_BUNDLE"
    fi
    fail "Could not stage $APP_BUNDLE."
fi
printf 'Built and checked: %s\n' "$APP_BUNDLE"

LAUNCH_BUNDLE="$APP_BUNDLE"
if [[ "$OPTION" == --install ]]; then
    LAUNCH_BUNDLE="/Applications/$PUBLIC_BUNDLE_NAME"
    require_inactive "$LAUNCH_BUNDLE"
    install_app "$LAUNCH_BUNDLE"
fi
case "$MODE" in
    build|signed-build) exit 0 ;;
esac
require_app_slot "launching this build"
if [[ "$OPTION" == --debug ]]; then
    exec xcrun lldb -- "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
fi
open -n "$LAUNCH_BUNDLE"
case "$OPTION" in
    --verify)
        for ((attempt = 0; attempt <= 10; attempt++)); do
            running="$(app_pids "$LAUNCH_BUNDLE")" || fail "Could not check app startup."
            if [[ -n "$running" ]]; then
                printf 'Launch verified: %s is running.\n' "$LAUNCH_BUNDLE"
                exit 0
            fi
            if ((attempt < 10)); then sleep 1; fi
        done
        fail "App process at $LAUNCH_BUNDLE did not start within 10 seconds."
        ;;
    --logs)
        exec log stream --info --style compact --predicate "process IN {\"$APP_NAME\", \"ICloudStatusService\"}"
        ;;
    --telemetry)
        exec log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
        ;;
esac
