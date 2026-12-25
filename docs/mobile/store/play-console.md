# Play Console answers (draft)

For the owner to check and submit. Nothing here has been submitted. Based on the app's code, the permissions in the release build, and Google's help pages as read on 25 December 2026.

## Set up first

| What | Value |
|---|---|
| App name | FreeEdit: Video Editor |
| Package | `com.srbmaury.freeedit` (permanent after the first upload) |
| App or game | App |
| Free or paid | Free (a free app can't become paid later; subscriptions are fine) |
| Category | Video Players & Editors |
| Contact | Support email (required, public) |

## Ad-free subscription

Monetise > Products > Subscriptions. The app hides the offer until this exists and is active.

| What | Value |
|---|---|
| Product ID | `ad_free` (must match exactly, can't be changed) |
| Name | Ad-free |
| Benefit | No ads anywhere in the app |
| Base plan | Monthly, auto-renewing, ID `monthly` |
| Price in India | ₹9 |
| Other countries | The owner's choice. Google converts prices and has a minimum for each country |
| Free trial or offer | None. The app only shows the plain price |

It needs a payments profile. Test it with a licence tester account, which isn't charged, on a build installed from a test track: buy, restart, use offline, cancel, let it lapse, buy again.

## App content

### Privacy policy

The public address of [the policy](privacy-policy.md). Put it in `release.env` as `PRIVACY_URL` so the same link shows in the app's Settings. Google requires both.

### App access

All functionality is available without special access. There is no login.

### Ads

Yes, the app contains ads.

### Advertising ID

Yes, the app uses it. Purposes: advertising or marketing, analytics, and fraud prevention, security and compliance.

### Content rating

Category: all other app types.

| Question | Answer |
|---|---|
| Violence, sexual content, language, drugs, gambling | No |
| Users can interact or share content with each other in the app | No. Sharing opens another app |
| Shares the user's exact location with others | No |
| Digital purchases | Yes, the subscription |

### Target audience

13–15, 16–17, and 18 and over. Not designed for children. Choosing any younger group brings in Google's Families rules, which limit ads.

### Data safety

| Question | Answer |
|---|---|
| Collects or shares user data | Yes, through the ads library |
| All of it encrypted in transit | Yes |
| Users can create an account | No |
| Users can ask for their data to be deleted | No. The developer holds none |

Declare these, each **collected and shared**, not processed ephemerally, required:

| Type | Why | Purposes |
|---|---|---|
| Location > Approximate location | Google can estimate it from the IP address | Advertising, analytics, fraud prevention |
| App activity > App interactions | App opens, taps and video views | Same |
| App info and performance > Crash logs | Ads library diagnostics | Same |
| App info and performance > Diagnostics | Ads library diagnostics | Same |
| Device or other IDs | Advertising ID, app set ID | Same |

Not declared:

- **Photos and videos, audio, files, text:** they never leave the phone, and Google says data processed only on the phone isn't declared.
- **Payment info:** Google Play takes the payment and the app never sees it.
- **Purchase history:** the app reads the subscription from Google Play and keeps the answer on the phone. Google's page doesn't spell out this case, so **check the wording on the form before submitting**.

These answers have to change if analytics or crash reporting is ever connected.

### Foreground service permissions

Google asks about each type and needs a video link for each. One clip can serve both: open a project, tap Export video, leave the app, show the progress notification, then the finished file.

**Media processing** (Android 15 and newer). Use case: media transcoding.

> The user taps "Export" to turn their edited project into a video or audio file. The work runs on the phone and can take several minutes, so it goes on while they use other apps. A notification shows progress and lets them stop it. If the work were delayed or interrupted, the file wouldn't be finished and the user would have to start again.

**Data sync** (Android 14 and older, which don't have the type above). Use case: local processing, "other".

> On Android versions before 15 there is no media processing type, so the same export, started by the user, runs as data sync. Nothing is sent over the network. If it were delayed or interrupted, the file wouldn't be finished and the user would have to start again.

### Everything else

Government app: no. News app: no. Health features: none. Financial features: none.

## Before production

New personal accounts need a closed test with at least 12 testers opted in for 14 days in a row, and then have to apply for production access.

Each tester needs their own Google account and an Android 10 or newer phone. They open the test link, tap "Become a tester", install from Google Play, and stay opted in. Ask a few more than 12 in case someone drops out, and collect their feedback: Google asks about the test in the application. They have to be real people, not one person with many accounts.
