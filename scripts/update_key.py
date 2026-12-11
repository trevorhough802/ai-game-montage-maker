#!/usr/bin/env python3
"""Generate the Ed25519 key that signs update manifests.

Run once on your own machine:

    pip install cryptography
    python scripts/update_key.py

Then add the printed PRIVATE value as a repository secret named
UPDATE_SIGNING_KEY (GitHub: Settings > Secrets and variables > Actions).
Release builds derive the public key from it and bake it into the app, so
the app only accepts engine updates signed by you. Never commit the private
value or paste it anywhere else.
"""
import base64

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

key = Ed25519PrivateKey.generate()
seed = key.private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw, serialization.NoEncryption())
pub = key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
print("PRIVATE (UPDATE_SIGNING_KEY secret):", base64.b64encode(seed).decode())
print("public (baked into the app automatically):", base64.b64encode(pub).decode())
