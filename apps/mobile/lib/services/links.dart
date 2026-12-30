import 'package:url_launcher/url_launcher.dart';

import 'store/ad_free.dart';

/// The app's published privacy policy, passed at build time with
/// --dart-define. The link is hidden without it.
const kPrivacyUrl = String.fromEnvironment('PRIVACY_URL');

/// Where people can ask for help, passed at build time like [kPrivacyUrl].
/// Everyone can see it. The link is hidden without it.
const kSupportEmail = String.fromEnvironment('SUPPORT_EMAIL');

/// Opens a new email that names the app version, and nothing else.
String supportLink(String email, String? version) =>
    'mailto:$email?subject='
    '${Uri.encodeComponent('FreeEdit${version == null ? '' : ' $version'}')}';

/// Where a subscriber changes or cancels the subscription.
const kManageAdFreeUrl =
    'https://play.google.com/store/account/subscriptions'
    '?sku=$kAdFreeId&package=com.srbmaury.freeedit';

/// Returns whether something could open [url].
Future<bool> openLink(String url) async {
  try {
    return await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    );
  } catch (_) {
    return false;
  }
}

/// The app's page in Google Play, where people install and rate it.
const kPlayUrl =
    'https://play.google.com/store/apps/details?id=com.srbmaury.freeedit';

/// What "Share FreeEdit" sends. People can change it in the app they pick.
const kShareText =
    'I edit videos on my phone with FreeEdit. No watermark, and videos are '
    'never uploaded: $kPlayUrl';

const kSourceUrl = 'https://github.com/srbmaury/FreeEdit';
const kIssuesUrl = '$kSourceUrl/issues';
const kTermsUrl = 'https://freeedit.srbmaury.com/terms.html';
