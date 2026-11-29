#!/bin/zsh
set -eu
APP="$HOME/Applications/Clarity.app/Contents/MacOS/Clarity"
if [[ "${1:-}" == "key" ]]; then
 python3 -c 'import getpass,subprocess,sys; key=getpass.getpass("OpenAI API key (hidden): "); sys.exit(subprocess.run([sys.argv[1],"--set-key"], input=key.encode()).returncode)' "$APP"
elif [[ "${1:-}" == "clear-key" ]]; then
 "$APP" --clear-key
elif [[ "${1:-}" == "connect-chatgpt" ]]; then
 "$APP" --connect-chatgpt
elif [[ "${1:-}" == "chatgpt-status" ]]; then
 "$APP" --chatgpt-status
elif [[ "${1:-}" == "chatgpt-accounts" ]]; then
 "$APP" --chatgpt-accounts
elif [[ "${1:-}" == "chatgpt-select" && "$#" == 2 ]]; then
 "$APP" --chatgpt-select "$2"
elif [[ "${1:-}" == "chatgpt-add-account" ]]; then
 "$APP" --chatgpt-add-account
elif [[ "${1:-}" == "context-path" && "$#" == 1 ]]; then
 "$APP" --context-path
elif [[ "${1:-}" == "context-list" && "$#" == 1 ]]; then
 "$APP" --context-list
elif [[ "${1:-}" == "context-import" && "$#" == 3 ]]; then
 "$APP" --context-import "$2" "$3"
elif [[ "${1:-}" == "context-note" && "$#" == 2 ]]; then
 "$APP" --context-note "$2"
elif [[ "${1:-}" == "context-remove" && "$#" == 3 ]]; then
 "$APP" --context-remove "$2" "$3"
elif [[ "${1:-}" == context-* ]]; then
 echo "Usage: scripts/configure.sh context-path | context-list | context-import PACK FILE.md | context-note PACK (stdin) | context-remove PACK ID" >&2
 exit 2
elif [[ "$#" == 1 ]]; then
 "$APP" --configure "$1"
else
 echo "Usage: scripts/configure.sh FILE.json | key | clear-key | connect-chatgpt | chatgpt-status | chatgpt-accounts | chatgpt-select ID | chatgpt-add-account | context-path | context-list | context-import PACK FILE.md | context-note PACK (stdin) | context-remove PACK ID" >&2
 exit 2
fi
