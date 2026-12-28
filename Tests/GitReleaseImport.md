# Git release sources

Paste a public GitHub or GitLab repository URL in **Apps → + → Install from URL**
for a one-time import, or in **Sources → +** to track it. The picker shows IPA
assets from the provider's latest applicable release. Nothing installs or
updates automatically. Direct IPA links, manifests and AltStore JSON sources
still use their existing entry points.

## Maintainer notes

- `GitReleaseImport` defines the shared repository and asset models.
  `GitReleaseClient` handles GitHub releases and routes GitLab requests to
  `GitLabReleases`. GitLab's latest endpoint may include preview tags.
- `GitReleasePresentation` resolves optional repo metadata and icons. Metadata
  failure does not block an otherwise valid release.
- `GitProviderAPI` and `GitTokenStore` keep optional credentials in separate
  Keychain items and scope them to provider API calls. Download and icon requests
  do not receive these credentials. Private repos and self-hosted GitLab are
  outside this feature's scope.
- `GitReleaseSources` stores canonical source URLs and receipts using the
  existing defaults keys. Receipts are recorded only after a successful install.
  Update badges compare release dates for the exact asset filename; if the
  publisher renames an asset, choose the intended variant manually.
- `InstallContext` carries digest and optional receipt metadata from Apps or
  the Sources add-on. Keep it encoded across the add-on boundary; passing a
  Swift struct compiled into both modules would not be type-compatible.
- `IPAIntegrity` compares the published SHA-256 before extraction. A missing
  checksum prompts; a malformed or mismatched checksum blocks. This is a
  byte-integrity check, not publisher attestation. GitLab links generally
  do not expose a digest. The hardened ZIP unpacker also applies to local IPAs.
- When changing shared source files, keep them in both the SwiftUI and the
  Sources Add-on build targets. Test distribution assets belong on a separate
  branch, not in an upstream contribution.

## Verification

On macOS from the repository root:

```sh
sh Tests/git-release-import.sh
sh Tests/ipa-extraction.sh
# Optional network smoke checks, metadata only:
sh Tests/git-release-import.sh --gitlab --gitlab-ipa --droiddeck
```

On an iPhone:
1. In Apps, use **Install from URL** with a public repository that has multiple
   IPA variants. Confirm long names wrap and the selection is accessible. Cancel
   once and check that nothing downloads.
2. Add `https://gitlab.com/xte/openjoystickdriver/OpenJoystickDriver` in Sources.
   Expand it, confirm the IPA is listed and the repo description appears, then
   check the missing-checksum prompt. Cancel if only testing the picker.
   This tests discovery, not whether the guest app can run in LiveContainer.
3. Test one trusted, known-compatible IPA with a published SHA-256 and confirm
   the source becomes tracked only when requested. Confirm the correct app is
   identified after a relaunch, and that canceling a replacement does not change
   its receipt.
4. With a test token on each provider, check Paste, Save, reopen and Remove.
   Confirm saved status refreshes immediately; don't include tokens in logs.
5. Recheck a regular AltStore JSON source, a direct IPA, and an existing
   `itms-services` install flow. Use a disposable test app for install checks.

### Direct download and manual-install regression

- On Apps → Install from URL, paste a tagged GitHub release IPA or a GitLab project release IPA. “Add to Sources” appears before Install. Enable it, install, and verify the repository appears in Sources. Plain HTTPS IPA links do not show that choice.
- With DroidDeck 0.3.24 listed as the latest release, manually replace it with a 0.3.21 IPA. Sources should show installed 0.3.21 next to latest 0.3.24 and offer Update. If this is the first install from Files and no receipt exists, use “Link Installed App” on the DroidDeck IPA card once. This links a known bundle ID and does not install anything.
- Update and return to Sources; the update indication should clear. An uninstalled app, a mismatched bundle ID, and a different IPA variant must not inherit the update indication.
- A direct URL is associated with the release metadata only when it matches the selected asset URL exactly. If no checksum was published or the exact asset couldn't be verified, the tracked install uses the existing missing-checksum prompt.
- Manic EMU v2.0.2 ships `ManicEMU.v2.0.2.SideloadJIT.ipa`; v2.1.0 changes the version in the filename and also offers Watch and TV variants. Verify that only `ManicEMU.v2.1.0.SideloadJIT.ipa` shows Update. Its bundle ID must still satisfy the existing install guard.
