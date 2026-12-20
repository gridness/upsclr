#!/usr/bin/env python3
"""Generate a Sparkle 2 appcast.xml for a signed Upsclr DMG release."""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
from email.utils import format_datetime
from pathlib import Path
from xml.sax.saxutils import escape


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate Sparkle 2 appcast.xml")
    parser.add_argument("--version", required=True, help="Release version without leading v (e.g. 1.0.0)")
    parser.add_argument("--dmg-name", required=True, help="DMG asset filename (e.g. Upsclr_1.0.0_arm64.dmg)")
    parser.add_argument("--ed-signature", required=True, help="Base64 Sparkle EdDSA signature")
    parser.add_argument("--length", required=True, type=int, help="DMG byte length")
    parser.add_argument("--repo", default="gridness/upsclr", help="GitHub owner/repo")
    parser.add_argument("--min-macos", default="15.0", help="Minimum macOS version")
    parser.add_argument("--output", required=True, type=Path, help="Output appcast.xml path")
    args = parser.parse_args()

    pub_date = format_datetime(datetime.now(timezone.utc))
    tag = f"v{args.version}"
    dmg_url = f"https://github.com/{args.repo}/releases/download/{tag}/{args.dmg_name}"
    notes_url = f"https://github.com/{args.repo}/releases/tag/{tag}"
    homepage = f"https://github.com/{args.repo}"

    xml = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Upsclr Updates</title>
    <link>{escape(homepage)}</link>
    <description>Offline Apple Silicon Core ML image upscaler updates</description>
    <language>en</language>
    <item>
      <title>Upsclr {escape(args.version)}</title>
      <pubDate>{escape(pub_date)}</pubDate>
      <sparkle:version>{escape(args.version)}</sparkle:version>
      <sparkle:shortVersionString>{escape(args.version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{escape(args.min_macos)}</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>{escape(notes_url)}</sparkle:releaseNotesLink>
      <enclosure
        url="{escape(dmg_url)}"
        sparkle:edSignature="{escape(args.ed_signature)}"
        length="{args.length}"
        type="application/octet-stream" />
    </item>
  </channel>
</rss>
"""
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(xml, encoding="utf-8")
    print(f"Wrote Sparkle appcast -> {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
