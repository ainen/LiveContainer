# GitHub release import smoke test

On an installed build, open **My Apps → + → Install from URL**. Enter
`https://github.com/LiveContainer/LiveContainer`. Confirm the picker shows the
repo, latest stable release tag, and multiple IPA names. Cancel and verify
nothing downloads. To exercise an actual install, repeat with a public repo
publishing an IPA you trust and know is compatible with LiveContainer; verify
the selected file uses the normal import flow. Verify an invalid URL and a
release containing only non-IPA files produce different errors. The existing
file and direct URL buttons should still work unchanged.

On macOS, run the release lookup checks from the repository root:

```sh
swiftc LiveContainerSwiftUI/Utilities/GitHubReleaseImport.swift \
  Tests/GitHubReleaseImportTests.swift -o /tmp/lc-github-tests
/tmp/lc-github-tests
/tmp/lc-github-tests --live  # optional: queries GitHub and downloads one temporary IPA
```

Public repositories and GitHub's latest stable release only. No authentication,
prerelease selection or source building is included.

## Tracked sources

1. Use **Sources → +** and add the public repository
   `https://github.com/Droid-Deck/DroidDeck-iOS`. It should show the latest tag
   and, when expanded, a DroidDeck card with the app icon and the standard Sources install button.
2. Force-quit and reopen LiveContainer. The source should still be listed.
3. Install from the source to establish the tracked version. Canceling the
   importer must not mark the release installed. An IPA imported by the original
   one-off prototype does not have a tracked version.
4. Refresh Sources after a new stable release. When the same IPA filename is
   present, the source shows **Update Available**. Install through the normal
   replacement prompt. There is no background installation.
5. If the publisher changes filenames, choose the intended variant explicitly.
   The updater does not guess. Existing JSON sources continue to work.

Run the compiled helper with `--droiddeck` to compare the real v0.3.21 release
metadata against the live latest stable release, without downloading DroidDeck.
