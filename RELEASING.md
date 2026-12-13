# Making a release

1. Update the version in `tether/Resources/Info.plist` (and `viewer/Resources/Info.plist` if the viewer changed), and commit.
2. Build the DMG with both apps:

   ```
   scripts/make-release-dmg.sh
   ```

   This makes `build/PentaxTether-<version>-mac.dmg`.
3. Publish it as a GitHub Release (needs the `gh` tool, signed in):

   ```
   gh release create v<version> build/PentaxTether-<version>-mac.dmg --title "PentaxTether <version>" --notes-file RELEASE_NOTES.md
   ```

   Or on github.com: open the repo, click Releases, then Draft a new release, make a tag such as `v0.1.2`, and drag the DMG into the page.

## Signing (optional)

With an Apple Developer account, the apps and the DMG can be signed and notarized so they open without the Open Anyway step:

```
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE=your-profile \
scripts/make-release-dmg.sh
```

Create the notary profile once with `xcrun notarytool store-credentials`.
