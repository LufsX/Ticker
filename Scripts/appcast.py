#!/usr/bin/env python3
"""Offline publisher scaffold. Never downloads Sparkle or contacts a feed."""
import argparse
import base64
import hashlib
from pathlib import Path
import plistlib
from urllib.parse import urlparse
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
out = root / '.build' / 'distribution'
p = argparse.ArgumentParser(description=__doc__)
p.add_argument('--url', required=True, help='Final HTTPS URL of the signed and stapled release zip')
p.add_argument('--signature', required=True, help='External Sparkle sign_update Ed25519 signature for that exact zip')
a = p.parse_args()
url = urlparse(a.url)
if url.scheme != 'https' or not url.hostname:
    p.error('A public HTTPS archive URL is required')
try:
    signature = base64.b64decode(a.signature, validate=True)
except ValueError:
    p.error('Invalid base64 signature')
if len(signature) != 64:
    p.error('Expected a 64-byte Ed25519 signature')
with (out / 'Ticker.app/Contents/Info.plist').open('rb') as stream:
    info = plistlib.load(stream)
version = info['CFBundleShortVersionString']
archive = out / f'Ticker-{version}.zip'
if not archive.is_file():
    p.error('Distribution archive required: ' + str(archive))
stamp = archive.with_suffix('.zip.sha256')
if not stamp.is_file() or stamp.read_text().split()[:1] != [hashlib.sha256(archive.read_bytes()).hexdigest()]:
    p.error('Archive does not match the digest from the completed notarization stage')
ns = 'http://www.andymatuschak.org/xml-namespaces/sparkle'
ET.register_namespace('sparkle', ns)
rss = ET.Element('rss', version='2.0')
channel = ET.SubElement(rss, 'channel')
ET.SubElement(channel, 'title').text = 'Ticker updates'
item = ET.SubElement(channel, 'item')
ET.SubElement(item, 'title').text = 'Ticker ' + version
for key, value in [('version', info['CFBundleVersion']), ('shortVersionString', version), ('minimumSystemVersion', info['LSMinimumSystemVersion'])]:
    ET.SubElement(item, '{%s}%s' % (ns, key)).text = value
ET.SubElement(item, 'enclosure', {'url': a.url, 'length': str(archive.stat().st_size), 'type': 'application/octet-stream', '{%s}edSignature' % ns: a.signature})
ET.indent(rss)
ET.ElementTree(rss).write(out / 'appcast.xml', encoding='utf-8', xml_declaration=True)
print(out / 'appcast.xml')
