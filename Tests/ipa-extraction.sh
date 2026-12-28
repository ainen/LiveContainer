#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
root="$(mktemp -d)"
# Clean up only the scratch directory created for this test.
trap 'rm -rf "$root"' EXIT
xcrun clang -fobjc-arc -framework Foundation -larchive \
  -I LiveContainerSwiftUI/Utilities Tests/IPAExtractionTests.m \
  LiveContainerSwiftUI/Utilities/unarchive.m -o "$root/extract"
xcrun clang -fobjc-arc -framework Foundation -larchive \
  -DLC_MAXIMUM_EXPANDED_IPA_BYTES=1024 -I LiveContainerSwiftUI/Utilities \
  Tests/IPAExtractionTests.m LiveContainerSwiftUI/Utilities/unarchive.m -o "$root/extract-bounded"
mkdir -p "$root/fixture/Payload/Test.app"
printf 'test content' > "$root/fixture/Payload/Test.app/content"
printf '#!/bin/sh\n' > "$root/fixture/Payload/Test.app/Test"
chmod 755 "$root/fixture/Payload/Test.app/Test"
(cd "$root/fixture" && zip -q -r "$root/normal.ipa" Payload)
mkdir "$root/normal"
"$root/extract" "$root/normal.ipa" "$root/normal"
cmp "$root/fixture/Payload/Test.app/content" "$root/normal/Payload/Test.app/content"
test -x "$root/normal/Payload/Test.app/Test"
echo 'PASS: normal IPA contents and executable bit'

ln -s content "$root/fixture/Payload/Test.app/local-link"
(cd "$root/fixture" && zip -q -r -y "$root/linked.ipa" Payload)
mkdir "$root/linked"
if "$root/extract" "$root/linked.ipa" "$root/linked"; then
  echo 'FAIL: linked archive entry accepted' >&2; exit 1
fi
test -z "$(ls -A "$root/linked")"
rm "$root/fixture/Payload/Test.app/local-link"
echo 'PASS: links rejected before writing any file'

dd if=/dev/zero of="$root/fixture/Payload/Test.app/large" bs=1024 count=2 2>/dev/null
(cd "$root/fixture" && zip -q -r "$root/over-limit.ipa" Payload)
mkdir "$root/over-limit"
if "$root/extract-bounded" "$root/over-limit.ipa" "$root/over-limit"; then
  echo 'FAIL: over-budget archive accepted' >&2; exit 1
fi
test -z "$(ls -A "$root/over-limit")"
echo 'PASS: expanded-size budget enforced before writing'

printf 'not a ZIP' > "$root/invalid.ipa"
mkdir "$root/invalid"
if "$root/extract" "$root/invalid.ipa" "$root/invalid"; then
  echo 'FAIL: invalid IPA accepted' >&2; exit 1
fi
test -z "$(ls -A "$root/invalid")"
echo 'PASS: non-ZIP input rejected'

if [ "$#" -gt 0 ]; then
  sample="$(realpath "$1")"
  mkdir "$root/sample"
  "$root/extract" "$sample" "$root/sample"
  test -d "$root/sample/Payload"
  echo 'PASS: extracted provided IPA without launching it'
fi
