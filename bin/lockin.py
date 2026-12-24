#!/usr/bin/env python3

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Focus session
# @raycast.mode silent

# Optional parameters:
# @raycast.icon 🎯
# @raycast.argument1 { "type": "dropdown", "placeholder": "category", "default": "Track", "data": [{ "title": "Track", "value": "Track" }, { "title": "Writing", "value": "Writing" }, { "title": "Programming", "value": "Programming" }, { "title": "Work", "value": "Work" }, { "title": "Reading", "value": "Reading" }, { "title": "AFK", "value": "AFK" }, { "title": "Break", "value": "Break" }] }
# @raycast.argument2 { "type": "text", "placeholder": "what are you doing", "optional": true }
# @raycast.argument3 { "type": "text", "placeholder": "minutes, default 30", "optional": true }

# Documentation:
# @raycast.author glyphack
# @raycast.description Start a focus session of the chosen category

# /// script
# requires-python = ">=3.9"
# dependencies = []
# ///

from log import arg, track_time

track_time(arg(1) or "Track", message=arg(2), duration=arg(3))
