"""Makes what the iPhone build needs besides the code: a configuration and a placeholder provisioning profile.

Telegram's own placeholder profile expired on 2026-10-30, so this copies it with new dates and our app id. The build
signs with Telegram's self-signed certificate, which no iPhone accepts: SideStore signs the app again with the user's
Apple ID when it installs it.

Usage: make_signing.py <output folder>, in the repository's root. Reads TG_API_ID and TG_API_HASH.
"""
import datetime
import json
import os
import plistlib
import subprocess
import sys

OLD_ID = 'ph.telegra.Telegraph'
# Telegram's build gives permissions only Telegram has to its own id. With another one they are left out.
APP_ID = 'io.github.cryptochad.emotion'

output = sys.argv[1]
os.makedirs(output + '/profiles', exist_ok=True)


def openssl(*arguments):
    return subprocess.run(['openssl', *arguments], stdout=subprocess.PIPE, check=True).stdout


profile = openssl('smime', '-inform', 'der', '-verify', '-noverify', '-in',
                  'build-system/fake-codesigning/profiles/Telegram.mobileprovision')
profile = plistlib.loads(profile.replace(OLD_ID.encode(), APP_ID.encode()))
now = datetime.datetime.now().replace(microsecond=0)
profile['CreationDate'] = now - datetime.timedelta(days=1)
profile['ExpirationDate'] = now + datetime.timedelta(days=365)

key, certificate, plain = (output + '/' + name for name in ['key.pem', 'certificate.pem', 'profile.plist'])
with open(output + '/request.cnf', 'w') as file:
    file.write('[req]\nprompt = no\ndistinguished_name = name\n[name]\nCN = Emotion placeholder\n')
openssl('req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '365', '-config', output + '/request.cnf',
        '-keyout', key, '-out', certificate)
with open(plain, 'wb') as file:
    plistlib.dump(profile, file)
openssl('smime', '-sign', '-binary', '-nodetach', '-outform', 'der', '-signer', certificate, '-inkey', key,
        '-in', plain, '-out', output + '/profiles/Telegram.mobileprovision')
for path in [key, certificate, plain, output + '/request.cnf']:
    os.remove(path)

with open('build-system/appstore-configuration.json') as file:
    configuration = json.load(file)
api_id = os.environ.get('TG_API_ID', '').strip()
api_hash = os.environ.get('TG_API_HASH', '').strip()
if api_id or api_hash:
    if not api_id.isdigit() or len(api_hash) != 32:
        sys.exit('TG_API_ID or TG_API_HASH is malformed')
else:
    # Compiles and fills the cache, but such an app can't sign in. The workflow doesn't hand it out.
    api_id, api_hash = '1', '0' * 32
configuration.update(bundle_id=APP_ID, api_id=api_id, api_hash=api_hash, enable_siri=False, enable_icloud=False)
with open(output + '/configuration.json', 'w') as file:
    json.dump(configuration, file)
print('Signing files and configuration are in place')
