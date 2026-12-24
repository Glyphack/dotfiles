#!/usr/bin/env swift

// Required parameters:
// @raycast.schemaVersion 1
// @raycast.title OCR Clipboard
// @raycast.mode silent
// @raycast.icon 👁️
// @raycast.packageName Image Tools

// Documentation:
// @raycast.author glyphack
// @raycast.description OCR the image in the clipboard and copy the text

import AppKit
import Vision

func die(_ msg: String) -> Never {
  fputs("\(msg)\n", stderr)
  exit(1)
}

let pasteboard = NSPasteboard.general

guard let image = pasteboard.readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage,
      let imageData = image.tiffRepresentation
else {
  die("No image found in clipboard")
}

var recognizeTextRequest = RecognizeTextRequest()
recognizeTextRequest.automaticallyDetectsLanguage = true

guard let observations = try? await recognizeTextRequest.perform(on: imageData) else {
  die("Couldn't recognize text")
}

let result = observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
if result.isEmpty {
  die("No text found in image")
}

pasteboard.clearContents()
pasteboard.setString(result, forType: .string)
print("Copied OCR text to clipboard")
