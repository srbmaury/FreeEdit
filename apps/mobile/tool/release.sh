#!/bin/sh
# Builds and checks the signed bundle to upload to Google Play.
#   sh tool/release.sh            for the store: needs every value in release.env
#   sh tool/release.sh --testers  for a test track: missing values are allowed,
#                                 and Google's test ads are shown
set -eu
cd "$(dirname "$0")/.."
testers=
case "${1:-}" in
  --testers) testers=1 ;;
  '') ;;
  *) echo "Unknown option: $1" >&2; exit 1 ;;
esac
[ -f android/key.properties ] || { echo "No signing key. Run: sh tool/make_upload_key.sh" >&2; exit 1; }
ADMOB_APP_ID= ADMOB_NATIVE= ADMOB_INTERSTITIAL= PRIVACY_URL= SUPPORT_EMAIL=
if [ -f release.env ]; then . ./release.env; fi
missing=
for name in ADMOB_APP_ID ADMOB_NATIVE ADMOB_INTERSTITIAL PRIVACY_URL SUPPORT_EMAIL; do
  eval "value=\$$name"
  [ -n "$value" ] || missing="$missing $name"
done
if [ -n "$testers" ]; then
  # Testers tapping real ads can get an AdMob account closed.
  ADMOB_APP_ID= ADMOB_NATIVE= ADMOB_INTERSTITIAL=
elif [ -n "$missing" ]; then
  echo "Missing in release.env:$missing" >&2
  echo "See release.env.example, or use --testers for a test track." >&2
  exit 1
fi
case "$ADMOB_APP_ID$ADMOB_NATIVE$ADMOB_INTERSTITIAL" in
  *3940256099942544*) echo "release.env has Google's test ad IDs." >&2; exit 1 ;;
esac

ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
export ANDROID_HOME
# Uses an installed NDK rather than downloading Flutter's preferred one.
if [ -z "${ORG_GRADLE_PROJECT_freeeditNdk:-}" ]; then
  ndk=$(ls "$ANDROID_HOME/ndk" 2>/dev/null | sort -V | tail -1)
  [ -z "$ndk" ] || export ORG_GRADLE_PROJECT_freeeditNdk="$ndk"
fi
set -- --release "--dart-define=PRIVACY_URL=$PRIVACY_URL" "--dart-define=SUPPORT_EMAIL=$SUPPORT_EMAIL"
[ -z "$ADMOB_APP_ID" ] || set -- "$@" "-PadmobAppId=$ADMOB_APP_ID" \
  "--dart-define=ADMOB_NATIVE=$ADMOB_NATIVE" "--dart-define=ADMOB_INTERSTITIAL=$ADMOB_INTERSTITIAL"
flutter build appbundle "$@"

aab=build/app/outputs/bundle/release/app-release.aab
for dir in "${JAVA_HOME:-}" "/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
  /opt/homebrew/opt/openjdk /usr/local/opt/openjdk; do
  if [ -n "$dir" ] && [ -x "$dir/bin/jarsigner" ]; then java="$dir/bin"; break; fi
done
"${java:?Java was not found. Set JAVA_HOME.}/jarsigner" -verify "$aab" | grep -q '^jar verified' ||
  { echo "The bundle is not signed properly." >&2; exit 1; }
cert=$("$java/keytool" -printcert -jarfile "$aab")
if echo "$cert" | grep -q 'CN=Android Debug'; then
  echo "The bundle has the debug key, which Google Play rejects." >&2
  exit 1
fi
echo "Ready to upload: $PWD/$aab"
echo "Version: $(sed -n 's/^version: //p' pubspec.yaml) (raise it for every upload)"
echo "$cert" | grep 'SHA256:' | sed 's/^[[:space:]]*/Signed with /'
[ -z "$testers" ] || echo "For test tracks only: it shows test ads. Missing:${missing:- nothing}"
