# Release checklist

## Needs the owner

- [ ] Play Console account and identity check. New personal accounts need 12 testers for 14 days in a row before production access.
- [ ] Confirm the package name `com.srbmaury.freeedit`. It can't be changed after the first upload.
- [ ] Upload key, made once with `sh tool/make_upload_key.sh`. Keep a copy of `~/.freeedit/upload.jks` and its password outside the computer. Google holds the key that signs what users install, so a lost upload key can be replaced through Play Console.
- [ ] AdMob app ID and ad units. Production IDs are never committed.
- [ ] Consent message set up in AdMob.
- [ ] Native ad unit set to image ads only. The compact ad is too small for video, and Google's checker warns about it.
- [ ] Privacy policy published from [the draft](store/privacy-policy.md), and [the Play forms](store/play-console.md) checked and submitted.
- [ ] Optional, not needed for launch: ad-free subscription `ad_free` created at ₹9 a month and tested with a licence tester. The owner put it off because a payments profile shows their legal address on Google Play. No real purchase has been tested yet.
- [ ] Foreground service declaration in Play Console: media processing (Android 15 and newer) and data sync (older versions), both for exporting a video the user started. Play asks for a short video of it.
- [ ] `app-ads.txt` on the developer website.
- [ ] [Store listing](store/store-listing.md), feature graphic, screenshots and support address.
- [ ] Hackathon registration.

### Only for the App Store

- [ ] Paid Apple Developer account, bundle ID and signing team in Xcode.
- [ ] iPhone AdMob app ID in `ADMOB_APP_ID` (`apps/mobile/ios/Flutter/Release.xcconfig` holds Google's test ID) and iPhone ad units.
- [ ] App privacy label, and a decision on asking to track (App Tracking Transparency). The app doesn't ask now.

## Before each release

- [ ] `flutter analyze` and `flutter test` pass.
- [ ] `tool/device_tests.sh` passes on a real phone, and `tool/ios_tests.sh` on a simulator.
- [ ] Release build tried by hand: import, edit, export, share, reopen.
- [ ] `version` raised in `pubspec.yaml`.

From `apps/mobile`:

```
sh tool/release.sh --testers   # test tracks: Google's test ads
sh tool/release.sh             # the store: needs release.env
```

Copy `release.env.example` to `release.env` for the real ad IDs the privacy policy address and the public support email. Test tracks keep test ads on purpose, because testers tapping real ads can get an AdMob account closed. The script stops if a value is missing or the signature is wrong.

## Demo video (60–90 seconds)

1. Open the app and pick a talking video.
2. Trim the start.
3. Silence removal: show the marked sections, then remove them.
4. Add a title and switch to 9:16.
5. Export, then share.
6. Close on the store link.
