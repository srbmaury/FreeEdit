# Privacy inventory

For the Play Data Safety form, the App Store privacy label and the privacy policy. The owner has to confirm and submit both. Drafts are in [store](store/).

| Data | Where it goes |
|---|---|
| Videos, audio, text, captions, file names | Stay on the phone |
| Projects and settings | SQLite in app storage; excluded from Android backup. On iPhones they are part of the phone's own backup, but the copied videos are not |
| Exports | Movies/FreeEdit or Music/FreeEdit, readable by other apps with media access. On iPhones: Photos, or the Files app under FreeEdit |
| Device and advertising identifiers, IP address, ad interactions | Google AdMob, after the consent step where one is required |
| Whether the ad-free subscription is active | Read from Google Play and kept in app storage. Subscribers get no ads, so AdMob isn't started |
| Usage events | Written to the debug log only. No analytics service is connected. |

Usage events contain counts, tool names and error codes, never media, names or text.

On iPhones the app asks to add videos to Photos when the first export is saved. It can't see the library, and without that permission it saves to the Files app.

Permissions the Android app declares itself: none for media. It asks to show notifications when the first export starts, and works without them. A foreground service and wake lock keep exports running. The notification shows the project's name on the phone only. The ads library adds internet, network state and advertising ID, and Google Play's billing library adds billing.

The website's privacy policy covers uploads to the hosted service. It does **not** cover this app, which needs [its own](store/privacy-policy.md) before release.
