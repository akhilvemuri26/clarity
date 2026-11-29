#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
./scripts/build.sh
DEST="$HOME/Applications/Clarity.app"
if [[ -L "$DEST" ]]; then
 echo "Refusing to replace symbolic link $DEST" >&2; exit 1
fi
if [[ -e "$DEST" ]] && [[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$DEST/Contents/Info.plist" 2>/dev/null)" != "local.clarity.overlay" ]]; then
 echo "Refusing to replace unrelated $DEST" >&2; exit 1
fi
mkdir -p "$HOME/Applications" build/install-backups
STAGE="$(mktemp -d "$HOME/Applications/.clarity-install.XXXXXX")"
COMMITTED=0
cleanup() {
 if [[ "$COMMITTED" == 0 && -e "$STAGE/original.app" && ! -e "$DEST" ]]; then
  if ! mv "$STAGE/original.app" "$DEST"; then
   echo "Rollback could not complete; original app preserved at $STAGE/original.app" >&2
   return 1
  fi
 fi
 rm -rf "$STAGE"
}
trap cleanup EXIT
# Verify the copied candidate before moving the installed app.
ditto build/Clarity.app "$STAGE/Clarity.app"
./scripts/signing.py verify "$STAGE/Clarity.app"
if [[ -e "$DEST" ]]; then
 BACKUP="$(mktemp -d "$PWD/build/install-backups/$(date +%Y%m%d-%H%M%S).XXXXXX")"
 ditto "$DEST" "$BACKUP/Clarity.app"
 echo "Rollback copy: $BACKUP/Clarity.app"
 mv "$DEST" "$STAGE/original.app"
fi
mv "$STAGE/Clarity.app" "$DEST"
# If a post-install verification fails, preserve the failed candidate and restore.
if ! ./scripts/signing.py verify "$DEST"; then
 mv "$DEST" "$STAGE/failed.app"
 exit 1
fi
COMMITTED=1
echo "$DEST"
