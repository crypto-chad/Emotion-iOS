"""Writes the SideStore source: the file that tells the iPhone about the newest build.

SideStore refuses the app if its version differs from the one given here, or if it asks for a permission that isn't
listed, so everything is read from the app itself.

Usage: make_source.py <ipa> <release tag> <output json>
"""
import datetime
import hashlib
import json
import os
import plistlib
import re
import sys
import zipfile

REPO = 'crypto-chad/Emotion-iOS'
ICON = 'Telegram/Telegram-iOS/AppIcons.xcassets/BlueIcon.appiconset/Icon1@180x180.png'

ipa, tag, output = sys.argv[1:]
with zipfile.ZipFile(ipa) as archive:
    info_path = next(name for name in archive.namelist() if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist', name))
    info = plistlib.loads(archive.read(info_path))
    executable = archive.read(os.path.dirname(info_path) + '/' + info['CFBundleExecutable'])
# The signature at the end of the executable holds the entitlements as a property list.
entitlements = next(
    plist for plist in (plistlib.loads(match) for match in re.findall(rb'<\?xml(?:(?!<\?xml).)*?</plist>', executable[-4_000_000:], re.S))
    if 'application-identifier' in plist)
with open(ipa, 'rb') as file:
    digest = hashlib.sha256(file.read()).hexdigest()

source = {
    'name': 'Emotion',
    'identifier': info['CFBundleIdentifier'] + '.source',
    'subtitle': 'Telegram with sound stickers',
    'apps': [{
        'name': 'Emotion',
        'bundleIdentifier': info['CFBundleIdentifier'],
        'developerName': 'crypto-chad',
        'subtitle': 'Telegram with sound stickers',
        'localizedDescription': 'An unofficial Telegram app that plays sound stickers right in the chat.',
        'iconURL': 'https://raw.githubusercontent.com/{}/emotion/{}'.format(REPO, ICON),
        'versions': [{
            'version': info['CFBundleShortVersionString'],
            'date': datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
            'localizedDescription': 'Build ' + info['CFBundleVersion'],
            'downloadURL': 'https://github.com/{}/releases/download/{}/{}'.format(REPO, tag, os.path.basename(ipa)),
            'size': os.path.getsize(ipa),
            'sha256': digest,
            'minOSVersion': info['MinimumOSVersion'],
        }],
        'appPermissions': {
            'entitlements': sorted(entitlements),
            'privacy': {key: value for key, value in sorted(info.items()) if 'UsageDescription' in key},
        },
    }],
    'news': [],
}
with open(output, 'w') as file:
    json.dump(source, file, indent=2)
print(json.dumps(source, indent=2))
