#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")"
APP="$PWD/dist/QuotaTile.app"
# Read-only transition source; never rename, replace or delete the accepted legacy app.
LEGACY_APP="$PWD/dist/Codex Usage.app"
BUILD_ARGUMENTS=("$@")
ICON_CHOICES=(midnight light-frosted boreal graphite)
ICON_RESOURCES=(TwinHorizonMidnight TwinHorizonLightFrosted TwinHorizonBoreal TwinHorizonGraphite)
resource_for_choice() {
    local index
    for index in "${!ICON_CHOICES[@]}"; do
        if [[ "${ICON_CHOICES[$index]}" == "$1" ]]; then
            printf '%s\n' "${ICON_RESOURCES[$index]}"
            return 0
        fi
    done
    return 1
}

usage() {
    printf '%s\n' 'Usage: ./build-app.sh [--fixed-icon [--local-test | --developer-id SHA1]] [--icon midnight|light-frosted|boreal|graphite]' \
        'Default: build four signed icon variants in dist/. Keep the previous packaged choice unless --icon is supplied.' \
        'Fixed icon: create a new dist-fixed/QuotaTile.app for arm64 with one icon (Midnight by default), signed ad hoc.' \
        'Local test: use a separate app identifier and preferences for an isolated test copy.' \
        'Developer ID: fixed release only; supply the exact 40-hex certificate fingerprint. No automatic selection or fallback.'
}

ICON_CHOICE=""
FIXED_ICON=false
LOCAL_TEST=false
DEVELOPER_ID=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --fixed-icon)
            [[ "$FIXED_ICON" == false ]] || { usage >&2; exit 2; }
            FIXED_ICON=true
            shift
            ;;
        --local-test)
            [[ "$LOCAL_TEST" == false ]] || { usage >&2; exit 2; }
            LOCAL_TEST=true
            shift
            ;;
        --developer-id)
            [[ $# -ge 2 && -z "$DEVELOPER_ID" && "$2" =~ ^[[:xdigit:]]{40}$ ]] || { usage >&2; exit 2; }
            DEVELOPER_ID="$2"
            shift 2
            ;;
        --icon)
            if [[ $# -lt 2 || -n "$ICON_CHOICE" ]]; then
                printf '%s\n' 'Supply --icon once with midnight, light-frosted, boreal or graphite.' >&2
                usage >&2
                exit 2
            fi
            if ! resource_for_choice "$2" >/dev/null; then
                printf 'Unsupported application icon: %s\n' "$2" >&2; usage >&2; exit 2
            fi
            ICON_CHOICE="$2"
            shift 2
            ;;
        *) printf 'Unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done
[[ "$LOCAL_TEST" == false || "$FIXED_ICON" == true ]] || { usage >&2; exit 2; }
[[ -z "$DEVELOPER_ID" || ( "$FIXED_ICON" == true && "$LOCAL_TEST" == false ) ]] || { usage >&2; exit 2; }

reject() { printf '%s\n' "$1" >&2; exit 1; }
owned_directory() {
    [[ ! -L "$1" && -d "$1" && -O "$1" ]] || reject "Unsafe package directory: $1"
    local mode
    mode="$(/usr/bin/stat -f '%Lp' "$1")"
    (( (8#$mode & 0022) == 0 )) || reject "Package directory must not be writable by other users: $1"
}
private_directory() {
    owned_directory "$1"
    [[ "$(/usr/bin/stat -f '%Lp' "$1")" == 700 ]] || reject "Package variant directory must have mode 0700: $1"
}
stage_app() {
    local bundle="$1" resource="$2"
    mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
    cp "$BIN_DIR/CodexUsage" "$bundle/Contents/MacOS/CodexUsage"
    cp Resources/Info.plist "$bundle/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile $resource" "$bundle/Contents/Info.plist"
    cp -R "$RESOURCE_BUNDLE" "$bundle/Contents/Resources/"
    cp LICENSE THIRD_PARTY_NOTICES.md "$bundle/Contents/Resources/"
}
sign_app() {
    local bundle="$1" identity="$2" identifier="${3:-local.personal.CodexUsage}"
    [[ -z "$(/usr/bin/find "$bundle" -type l -print -quit)" ]] || reject 'Staged bundles must not contain symbolic links.'
    /usr/bin/codesign --force --options runtime --identifier "$identifier" --sign "$identity" "$bundle"
    /usr/bin/codesign --verify --strict --deep --all-architectures "$bundle"
}
build_fixed() {
    local output="$PWD/dist-fixed" resource staged_app identifier=io.github.romanmorin.quotatile
    owned_directory "$PWD"
    [[ ! -e "$output" && ! -L "$output" ]] || reject "Fixed output already exists: $output"
    [[ -f Tools/PublishFixedPackage/main.swift && ! -L Tools/PublishFixedPackage/main.swift ]] || reject 'Missing or linked fixed package publication tool.'
    [[ "${CODE_SIGN_IDENTITY:--}" == - ]] || reject 'Fixed packages require explicit --developer-id for distribution signing; unset CODE_SIGN_IDENTITY.'
    if [[ -n "$DEVELOPER_ID" ]]; then
        [[ -f Tools/package-fixed-release.py && ! -L Tools/package-fixed-release.py ]] || reject 'Missing or linked fixed release verifier.'
    fi
    resource="$(resource_for_choice "${ICON_CHOICE:-midnight}")"
    [[ -f "Resources/AppIcons/$resource.icns" && ! -L "Resources/AppIcons/$resource.icns" ]] || reject 'Missing or linked approved artwork.'
    umask 077
    swift build -c release --arch arm64 --product CodexUsage -Xlinker -S
    BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
    RESOURCE_BUNDLE="$BIN_DIR/CodexUsage_CodexUsage.bundle"
    [[ -d "$RESOURCE_BUNDLE" && ! -L "$RESOURCE_BUNDLE" ]] || reject 'Missing application translations resource bundle.'
    [[ -f "$BIN_DIR/CodexUsage" && ! -L "$BIN_DIR/CodexUsage" ]] || reject 'Missing CodexUsage build product.'
    [[ "$(/usr/bin/lipo -archs "$BIN_DIR/CodexUsage")" == arm64 ]] || reject 'Fixed package requires an arm64-only executable.'
    STAGING="$(mktemp -d "$PWD/.fixed-stage.XXXXXX")"
    private_directory "$STAGING"
    trap 'if [[ "$STAGING" == "$PWD/".fixed-stage.* && ! -L "$STAGING" && -d "$STAGING" && -O "$STAGING" ]]; then /bin/rm -rf "$STAGING"; fi' EXIT
    staged_app="$STAGING/QuotaTile.app"
    stage_app "$staged_app" "$resource"
    /usr/libexec/PlistBuddy -c 'Add :QuotaTilePackageMode string fixed-icon' "$staged_app/Contents/Info.plist"
    if [[ "$LOCAL_TEST" == true ]]; then
        identifier=local.personal.CodexUsage.LocalTest
        /usr/libexec/PlistBuddy -c 'Set :CFBundleName QuotaTile Local Test' "$staged_app/Contents/Info.plist"
        /usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName QuotaTile Local Test' "$staged_app/Contents/Info.plist"
    fi
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $identifier" "$staged_app/Contents/Info.plist"
    cp "Resources/AppIcons/$resource.icns" "$staged_app/Contents/Resources/"
    if [[ -n "$DEVELOPER_ID" ]]; then
        # --sign precedes --options, as required by codesign. No --deep signing,
        # inherited entitlements, automatic identity selection or ad-hoc fallback.
        /usr/bin/codesign --force --sign "$DEVELOPER_ID" --options runtime --timestamp --identifier "$identifier" "$staged_app"
        python3 Tools/package-fixed-release.py verify "$staged_app" --stage submission --developer-id "$DEVELOPER_ID"
    else
        sign_app "$staged_app" - "$identifier"
    fi
    /usr/bin/swift Tools/PublishFixedPackage/main.swift "${STAGING##*/}"
    trap - EXIT
    printf 'Built %s/QuotaTile.app (fixed application icon: %s)\n' "$output" "$resource"
}

if [[ "$FIXED_ICON" == true ]]; then
    build_fixed
    exit 0
fi

check_not_running() {
    local processes
    if ! processes="$(/bin/ps -axo comm=)"; then
        printf '%s\n' 'Cannot inspect running applications. Run the build from Terminal with normal macOS permissions.' >&2
        exit 1
    fi
    if /usr/bin/awk -v exact="$APP/Contents/MacOS/CodexUsage" -v legacy="$LEGACY_APP/Contents/MacOS/CodexUsage" '$0 == exact || $0 == legacy { found=1 } END { exit !found }' <<< "$processes"; then
        printf '%s\n' 'The utility is running from dist/. Choose Quit in its menu, then rerun ./build-app.sh. No application was stopped.' >&2
        exit 1
    fi
}
[[ -f Tools/BuildLease/main.swift && ! -L Tools/BuildLease/main.swift ]] || reject 'Missing or linked build lease tool.'
[[ ! -L dist ]] || reject 'Package paths must not be symbolic links.'
if [[ -e dist ]]; then owned_directory "$PWD/dist"; fi
umask 077
mkdir -p dist
owned_directory "$PWD/dist"
verify_build_lease() {
    /usr/bin/swift Tools/BuildLease/main.swift --verify "$PWD"
}
if [[ "${CODEX_USAGE_BUILD_LEASE:-}" == inherited ]]; then
    # The marker alone is never authority: authenticate both inherited descriptors.
    verify_build_lease
else
    # Re-exec under the same lock used by the GUI and its icon-switch helper.
    check_not_running
    if [[ ${#BUILD_ARGUMENTS[@]} -gt 0 ]]; then
        exec /usr/bin/swift Tools/BuildLease/main.swift --acquire "$PWD" "${BUILD_ARGUMENTS[@]}"
    else
        exec /usr/bin/swift Tools/BuildLease/main.swift --acquire "$PWD"
    fi
fi
unset CODEX_USAGE_BUILD_LEASE
[[ ! -L dist && ! -L "$APP" ]] || reject 'Package paths must not be symbolic links.'
if [[ -e dist ]]; then owned_directory "$PWD/dist"; fi
if [[ -e "$APP" ]]; then
    owned_directory "$APP"
    [[ -z "$(/usr/bin/find "$APP" -type l -print -quit)" ]] || reject 'Previous application bundle must not contain symbolic links.'
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/Info.plist)"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+)*$ && "$BUILD" =~ ^[0-9]+$ ]] || reject 'Invalid package version or build.'
# The filename transition must not overwrite variants belonging to the retained app.
if [[ -e "$LEGACY_APP" || -L "$LEGACY_APP" ]]; then
    owned_directory "$LEGACY_APP"
    [[ -z "$(/usr/bin/find "$LEGACY_APP" -type l -print -quit)" ]] || reject 'Legacy application bundle must not contain symbolic links.'
    /usr/bin/codesign --verify --strict --deep --all-architectures "$LEGACY_APP"
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$LEGACY_APP/Contents/Info.plist")" == local.personal.CodexUsage ]] || reject 'Legacy application identifier is unrecognized.'
    LEGACY_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$LEGACY_APP/Contents/Info.plist")"
    LEGACY_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$LEGACY_APP/Contents/Info.plist")"
    [[ "$LEGACY_VERSION-$LEGACY_BUILD" != "$VERSION-$BUILD" ]] || reject 'QuotaTile needs a distinct version/build before replacing the legacy package; its signed variants must remain intact.'
fi
VARIANTS_ROOT="$PWD/dist/.CodexUsageIconVariants"
VARIANTS="$VARIANTS_ROOT/$VERSION-$BUILD"
if [[ -e "$VARIANTS_ROOT" || -L "$VARIANTS_ROOT" ]]; then private_directory "$VARIANTS_ROOT"; fi
if [[ -e "$VARIANTS" || -L "$VARIANTS" ]]; then
    private_directory "$VARIANTS"
    # Accept the complete legacy two-payload store or the complete current store.
    # A partial new store, unknown entry or linked payload is never cleaned up.
    STORE_CHOICES=("${ICON_CHOICES[@]}")
    if [[ ! -e "$VARIANTS/boreal.payload" && ! -L "$VARIANTS/boreal.payload" &&
          ! -e "$VARIANTS/graphite.payload" && ! -L "$VARIANTS/graphite.payload" ]]; then
        STORE_CHOICES=(midnight light-frosted)
    fi
    for entry in "$VARIANTS"/* "$VARIANTS"/.[!.]* "$VARIANTS"/..?*; do
        [[ -e "$entry" || -L "$entry" ]] || continue
        recognized=false
        for choice in "${STORE_CHOICES[@]}"; do
            if [[ "$entry" == "$VARIANTS/$choice.payload" ]]; then recognized=true; break; fi
        done
        [[ "$recognized" == true ]] || reject "Unrecognized variant-store content: $entry"
    done
    for choice in "${STORE_CHOICES[@]}"; do
        payload="$VARIANTS/$choice.payload"
        private_directory "$payload"
        [[ -z "$(/usr/bin/find "$payload" -type l -print -quit)" ]] || reject 'Variant payloads must not contain symbolic links.'
        [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$payload/Contents/Info.plist")" == "$VERSION" &&
           "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$payload/Contents/Info.plist")" == "$BUILD" &&
           "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$payload/Contents/Info.plist")" == local.personal.CodexUsage ]] || reject 'Previous variant metadata does not match this build.'
        /usr/bin/codesign --verify --strict --deep --all-architectures "$payload"
    done
fi

if [[ -z "$ICON_CHOICE" ]]; then
    PREVIOUS_APP="$APP"
    if [[ ! -e "$APP" && -e "$LEGACY_APP" ]]; then PREVIOUS_APP="$LEGACY_APP"; fi
    PREVIOUS_ICON="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$PREVIOUS_APP/Contents/Info.plist" 2>/dev/null || true)"
    ICON_CHOICE=midnight
    for index in "${!ICON_RESOURCES[@]}"; do
        if [[ "${ICON_RESOURCES[$index]}" == "$PREVIOUS_ICON" ]]; then ICON_CHOICE="${ICON_CHOICES[$index]}"; break; fi
    done
fi
ICON_RESOURCE="$(resource_for_choice "$ICON_CHOICE")"
for resource in "${ICON_RESOURCES[@]}"; do
    for extension in icns png; do
        [[ -f "Resources/AppIcons/$resource.$extension" && ! -L "Resources/AppIcons/$resource.$extension" ]] || reject "Missing or linked approved artwork: $resource.$extension"
    done
done

check_not_running
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
[[ -f "$BIN_DIR/CodexUsageIconHelper" && ! -L "$BIN_DIR/CodexUsageIconHelper" ]] || reject 'Missing CodexUsageIconHelper build product.'
[[ -f "$BIN_DIR/CodexUsage" && ! -L "$BIN_DIR/CodexUsage" ]] || reject 'Missing CodexUsage build product.'
umask 077
mkdir -p dist
owned_directory "$PWD/dist"
STAGING="$(mktemp -d "$PWD/dist/.build-stage.XXXXXX")"
private_directory "$STAGING"
APP_PUBLISHED=false
VARIANTS_PUBLISHED=false
COMMITTED=false
cleanup() {
    local status=$?
    if [[ "$COMMITTED" == false ]]; then
        # Roll back both destinations before deleting generated staging output.
        if [[ "$APP_PUBLISHED" == true ]]; then
            mv "$APP" "$STAGING/failed.app" || { printf 'Rollback retained at %s\n' "$STAGING" >&2; return 1; }
        fi
        if [[ -e "$STAGING/previous.app" ]]; then
            mv "$STAGING/previous.app" "$APP" || { printf 'Rollback retained at %s\n' "$STAGING" >&2; return 1; }
        fi
        if [[ "$VARIANTS_PUBLISHED" == true ]]; then
            mv "$VARIANTS" "$STAGING/failed-variants" || { printf 'Rollback retained at %s\n' "$STAGING" >&2; return 1; }
        fi
        if [[ -e "$STAGING/previous-variants" ]]; then
            mv "$STAGING/previous-variants" "$VARIANTS" || { printf 'Rollback retained at %s\n' "$STAGING" >&2; return 1; }
        fi
    fi
    [[ "$STAGING" == "$PWD/dist/".build-stage.* && ! -L "$STAGING" && -O "$STAGING" ]] || return 1
    rm -rf "$STAGING"
    return "$status"
}
trap cleanup EXIT
STAGED_APP="$STAGING/QuotaTile.app"
STAGED_VARIANTS="$STAGING/variants"
mkdir -m 700 "$STAGED_VARIANTS"
# Bundle.module looks for these resources inside the signed application.
RESOURCE_BUNDLE="$BIN_DIR/CodexUsage_CodexUsage.bundle"
[[ -d "$RESOURCE_BUNDLE" && ! -L "$RESOURCE_BUNDLE" ]] || reject 'Missing application translations resource bundle.'
cp "$BIN_DIR/CodexUsageIconHelper" "$STAGING/CodexUsageIconHelper"
/usr/bin/codesign --force --options runtime --identifier local.personal.CodexUsage.IconHelper --sign "${CODE_SIGN_IDENTITY:--}" "$STAGING/CodexUsageIconHelper"
/usr/bin/codesign --verify --strict --all-architectures "$STAGING/CodexUsageIconHelper"
for choice in "${ICON_CHOICES[@]}"; do
    resource="$(resource_for_choice "$choice")"
    bundle="$STAGING/$choice.app"
    stage_app "$bundle" "$resource"
    mkdir "$bundle/Contents/Helpers"
    cp "$STAGING/CodexUsageIconHelper" "$bundle/Contents/Helpers/CodexUsageIconHelper"
    for artwork in "${ICON_RESOURCES[@]}"; do
        cp "Resources/AppIcons/$artwork.icns" "Resources/AppIcons/$artwork.png" "$bundle/Contents/Resources/"
    done
    sign_app "$bundle" "${CODE_SIGN_IDENTITY:--}"
    mv "$bundle" "$STAGED_VARIANTS/$choice.payload"
    # An inert payload keeps its original complete bundle seal after renaming.
    /usr/bin/codesign --verify --strict --deep --all-architectures "$STAGED_VARIANTS/$choice.payload"
done
for choice in "${ICON_CHOICES[@]:1}"; do
    /usr/bin/cmp "$STAGED_VARIANTS/midnight.payload/Contents/_CodeSignature/CodeResources" "$STAGED_VARIANTS/$choice.payload/Contents/_CodeSignature/CodeResources"
    /usr/bin/cmp "$STAGED_VARIANTS/midnight.payload/Contents/Helpers/CodexUsageIconHelper" "$STAGED_VARIANTS/$choice.payload/Contents/Helpers/CodexUsageIconHelper"
    /usr/bin/diff -qr "$STAGED_VARIANTS/midnight.payload/Contents/Resources" "$STAGED_VARIANTS/$choice.payload/Contents/Resources"
done
cp -R "$STAGED_VARIANTS/$ICON_CHOICE.payload" "$STAGED_APP"
/usr/bin/codesign --verify --strict --deep --all-architectures "$STAGED_APP"
verify_build_lease
check_not_running
[[ ! -L "$APP" && ! -L "$VARIANTS_ROOT" && ! -L "$VARIANTS" ]] || reject 'Package paths changed to symbolic links during the build.'
mkdir -p "$VARIANTS_ROOT"
private_directory "$VARIANTS_ROOT"
if [[ -e "$APP" ]]; then mv "$APP" "$STAGING/previous.app"; fi
if [[ -e "$VARIANTS" ]]; then mv "$VARIANTS" "$STAGING/previous-variants"; fi
mv "$STAGED_VARIANTS" "$VARIANTS"
VARIANTS_PUBLISHED=true
mv "$STAGED_APP" "$APP"
APP_PUBLISHED=true
COMMITTED=true
printf 'Built %s (application icon: %s)\n' "$APP" "$ICON_RESOURCE"
