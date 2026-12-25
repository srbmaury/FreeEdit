# Privacy inventory

For the Play Data Safety form and the privacy policy. The owner has to confirm and submit both.

| Data | Where it goes |
|---|---|
| Videos, audio, text, captions, file names | Stay on the phone |
| Projects and settings | SQLite in app storage; excluded from Android backup |
| Exports | Movies/FreeEdit or Music/FreeEdit, readable by other apps with media access |
| Device and advertising identifiers, IP address, ad interactions | Google AdMob, after the consent step where one is required |
| Usage events | Written to the debug log only. No analytics service is connected. |

Usage events contain counts, tool names and error codes, never media, names or text.

Permissions the app declares itself: none for media. It asks to show notifications when the first export starts, and works without them. A foreground service and wake lock keep exports running. The notification shows the project's name on the phone only. The ads library adds internet, network state and advertising ID.

The website's privacy policy covers uploads to the hosted service. It does **not** cover this app and needs its own section before release.
