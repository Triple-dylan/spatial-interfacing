"""Write the Sparkle update feed for one build, signed with the update key.

usage: appcast.py ZIP BUILD_NUMBER DOWNLOAD_URL OUT_XML
The private key (base64 of the 32-byte Ed25519 seed) comes from SPARKLE_ED_PRIVATE_KEY.
"""
import base64
import email.utils
import os
import sys

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

zip_path, build, url, out = sys.argv[1:5]
seed = base64.b64decode(os.environ["SPARKLE_ED_PRIVATE_KEY"].strip())
key = Ed25519PrivateKey.from_private_bytes(seed[:32])
data = open(zip_path, "rb").read()
sig = base64.b64encode(key.sign(data)).decode()
key.public_key().verify(base64.b64decode(sig), data)
short = f"1.0.{build}"
xml = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Spatial Interface</title>
    <item>
      <title>Spatial Interface {short}</title>
      <pubDate>{email.utils.formatdate(usegmt=True)}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{short}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
      <enclosure url="{url}" length="{len(data)}" type="application/octet-stream" sparkle:edSignature="{sig}"/>
    </item>
  </channel>
</rss>
"""
open(out, "w").write(xml)
