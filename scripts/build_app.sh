#!/bin/bash
# Builds build/ChargeGuard.app from the Swift package.
#
#   scripts/build_app.sh [--scratch-path DIR] [--skip-intents] [--install-to-applications]
#
# Steps: release build of the app, helper and CLI → app icon (generated if missing) →
# bundle assembly (layout in docs/ARCHITECTURE.md) → App Intents metadata (best effort) →
# ad-hoc code signing → verification → summary.
#
# Safe to run repeatedly: the bundle is rebuilt from scratch every time. Nothing outside
# the repository is touched unless --install-to-applications is given.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="ChargeGuard"
APP_ID="com.chargeguard.app"
HELPER_ID="com.chargeguard.helper"
CLI_ID="com.chargeguard.cli"
MIN_MACOS="14.0"
TRIPLE="arm64-apple-macos${MIN_MACOS}"
BUILD_NUMBER="1"
# Keep the bundle version in sync with CGConstants.appVersion.
VERSION="$(sed -n 's/.*static let appVersion = "\([^"]*\)".*/\1/p' Sources/ChargeGuardShared/Constants.swift | head -n 1)"
VERSION="${VERSION:-1.3.2}"

APP="$ROOT/build/$APP_NAME.app"
CONTENTS="$APP/Contents"
RES="$CONTENTS/Resources"

SCRATCH=""
WITH_INTENTS=1
INSTALL_TO_APPS=0

usage() {
    cat <<EOF
Usage: scripts/build_app.sh [options]

Builds build/$APP_NAME.app (release configuration, ad-hoc signed).

Options:
  --scratch-path DIR         Swift build directory (default: .build)
  --skip-intents             Do not generate App Intents metadata
  --install-to-applications  Copy the finished app to /Applications/$APP_NAME.app
  -h, --help                 Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --scratch-path)
            [[ $# -ge 2 ]] || { echo "error: --scratch-path needs a directory" >&2; exit 2; }
            SCRATCH="$2"; shift 2 ;;
        --scratch-path=*) SCRATCH="${1#*=}"; shift ;;
        --skip-intents) WITH_INTENTS=0; shift ;;
        --install-to-applications) INSTALL_TO_APPS=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "error: unknown option '$1'" >&2; usage >&2; exit 2 ;;
    esac
done

if [[ -t 1 ]]; then BOLD=$'\033[1m'; RESET=$'\033[0m'; else BOLD=""; RESET=""; fi
step() { printf '\n%s==> %s%s\n' "$BOLD" "$*" "$RESET"; }
note() { printf '    %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

SWIFT_ARGS=(-c release)
if [[ -n "$SCRATCH" ]]; then SWIFT_ARGS+=(--scratch-path "$SCRATCH"); fi

command -v swift >/dev/null || die "swift not found. Install Xcode or the Xcode Command Line Tools."
[[ "$(uname -m)" == "arm64" ]] || warn "ChargeGuard targets Apple Silicon; building on $(uname -m)."

# ---------------------------------------------------------------------------------------
step "Building release binaries"
for product in ChargeGuardApp chargeguard-helper chargeguard; do
    note "swift build -c release --product $product"
    swift build "${SWIFT_ARGS[@]}" --product "$product"
done
BIN="$(swift build "${SWIFT_ARGS[@]}" --show-bin-path)"
for binary in ChargeGuardApp chargeguard-helper chargeguard; do
    [[ -x "$BIN/$binary" ]] || die "missing build product $BIN/$binary"
done

# ---------------------------------------------------------------------------------------
step "App icon"
if [[ -f Resources/AppIcon.icns ]]; then
    note "using Resources/AppIcon.icns"
else
    note "Resources/AppIcon.icns missing — generating it"
    swift scripts/make_icon.swift Resources build/icon
fi

# ---------------------------------------------------------------------------------------
step "Assembling $APP_NAME.app"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$RES"

install -m 0755 "$BIN/ChargeGuardApp" "$CONTENTS/MacOS/$APP_NAME"
install -m 0755 "$BIN/chargeguard-helper" "$RES/chargeguard-helper"
install -m 0755 "$BIN/chargeguard" "$RES/chargeguard"
install -m 0755 scripts/install-helper.sh "$RES/install-helper.sh"
install -m 0755 scripts/uninstall-helper.sh "$RES/uninstall-helper.sh"
install -m 0644 Resources/com.chargeguard.helper.plist "$RES/com.chargeguard.helper.plist"
install -m 0644 Resources/AppIcon.icns "$RES/AppIcon.icns"

YEAR="$(date +%Y)"
cat > "$CONTENTS/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>$APP_NAME</string>
	<key>CFBundleIdentifier</key>
	<string>$APP_ID</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$APP_NAME</string>
	<key>CFBundleDisplayName</key>
	<string>$APP_NAME</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$VERSION</string>
	<key>CFBundleVersion</key>
	<string>$BUILD_NUMBER</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleURLTypes</key>
	<array>
		<dict>
			<key>CFBundleURLName</key>
			<string>$APP_ID.url</string>
			<key>CFBundleTypeRole</key>
			<string>Editor</string>
			<key>CFBundleURLSchemes</key>
			<array>
				<string>chargeguard</string>
			</array>
		</dict>
	</array>
	<key>LSMinimumSystemVersion</key>
	<string>$MIN_MACOS</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.utilities</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
	<key>NSSupportsAutomaticGraphicsSwitching</key>
	<true/>
	<key>NSAppleEventsUsageDescription</key>
	<string>ChargeGuard asks for your administrator password through macOS when it installs or removes its charging helper.</string>
	<key>NSHumanReadableCopyright</key>
	<string>© $YEAR ChargeGuard contributors. Free and open software.</string>
</dict>
</plist>
EOF
printf 'APPL????' > "$CONTENTS/PkgInfo"
plutil -lint -s "$CONTENTS/Info.plist" || die "generated Info.plist is invalid"
plutil -lint -s "$RES/com.chargeguard.helper.plist" || die "Resources/com.chargeguard.helper.plist is invalid"

# ---------------------------------------------------------------------------------------
# App Intents metadata (best effort).
#
# Xcode normally runs appintentsmetadataprocessor, which needs the "const values" the Swift
# compiler extracts from types conforming to App Intents protocols. SwiftPM cannot emit those
# for a single target, so the module(s) that import AppIntents are compiled a second time,
# whole-module, only to produce <module>.swiftconstvalues (the object file is discarded).
# The resulting Contents/Resources/Metadata.appintents lets Shortcuts and Spotlight discover
# the app's actions without launching it first. On failure the app still works; its intents
# then only appear after the app has been launched once (runtime registration).
INTENTS_STATUS="skipped"
generate_intents_metadata() {
    local processor sdk toolchain xcode_build work modulemap
    processor="$(xcrun --find appintentsmetadataprocessor 2>/dev/null)" || {
        warn "appintentsmetadataprocessor not found (needs full Xcode) — skipping App Intents metadata"
        return 1
    }
    local modules=()
    for module in ChargeGuardUI ChargeGuardApp; do
        if grep -rqsE --include='*.swift' '^[[:space:]]*(@preconcurrency[[:space:]]+)?import[[:space:]]+AppIntents' "Sources/$module"; then
            modules+=("$module")
        fi
    done
    if [[ ${#modules[@]} -eq 0 ]]; then
        note "no App Intents in Sources/ChargeGuardUI or Sources/ChargeGuardApp — nothing to extract"
        INTENTS_STATUS="none found"
        return 0
    fi

    sdk="$(xcrun --show-sdk-path)"
    toolchain="$(cd "$(dirname "$(xcrun --find swift)")/../.." && pwd)"
    xcode_build="$(xcodebuild -version 2>/dev/null | awk '/Build version/ {print $3}')"
    [[ -n "$xcode_build" ]] || { warn "could not determine the Xcode build version"; return 1; }
    work="$ROOT/build/intents"
    rm -rf "$work"
    mkdir -p "$work"
    # C targets (e.g. CSMC) are imported by the Swift modules we depend on; describe each one
    # with a module map so the compiler can load them (SwiftPM generates these internally).
    local clang_flags=()
    for include_dir in "$ROOT"/Sources/*/include; do
        [[ -d "$include_dir" ]] || continue
        local c_module
        c_module="$(basename "$(dirname "$include_dir")")"
        modulemap="$work/$c_module.modulemap"
        printf 'module %s {\n    umbrella "%s"\n    export *\n}\n' "$c_module" "$include_dir" > "$modulemap"
        clang_flags+=(-Xcc "-fmodule-map-file=$modulemap" -Xcc "-I$include_dir")
    done

    # Protocols whose conformers the compiler records (the list Xcode passes).
    cat > "$work/protocols.json" <<'EOF'
["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider","_IntentValueRepresentable","_AssistantIntentsProvider","_GenerativeFunctionExtractable","IntentValueQuery","Resolver","AppExtension","ExtensionPointDefining"]
EOF

    # run_processor <module> <output-dir> [static-metadata-list]
    run_processor() {
        local args=(--output "$2" --toolchain-dir "$toolchain" --module-name "$1" --sdk-root "$sdk"
                    --xcode-version "$xcode_build" --platform-family macOS --deployment-target "$MIN_MACOS"
                    --target-triple "$TRIPLE" --source-file-list "$work/$1-sources.txt"
                    --swift-const-vals-list "$work/$1-constvalues.txt"
                    --force --deployment-aware-processing --no-app-shortcuts-localization)
        if [[ $# -ge 3 ]]; then args+=(--static-metadata-file-list "$3"); fi
        mkdir -p "$2"
        if ! "$processor" "${args[@]}" >> "$work/$1.log" 2>&1; then
            warn "appintentsmetadataprocessor failed for $1 (log: ${work#"$ROOT/"}/$1.log)"
            tail -n 15 "$work/$1.log" >&2 || true
            return 1
        fi
        [[ -f "$2/Metadata.appintents/extract.actionsdata" ]] || {
            warn "appintentsmetadataprocessor produced no metadata for $1"
            return 1
        }
    }

    # Pass 1: const values + standalone metadata for every module that uses App Intents.
    for module in "${modules[@]}"; do
        local sources="$work/$module-sources.txt" log="$work/$module.log"
        find "$ROOT/Sources/$module" -name '*.swift' | sort > "$sources"
        local files=()
        while IFS= read -r file; do files+=("$file"); done < "$sources"
        local flags=(-c -wmo -module-name "$module" -package-name chargeguard -target "$TRIPLE" -sdk "$sdk"
                     -swift-version 5 -Onone -I "$BIN/Modules" -I "$BIN"
                     -o "$work/$module.o" -emit-const-values-path "$work/$module.swiftconstvalues"
                     -Xfrontend -const-gather-protocols-file -Xfrontend "$work/protocols.json")
        # Library modules have no top-level code; executable modules have main.swift.
        grep -q '/main\.swift$' "$sources" || flags+=(-parse-as-library)
        if [[ ${#clang_flags[@]} -gt 0 ]]; then flags+=("${clang_flags[@]}"); fi
        note "extracting const values from $module"
        if ! xcrun swiftc "${flags[@]}" "${files[@]}" > "$log" 2>&1; then
            warn "compiling $module for App Intents extraction failed (log: ${log#"$ROOT/"})"
            tail -n 15 "$log" >&2 || true
            return 1
        fi
        echo "$work/$module.swiftconstvalues" > "$work/$module-constvalues.txt"
        note "running appintentsmetadataprocessor for $module"
        run_processor "$module" "$work/$module-metadata" || return 1
    done

    # Pass 2 (only with several modules): the module declaring the AppShortcutsProvider (else
    # the app module) is processed again with the other modules' actions merged in. The
    # processor only merges dependency metadata given as extract.actionsdata file paths.
    local final="$work/${modules[0]}-metadata/Metadata.appintents"
    if [[ ${#modules[@]} -gt 1 ]]; then
        local primary="${modules[${#modules[@]}-1]}"
        for module in "${modules[@]}"; do
            if grep -rqs --include='*.swift' 'AppShortcutsProvider' "Sources/$module"; then primary="$module"; fi
        done
        local static_list="$work/static-metadata-files.txt"
        : > "$static_list"
        for module in "${modules[@]}"; do
            [[ "$module" == "$primary" ]] || echo "$work/$module-metadata/Metadata.appintents/extract.actionsdata" >> "$static_list"
        done
        note "merging App Intents metadata into $primary"
        run_processor "$primary" "$work/merged" "$static_list" || return 1
        final="$work/merged/Metadata.appintents"
    fi
    ditto "$final" "$RES/Metadata.appintents"
    INTENTS_STATUS="Contents/Resources/Metadata.appintents (${modules[*]})"
    return 0
}

step "App Intents metadata"
if [[ $WITH_INTENTS -eq 0 ]]; then
    note "skipped (--skip-intents)"
elif ! generate_intents_metadata; then
    INTENTS_STATUS="failed (app works; Shortcuts actions appear after first launch)"
    warn "continuing without App Intents metadata"
fi

# ---------------------------------------------------------------------------------------
step "Code signing (ad-hoc)"
# Inner executables first, each with its own identifier, then the bundle itself. No --deep:
# it would re-sign the inner binaries with the app's identifier. The helper (root) and the CLI
# (run as root by the install scripts) use the hardened runtime, so DYLD_* environment
# variables cannot inject code into them.
codesign --force --sign - --timestamp=none --options runtime --identifier "$HELPER_ID" "$RES/chargeguard-helper"
codesign --force --sign - --timestamp=none --options runtime --identifier "$CLI_ID" "$RES/chargeguard"
codesign --force --sign - --timestamp=none --identifier "$APP_ID" "$APP"

step "Verifying"
codesign --verify --deep --strict --verbose=2 "$APP" 2>&1 | sed 's/^/    /'
for binary in "$RES/chargeguard-helper" "$RES/chargeguard" "$CONTENTS/MacOS/$APP_NAME"; do
    codesign --verify --strict "$binary" || die "signature check failed for $binary"
done
identifier_of() { codesign --display --verbose=1 "$1" 2>&1 | sed -n 's/^Identifier=//p' || true; }
[[ "$(identifier_of "$RES/chargeguard-helper")" == "$HELPER_ID" ]] || die "helper identifier mismatch"
[[ "$(identifier_of "$RES/chargeguard")" == "$CLI_ID" ]] || die "CLI identifier mismatch"
[[ "$(identifier_of "$APP")" == "$APP_ID" ]] || die "app identifier mismatch"
for binary in "$RES/chargeguard-helper" "$RES/chargeguard"; do
    flags="$(codesign --display --verbose=1 "$binary" 2>&1 | sed -n 's/^CodeDirectory.* flags=\([^ ]*\).*/\1/p' || true)"
    [[ "$flags" == *runtime* ]] || die "$binary is not signed with the hardened runtime (flags: ${flags:-none})"
done
bash -n "$RES/install-helper.sh" && bash -n "$RES/uninstall-helper.sh" || die "bundled scripts have syntax errors"

# ---------------------------------------------------------------------------------------
step "Summary"
printf '    %-18s %s\n' "Bundle" "${APP#"$ROOT/"}"
printf '    %-18s %s (%s)\n' "Version" "$VERSION" "$BUILD_NUMBER"
printf '    %-18s %s\n' "Size" "$(du -sh "$APP" | cut -f1)"
printf '    %-18s %s\n' "App" "$APP_ID"
printf '    %-18s %s\n' "Helper" "$HELPER_ID ($("$RES/chargeguard-helper" --version 2>/dev/null || echo "version unknown"))"
printf '    %-18s %s\n' "CLI" "$CLI_ID ($("$RES/chargeguard" version 2>/dev/null | head -n 1 || echo "version unknown"))"
printf '    %-18s %s\n' "App Intents" "$INTENTS_STATUS"
printf '    %-18s %s\n' "Signature" "ad-hoc, verified (helper and CLI: hardened runtime)"
echo
(cd "$ROOT/build" && find "$APP_NAME.app" -not -path '*/_CodeSignature/*' | sort | sed 's/^/    /')

if [[ $INSTALL_TO_APPS -eq 1 ]]; then
    step "Installing to /Applications"
    DEST="/Applications/$APP_NAME.app"
    if pgrep -xq "$APP_NAME"; then
        warn "$APP_NAME is running — quit it first so the new version is used."
    fi
    rm -rf "$DEST" || die "could not remove the old $DEST (try with an administrator account)"
    ditto "$APP" "$DEST" || die "could not copy to $DEST"
    note "installed $DEST"
fi

echo
echo "Done. Open it with: open \"${APP#"$ROOT/"}\""
