#!/usr/bin/env python3
"""Print the base64 public key for the UPDATE_SIGNING_KEY env var (used by CI)."""
import base64
import os

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

seed = os.environ.get("UPDATE_SIGNING_KEY", "").strip()
if seed:
    pub = Ed25519PrivateKey.from_private_bytes(base64.b64decode(seed)).public_key()
    print(base64.b64encode(pub.public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)).decode())
