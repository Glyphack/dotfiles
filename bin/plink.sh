#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Paste Link in Markdown
# @raycast.mode silent
# @raycast.icon 🔗
# @raycast.packageName Markdown Tools

# Documentation:
# @raycast.author glyphack
# @raycast.authorURL https://raycast.com/your_name

# Rules for the link text. Each one is a sed replacement: the left side matches the
# whole URL and the right side is the text to show. The first match wins, and a URL
# with no match gets its page title.
RULES=(
  # github.com/owner/repo -> owner/repo
  's~^https?://(www\.)?github\.com/([^/?#]+/[^/?#]+)/?([?#].*)?$~\2~'
)

# Get content from clipboard
CONTENT="$(pbpaste)"

if [ -z "$CONTENT" ]; then
  echo "No content found in clipboard."
  exit 1
fi

URL="$CONTENT"

# Check if already a markdown link using grep (fixes regex syntax error)
if echo "$CONTENT" | grep -qE '^\[[^]]+\]\([^)]+\)$'; then
  echo "Already a markdown link. Making it again from its URL."
  URL=$(echo "$CONTENT" | sed -E 's/.*\(([^)]+)\)$/\1/')
fi

TITLE=""
for RULE in "${RULES[@]}"; do
  TITLE="$(echo "$URL" | sed -nE "${RULE}p")"
  if [ -n "$TITLE" ]; then
    break
  fi
done

if [ -z "$TITLE" ]; then
  TITLE="$(
    curl -L -s -A 'Mozilla/5.0' --max-time 2 "$URL" \
      | tr -d '\n' \
      | grep -ioE '<title[^>]*>[^<]+</title>' \
      | head -1 \
      | sed -E 's/<title[^>]*>//I;s/<\/title>//I' \
      | sed -E 's/ ·.*$//' \
      | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
  )"
fi

# Fallback if no title
if [ -z "$TITLE" ]; then
  TITLE="$URL"
fi

NEW_LINK="[$TITLE]($URL)"

# Copy to clipboard
printf '%s' "$NEW_LINK" | pbcopy

# Paste at cursor
osascript <<EOF
tell application "System Events"
    keystroke "v" using command down
end tell
EOF
