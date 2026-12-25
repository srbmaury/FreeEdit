#!/bin/sh
# Makes the key that signs uploads to Google Play, and android/key.properties,
# which tells the build where it is. Neither goes into git. Run it once.
set -eu
cd "$(dirname "$0")/.."
key="${FREEEDIT_KEY:-$HOME/.freeedit/upload.jks}"
props=android/key.properties
for f in "$key" "$props"; do
  if [ -e "$f" ]; then
    echo "$f already exists, so nothing was changed." >&2
    exit 1
  fi
done
keytool=
for dir in "${JAVA_HOME:-}" "/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
  /opt/homebrew/opt/openjdk /usr/local/opt/openjdk; do
  if [ -n "$dir" ] && [ -x "$dir/bin/keytool" ]; then keytool="$dir/bin/keytool"; break; fi
done
[ -n "$keytool" ] || { echo "Java was not found. Set JAVA_HOME." >&2; exit 1; }

ask() {
  printf '%s' "$1" >&2
  [ -t 0 ] && { trap 'stty echo' EXIT; stty -echo; }
  IFS= read -r answer || true
  [ -t 0 ] && { stty echo; trap - EXIT; }
  echo >&2
}
ask "Choose a password for the key (it stays hidden): "
KEY_PASSWORD=$answer
ask "Type it again: "
[ "$KEY_PASSWORD" = "$answer" ] || { echo "The passwords differ. Nothing was made." >&2; exit 1; }
if [ "${#KEY_PASSWORD}" -lt 12 ] || printf '%s' "$KEY_PASSWORD" | LC_ALL=C grep -q '[^!-~]'; then
  echo "Use at least 12 plain letters, digits or symbols, without spaces." >&2
  exit 1
fi
export KEY_PASSWORD

umask 077
mkdir -p "$(dirname "$key")"
"$keytool" -genkeypair -keystore "$key" -storetype PKCS12 -alias upload \
  -keyalg RSA -keysize 4096 -validity 10000 -dname "CN=FreeEdit" \
  -storepass:env KEY_PASSWORD -keypass:env KEY_PASSWORD 2>/dev/null
# In a properties file, a backslash starts an escape.
escaped=$(printf '%s' "$KEY_PASSWORD" | sed 's/\\/\\\\/g')
{
  printf 'storeFile=%s\n' "$key"
  printf 'keyAlias=upload\n'
  printf 'storePassword=%s\n' "$escaped"
  printf 'keyPassword=%s\n' "$escaped"
} > "$props"
echo "Made $key"
echo "Keep a copy of that file and its password somewhere safe, outside this computer."
"$keytool" -list -v -keystore "$key" -alias upload -storepass:env KEY_PASSWORD 2>/dev/null |
  grep 'SHA256:' | sed 's/^[[:space:]]*/Fingerprint, /'
