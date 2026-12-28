# GitHub release import smoke test

On an installed build, open **My Apps → + → Add from GitHub**. Enter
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
prerelease selection, source building, or update tracking is included.
