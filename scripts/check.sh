#!/bin/bash
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root"
if [[ "$#" -gt 1 || ( "$#" -eq 1 && "$1" != "--official-smoke" ) ]]; then
    echo "Usage: scripts/check.sh [--official-smoke]" >&2
    exit 2
fi
scratch="$(mktemp -d "${TMPDIR:-/tmp}/gpt20x-check.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
compiler=(/usr/bin/xcrun swiftc -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macosx14.0")
"${compiler[@]}" Sources/RemoteWire.swift Sources/RemoteSnapshots.swift Tests/RemoteWireChecks.swift -o "$scratch/remote-wire-check"
"$scratch/remote-wire-check"
"${compiler[@]}" Sources/RemoteWire.swift Sources/RemoteSnapshots.swift Sources/WatchPairing.swift Sources/WatchOverview.swift Shared/GenerationSpeed.swift Tests/WatchChecks.swift -o "$scratch/watch-check"
"$scratch/watch-check"
"${compiler[@]}" Sources/GenerationSpeedStream.swift Sources/RemoteCodex*.swift Tests/RemoteCodexChecks.swift -o "$scratch/remote-codex-check"
"$scratch/remote-codex-check"
"${compiler[@]}" Sources/RemoteCodex*.swift Tests/RemoteFollowChecks.swift -o "$scratch/remote-follow-check"
"$scratch/remote-follow-check"
"${compiler[@]}" Sources/RemoteCodex*.swift Tests/RemoteModelChecks.swift -o "$scratch/remote-model-check"
"$scratch/remote-model-check"
"${compiler[@]}" Sources/RemoteCodex*.swift Tests/RemoteProjectChecks.swift -o "$scratch/remote-project-check"
"$scratch/remote-project-check"
"${compiler[@]}" Sources/RemoteCodex*.swift Tests/RemoteShortcutChecks.swift -o "$scratch/remote-shortcut-check"
"$scratch/remote-shortcut-check"
"${compiler[@]}" Sources/RemoteCodex*.swift Tests/RemoteThreadURLChecks.swift -o "$scratch/remote-thread-url-check"
"$scratch/remote-thread-url-check"
"${compiler[@]}" Sources/RemoteCodex*.swift Tests/RemoteQuestionLabelChecks.swift -o "$scratch/remote-question-label-check"
"$scratch/remote-question-label-check"
if command -v node >/dev/null && node -e 'process.exit(process.features.typescript ? 0 : 1)'; then
    node Tests/RemoteReceiptChecks.mjs
    node Tests/RemoteComposerChecks.mjs
    if [[ -n "${SWITCHLY_TEST_ELECTRON:-}" && -d Remote/web/node_modules/vite ]]; then
        node Tests/RemoteAnswerChecks.mjs "$SWITCHLY_TEST_ELECTRON"
        node Tests/RemoteMediaChecks.mjs "$SWITCHLY_TEST_ELECTRON"
        node Tests/RemoteNewChatChecks.mjs "$SWITCHLY_TEST_ELECTRON"
        node Tests/RemoteActivityChecks.mjs "$SWITCHLY_TEST_ELECTRON"
        node Tests/RemoteHandoffChecks.mjs "$SWITCHLY_TEST_ELECTRON"
        node Tests/RemoteFollowWebChecks.mjs "$SWITCHLY_TEST_ELECTRON"
        node Tests/RemoteSessionUsageChecks.mjs "$SWITCHLY_TEST_ELECTRON"
    fi
fi
"${compiler[@]}" Shared/LoginItemState.swift Sources/LoginItemController.swift Tests/LoginItemChecks.swift -o "$scratch/login-item-check"
"$scratch/login-item-check"
"${compiler[@]}" Sources/GenerationSpeedStream.swift Sources/RemoteCodex*.swift Tests/RemoteSteerChecks.swift -o "$scratch/remote-steer-check"
if [[ -n "${SWITCHLY_TEST_ELECTRON:-}" ]]; then
    "$scratch/remote-steer-check" "$SWITCHLY_TEST_ELECTRON"
    "${compiler[@]}" Sources/GenerationSpeedStream.swift Sources/RemoteCodex*.swift Tests/RemoteQuestionWindowChecks.swift -o "$scratch/remote-question-window-check"
    "$scratch/remote-question-window-check" "$SWITCHLY_TEST_ELECTRON"
    "${compiler[@]}" Sources/GenerationSpeedStream.swift Sources/RemoteCodex*.swift Tests/RemoteComposerWindowChecks.swift -o "$scratch/remote-composer-window-check"
    "$scratch/remote-composer-window-check" "$SWITCHLY_TEST_ELECTRON"
    "${compiler[@]}" Sources/GenerationSpeedStream.swift Sources/RemoteCodex*.swift Tests/RemoteProjectWindowChecks.swift -o "$scratch/remote-project-window-check"
    "$scratch/remote-project-window-check" "$SWITCHLY_TEST_ELECTRON"
    fixture_sources=()
    for file in Sources/RemoteCodex*.swift; do
        if [[ "$file" != Sources/RemoteCodexProcess.swift ]]; then fixture_sources+=("$file"); fi
    done
    "${compiler[@]}" Sources/GenerationSpeedStream.swift "${fixture_sources[@]}" Tests/RemoteFollowWindowChecks.swift -o "$scratch/remote-follow-window-check"
    "$scratch/remote-follow-window-check" "$SWITCHLY_TEST_ELECTRON"
    "${compiler[@]}" Sources/{GenerationSpeedStream,DesktopAccountSwitch,DesktopTaskContinuation,DesktopResumeControl,CodexAccounts}.swift Sources/RemoteCodex*.swift Tests/DesktopResumeWindowChecks.swift -o "$scratch/resume-window-check"
    "$scratch/resume-window-check" "$SWITCHLY_TEST_ELECTRON"
else
    "$scratch/remote-steer-check"
fi

cp scripts/InstallUpdate.swift "$scratch/main.swift"
/usr/bin/xcrun swiftc -D INSTALL_UPDATE_CHECKS "$scratch/main.swift" Shared/UpdateVersion.swift Sources/DockShortcuts.swift Tests/InstallUpdateChecks.swift -o "$scratch/update-check"
"$scratch/update-check"
"${compiler[@]}" Sources/CodexAccounts.swift Tests/AccountChecks.swift -o "$scratch/accounts-check"
"${compiler[@]}" Sources/CodexAccounts.swift Sources/AccountWebBrowser.swift Tests/AccountWebBrowserChecks.swift -o "$scratch/browser-check"
"${compiler[@]}" Shared/WebSignInStatus.swift Shared/WebAvatarBadge.swift Shared/SubscriptionDate.swift Helpers/AccountBrowser/ChatGPTBilling.swift Helpers/AccountBrowser/ChatGPTProfileControl.swift Helpers/AccountBrowser/WebProfilePortrait.swift Helpers/AccountBrowser/WebSignInObserver.swift Helpers/AccountBrowser/BackgroundWebCheck.swift Tests/WebSignInChecks.swift -o "$scratch/web-signin-check"
"${compiler[@]}" Shared/WebSignInStatus.swift Shared/WebAvatarBadge.swift Shared/SubscriptionDate.swift Sources/CodexAccounts.swift Sources/Workspace.swift Sources/OriginalLogin.swift Tests/OriginalLoginChecks.swift -o "$scratch/original-check"
"${compiler[@]}" Sources/DesktopAccountSwitch.swift Tests/DesktopSwitchChecks.swift -o "$scratch/desktop-switch-check"
"${compiler[@]}" Shared/WebSignInStatus.swift Shared/WebAvatarBadge.swift Shared/SubscriptionDate.swift Sources/CodexAccounts.swift Sources/Workspace.swift Sources/LocalAccountSwitch.swift Tests/LocalSwitchChecks.swift -o "$scratch/local-switch-check"
"${compiler[@]}" Shared/WebSignInStatus.swift Shared/WebAvatarBadge.swift Shared/SubscriptionDate.swift Sources/CodexAccounts.swift Sources/Workspace.swift Sources/LocalAccountSwitch.swift Tests/LoggedOutSwitchChecks.swift -o "$scratch/logged-out-switch-check"
"${compiler[@]}" Shared/WebSignInStatus.swift Shared/WebAvatarBadge.swift Shared/SubscriptionDate.swift Sources/CodexAccounts.swift Sources/Workspace.swift Sources/AccountRemoval.swift Tests/AccountRemovalChecks.swift -o "$scratch/account-removal-check"
"${compiler[@]}" Shared/WebSignInStatus.swift Shared/WebAvatarBadge.swift Shared/SubscriptionDate.swift Sources/CodexAccounts.swift Sources/Workspace.swift Sources/AccountRecommendation.swift Tests/RecommendationChecks.swift -o "$scratch/recommendation-check"
"${compiler[@]}" Shared/WebSignInStatus.swift Shared/WebAvatarBadge.swift Shared/SubscriptionDate.swift Sources/CodexAccounts.swift Sources/Workspace.swift Sources/AccountUsage.swift Tests/AccountUsageChecks.swift -o "$scratch/account-usage-check"
"${compiler[@]}" Shared/GenerationSpeed.swift Sources/GenerationSpeed*.swift Tests/GenerationSpeedChecks.swift -o "$scratch/generation-speed-check"
"$scratch/generation-speed-check"
"${compiler[@]}" Shared/GenerationSpeed.swift Shared/WorkspaceSettingsPreferences.swift Sources/StatusBarSpeed.swift Sources/StatusSpeedBadge.swift Tests/StatusBarSpeedChecks.swift -o "$scratch/status-speed-check"
"$scratch/status-speed-check"
"${compiler[@]}" Shared/WebSignInStatus.swift Shared/WebAvatarBadge.swift Shared/SubscriptionDate.swift Sources/CodexAccounts.swift Sources/Workspace.swift Sources/AccountUsage.swift Sources/RemoteCodex*.swift Shared/SessionUsage.swift Sources/SessionUsageMeter.swift Tests/SessionUsageChecks.swift -o "$scratch/session-usage-check"
"$scratch/session-usage-check"
"${compiler[@]}" Sources/LocalUsageMeter.swift Tests/LocalUsageChecks.swift -o "$scratch/local-usage-check"
"${compiler[@]}" Sources/StatusPopoverAnchor.swift Tests/StatusAnchorChecks.swift -o "$scratch/status-anchor-check"
"${compiler[@]}" Sources/PanelAccountScroll.swift Tests/PanelAccountScrollChecks.swift -o "$scratch/panel-scroll-check"
"$scratch/panel-scroll-check" -AppleShowScrollBars Always
"$scratch/panel-scroll-check" -AppleShowScrollBars WhenScrolling
"${compiler[@]}" Sources/AccountAuthenticator.swift Sources/AuthenticatorBackup.swift Tests/AuthenticatorKeychainFixture.swift Tests/AuthenticatorChecks.swift -o "$scratch/authenticator-check"
"${compiler[@]}" Helpers/AccountBrowser/AuthenticatorQR.swift Tests/AuthenticatorQRChecks.swift -o "$scratch/qr-check"
"${compiler[@]}" -D ACCOUNT_BROWSER -D WEB_OTP_CHECKS Shared/*.swift Sources/AccountUsage.swift Sources/UsageDashboardView.swift Helpers/AccountBrowser/*.swift Tests/WebOTPFieldChecks.swift Tests/WebOTPAutofillChecks.swift Tests/WebLoginAuditChecks.swift Tests/WebSessionNavigationChecks.swift -o "$scratch/web-otp-check"
app_sources=(Shared/*.swift)
for source in Sources/*.swift; do
    [[ "$source" == "Sources/GPT20XApp.swift" ]] || app_sources+=("$source")
done
"${compiler[@]}" "${app_sources[@]}" Tests/RemoteDeviceChecks.swift -o "$scratch/remote-device-check"
"$scratch/remote-device-check"
"${compiler[@]}" "${app_sources[@]}" Tests/AuthenticatorKeychainFixture.swift Tests/DesktopResumeControlChecks.swift Tests/WorkflowChecks.swift Tests/LoginLinkChecks.swift -o "$scratch/workflow-check"
"$scratch/accounts-check" "$@"
"$scratch/browser-check"
"$scratch/web-signin-check"
"$scratch/original-check" "$@"
"$scratch/workflow-check"
"$scratch/desktop-switch-check"
"$scratch/local-switch-check"
"$scratch/logged-out-switch-check"
"$scratch/account-removal-check"
"$scratch/recommendation-check"
"$scratch/account-usage-check"
"$scratch/local-usage-check"
"$scratch/status-anchor-check"
"$scratch/authenticator-check"
"$scratch/qr-check"
"$scratch/web-otp-check"
