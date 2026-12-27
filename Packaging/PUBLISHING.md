# Publishing Stereo Bridge

`scripts/release.sh` builds both versions from the same source:

| | Website download | Mac App Store |
| --- | --- | --- |
| Command | `scripts/release.sh direct` | `scripts/release.sh app-store --upload` |
| Result | Notarized `.zip` that opens without a security override | Build in App Store Connect |
| Apple's check | Automated notarization | App Review |
| Updates | You post a new zip | The App Store installs them |

Stereo Bridge needs macOS 15 or later. It can't run on iPhone or iPad, where apps can't capture other apps' audio or choose several Bluetooth speakers at once.

## Set up once

1. **Join the [Apple Developer Program](https://developer.apple.com/programs/enroll/).** It costs 99 USD per year and covers both versions.
2. **Create certificates.** In Xcode → Settings → Accounts, select your team, then Manage Certificates → **+**. Add **Developer ID Application**, **Apple Distribution**, and **Mac Installer Distribution**.
3. **Create an API key.** In [App Store Connect](https://appstoreconnect.apple.com/access/integrations/api), add a Team Key with the App Manager role. Download the `.p8` file, which is available only once. Note the key ID and issuer ID. Keep the file out of this repository.
4. **Publish the website.** In `website/`, replace `YOUR_NAME` and `YOUR_EMAIL`, then upload the folder to any HTTPS host. Apple requires the privacy and support pages, and the app's Help menu links to them.

For the App Store, also:

5. **Register the app ID** `com.stereobridge.mac` for macOS under [Identifiers](https://developer.apple.com/account/resources/identifiers/list). If it is taken, choose another and change `CFBundleIdentifier` in `Packaging/Info.plist`.
6. **Create a profile.** Under [Profiles](https://developer.apple.com/account/resources/profiles/list), add a **Mac App Store Connect** profile for that app ID and your Apple Distribution certificate, then download it.
7. **Create the app** in App Store Connect → Apps → **+**, using `AppStore/listing.md`.

## Release

Run these on a Mac with Xcode 26 or later:

```sh
export WEBSITE_URL="https://your-site.example"
export ASC_KEY_ID="..."
export ASC_ISSUER_ID="..."
export ASC_KEY_PATH="$HOME/keys/AuthKey_....p8"
```

**Website download**

```sh
scripts/release.sh direct
```

Upload `dist/release/Stereo-Bridge-1.0.0.zip` to the website as `Stereo-Bridge.zip`.

**Mac App Store**

```sh
export PROVISIONING_PROFILE="$HOME/Downloads/Stereo_Bridge.provisionprofile"
scripts/release.sh app-store --upload
```

When the build finishes processing, install it through TestFlight and try it with your own speakers. Then add the build to the 1.0.0 version and click **Submit for Review**. Uploading doesn't submit it.

To sell in the EU, declare your [trader status](https://developer.apple.com/help/app-store-connect/manage-compliance-information/manage-european-union-digital-services-act-trader-requirements/). To charge for the app, accept the Paid Apps agreement and add your bank and tax details.

## Later versions

Raise `CFBundleShortVersionString` in `Packaging/Info.plist` for each release. Raise `CFBundleVersion` for every upload, even a replacement for a rejected build.

## Try it without an Apple account

`scripts/release.sh direct --test` and `scripts/release.sh app-store --test` use the same permissions and sandbox with a local signature. They check that the app works, not that Apple will accept it. Don't distribute them.

The two versions share a bundle ID, so keep only one installed at a time.
