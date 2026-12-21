# GitHub releases

Rastro ships as a free, signed and notarized macOS ZIP. Use the `Rastro` scheme and build from the exact merged commit the release tag will point to.

## Prepare

1. Update the marketing version and build number in the Xcode project. Write the release notes under [docs/releases](releases) and update the [roadmap](../ROADMAP.md).
2. Check the GitHub CI build and unit tests. Record the local checks and any platform or test coverage limits with the release.
3. Verify the Developer ID Application identity in the Keychain and have an active `notarytool` Keychain profile. The Keychain holds all credentials.

## Archive and sign

Set the version, signing identity, and Keychain profile for this release. Run these commands from the repository root.

```sh
release_version=0.2.0
release_dir="$PWD/build/release/v$release_version"
developer_id='Developer ID Application: YOUR NAME (TEAMID)'
notary_profile='Rastro-notary'
mkdir -p "$release_dir/staging"

xcodebuild -project Rastro.xcodeproj -scheme Rastro -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$release_dir/DerivedData" \
  -archivePath "$release_dir/Rastro.xcarchive" ARCHS='arm64 x86_64' \
  ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO archive

ditto "$release_dir/Rastro.xcarchive/Products/Applications/Rastro.app" "$release_dir/staging/Rastro.app"
codesign --force --sign "$developer_id" --options runtime --timestamp "$release_dir/staging/Rastro.app"
codesign --verify --deep --strict --all-architectures "$release_dir/staging/Rastro.app"
ditto -c -k --sequesterRsrc --keepParent "$release_dir/staging/Rastro.app" "$release_dir/notary-submission.zip"
xcrun notarytool submit "$release_dir/notary-submission.zip" --keychain-profile "$notary_profile" --wait
```

After Apple reports **Accepted**, staple the ticket to the app. Copy the project license into the staging folder, then package the stapled app and license.

```sh
xcrun stapler staple "$release_dir/staging/Rastro.app"
cp LICENSE "$release_dir/staging/LICENSE"
ditto -c -k --sequesterRsrc "$release_dir/staging" "$release_dir/Rastro-v$release_version-macos.zip"
(cd "$release_dir" && shasum -a 256 "Rastro-v$release_version-macos.zip" > "Rastro-v$release_version-macos.zip.sha256")
```

## Verify and publish

- Extract the finished ZIP into a fresh folder. Check the app version, macOS deployment target, Apple silicon and Intel slices, and the offline renderer and bundled license files.
- Verify the extracted app with `codesign --verify --deep --strict --all-architectures`, `xcrun stapler validate`, `spctl --assess --type execute`, and `syspolicy_check distribution`. Verify the ZIP with `shasum -a 256 -c`.
- Create a GitHub release for the exact source commit. Upload the verified ZIP and checksum to the draft and use the matching release notes. After publishing, download both public assets and verify the checksum again.

[Apple notarization documentation](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
