# Publishing Stereo Bridge

The website in `website/` is plain HTML and includes the app as `Stereo-Bridge.zip`. On GitHub, `scripts/publish-pages.sh` copies it to the `gh-pages` branch, which GitHub Pages serves. You can also upload the folder to any other HTTPS host.

## Release a new version

1. Raise `CFBundleShortVersionString` and `CFBundleVersion` in `Packaging/Info.plist`.
2. Run `scripts/release.sh` on a Mac with Xcode. It rebuilds `website/Stereo-Bridge.zip` for Apple silicon and Intel.
3. Commit the new zip, push, and run `scripts/publish-pages.sh`.

The app's Help menu links to `StereoBridgeWebsite` in `Packaging/Info.plist`. To use another address for one build, set `WEBSITE_URL` when you run `scripts/release.sh`.

## Remove the macOS warning

Without a paid Apple account, macOS blocks the app until the user clicks **Open Anyway** in System Settings. The website explains how. To remove that step:

1. Join the [Apple Developer Program](https://developer.apple.com/programs/enroll/), which costs 99 USD per year.
2. In Xcode → Settings → Accounts, select your team, then Manage Certificates → **+** → **Developer ID Application**.
3. In [App Store Connect](https://appstoreconnect.apple.com/access/integrations/api), add a Team Key. Download the `.p8` file, and keep it out of this repository.
4. Set the key's details and run the script:

```sh
export ASC_KEY_ID="..."
export ASC_ISSUER_ID="..."
export ASC_KEY_PATH="$HOME/keys/AuthKey_....p8"
scripts/release.sh --notarize
```

Then remove steps 3 and 4 and the warning note from the Install section of `website/index.html`, and the matching parts of `website/support.html`.
