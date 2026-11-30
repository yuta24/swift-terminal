#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT="${PROJECT_ROOT}/App/SwiftTerminal/SwiftTerminal.xcodeproj"
SCHEME="SwiftTerminal"
CONFIGURATION="${1:-Debug}"

project_development_team() {
    local project_file="$PROJECT/project.pbxproj"
    local root targets target target_name configurations count configuration configuration_name team i j
    root="$(plutil -extract rootObject raw -o - "$project_file")" || return
    targets="$(plutil -extract "objects.$root.targets" raw -expect array -o - "$project_file")" || return

    for ((i = 0; i < targets; i++)); do
        target="$(plutil -extract "objects.$root.targets.$i" raw -o - "$project_file")" || return
        target_name="$(plutil -extract "objects.$target.name" raw -o - "$project_file")" || return
        if [[ "$target_name" != "$SCHEME" ]]; then
            continue
        fi

        configurations="$(plutil -extract "objects.$target.buildConfigurationList" raw -o - "$project_file")" || return
        count="$(plutil -extract "objects.$configurations.buildConfigurations" raw -expect array -o - "$project_file")" || return
        for ((j = 0; j < count; j++)); do
            configuration="$(plutil -extract "objects.$configurations.buildConfigurations.$j" raw -o - "$project_file")" || return
            configuration_name="$(plutil -extract "objects.$configuration.name" raw -o - "$project_file")" || return
            if [[ "$configuration_name" == "$CONFIGURATION" ]]; then
                if team="$(plutil -extract "objects.$configuration.buildSettings.DEVELOPMENT_TEAM" raw -o - "$project_file" 2>/dev/null)"; then
                    printf '%s\n' "$team"
                fi
                return
            fi
        done
        break
    done
}

has_team_development_identity() {
    local team="$1"
    local identities name certificates line fingerprint pem subject
    [[ -n "$team" ]] || return 1
    identities="$(/usr/bin/security find-identity -v -p codesigning)" || return 1

    for name in 'Apple Development:' 'Mac Developer:'; do
        [[ "$identities" == *"\"$name"* ]] || continue
        certificates="$(/usr/bin/security find-certificate -a -p -Z -c "$name")" || continue
        fingerprint=
        pem=
        while IFS= read -r line; do
            case "$line" in
                'SHA-1 hash: '*) fingerprint="${line#SHA-1 hash: }" ;;
                '-----BEGIN CERTIFICATE-----') pem="$line"$'\n' ;;
                '-----END CERTIFICATE-----')
                    # An identity has a private key. Match its certificate by SHA-1,
                    # then read the Team ID from the subject OU.
                    [[ -n "$fingerprint" && "$identities" == *" $fingerprint \"$name"* ]] || continue
                    subject="$(printf '%s\n' "$pem$line" |
                        /usr/bin/openssl x509 -noout -subject -nameopt RFC2253,sep_multiline)" || continue
                    if grep -Fxq "    OU=$team" <<< "$subject"; then
                        return 0
                    fi
                    ;;
                *) pem+="$line"$'\n' ;;
            esac
        done <<< "$certificates"
    done
    return 1
}

print_built_app() {
    local settings target product_dir product_name app i
    settings="$(xcodebuild "$@" -showBuildSettings -json 2>/dev/null)" || return 0

    for ((i = 0; ; i++)); do
        target="$(plutil -extract "$i.target" raw -o - - 2>/dev/null <<< "$settings")" || return 0
        [[ "$target" == "$SCHEME" ]] || continue

        product_dir="$(plutil -extract "$i.buildSettings.BUILT_PRODUCTS_DIR" raw -o - - 2>/dev/null <<< "$settings")" || return 0
        product_name="$(plutil -extract "$i.buildSettings.FULL_PRODUCT_NAME" raw -o - - 2>/dev/null <<< "$settings")" || return 0
        app="${product_dir%/}/$product_name"
        if [[ "$product_dir" == /* && "$product_name" == *.app && "$app" != *$'\n'* && -d "$app" ]]; then
            printf 'Built: %s\n' "$app"
        fi
        return 0
    done
}

XCODEBUILD_ARGS=(-project "$PROJECT" -scheme "$SCHEME" -configuration "$CONFIGURATION" -quiet)
if [[ "${CI:-}" == true ]]; then
    # Keep this checkout's Xcode intermediates out of the shared DerivedData directory.
    PROJECT_HASH="$(printf '%s' "$PROJECT" | shasum -a 256 | cut -c1-12)"
    XCODEBUILD_ARGS+=(-derivedDataPath "${PROJECT_ROOT}/.build/SwiftTerminal-${PROJECT_HASH}")
fi
if [[ -n "${CODE_SIGNING_ALLOWED:-}" ]]; then
    XCODEBUILD_ARGS+=("CODE_SIGNING_ALLOWED=${CODE_SIGNING_ALLOWED}")
    if [[ "$CODE_SIGNING_ALLOWED" == NO ]]; then
        echo "Signing: disabled (CODE_SIGNING_ALLOWED=NO)"
    else
        echo "Signing: project settings (CODE_SIGNING_ALLOWED=$CODE_SIGNING_ALLOWED)"
    fi
else
    ADHOC_REASON=
    case "${SIGNING:-auto}" in
        auto)
            if ! TEAM="$(project_development_team 2>/dev/null)"; then
                ADHOC_REASON="could not read development team for $CONFIGURATION from project.pbxproj"
            elif [[ -z "$TEAM" ]]; then
                ADHOC_REASON="no development team configured for $CONFIGURATION"
            elif has_team_development_identity "$TEAM"; then
                echo "Signing: team ($TEAM)"
            else
                ADHOC_REASON="no development certificate for team $TEAM"
            fi
            ;;
        team) echo "Signing: team (requested)" ;;
        adhoc) ADHOC_REASON="requested" ;;
        *)
            echo "Invalid SIGNING value: $SIGNING (expected auto, team, or adhoc)" >&2
            exit 2
            ;;
    esac

    if [[ -n "${ADHOC_REASON:-}" ]]; then
        XCODEBUILD_ARGS+=("CODE_SIGN_IDENTITY=-" "DEVELOPMENT_TEAM=")
        echo "Signing: ad-hoc ($ADHOC_REASON)"
    fi
fi

if xcodebuild "${XCODEBUILD_ARGS[@]}" build; then
    echo "Build succeeded (${CONFIGURATION})"
    print_built_app "${XCODEBUILD_ARGS[@]}"
else
    EXIT_CODE=$?
    echo "Build failed (${CONFIGURATION})" >&2
    exit $EXIT_CODE
fi
