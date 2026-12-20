# Third-Party Notices

MacPGP vendors `Vendor/RNPBridge/RNPBridge.xcframework`. The current bridge
metadata in `Vendor/RNPBridge/VERSION.json` identifies these upstream
components:

- `RNP` `0.18.1`
- `Botan` `3.11.1`
- `json-c` `0.18`

This file records the upstream license notices that apply to those components.
The copied RNP header records the Botan backend as `3.11.0`; the vendored
static archive contains Botan `3.11.1`. `Vendor/RNPBridge/VERSION.json` records
both values for auditability.

## RNP

- Upstream source: <https://github.com/rnpgp/rnp>
- License source: <https://raw.githubusercontent.com/rnpgp/rnp/main/LICENSE.md>
- Notes: The upstream `RNP` license file is a bundle of notices covering code
  under BSD-2-Clause, Apache-2.0, BSD-3-Clause, and MIT terms.

Current upstream notice summary:

- Ribose Inc. code: BSD-2-Clause
- NetPGP-derived code from The NetBSD Foundation: BSD-2-Clause
- Nominet UK code: Apache License 2.0
- Nominet UK code: BSD-3-Clause
- SHA-1 collision detection subset: MIT License

## Botan

- Upstream source: <https://github.com/randombit/botan>
- License source: <https://raw.githubusercontent.com/randombit/botan/master/license.txt>
- License: BSD-2-Clause
- Copyright: Copyright (C) 1999-2026 The Botan Authors

## json-c

- Upstream source: <https://github.com/json-c/json-c>
- License source: <https://raw.githubusercontent.com/json-c/json-c/master/COPYING>
- License: MIT
- Copyright:
  Copyright (c) 2009-2012 Eric Haszlakiewicz
  Copyright (c) 2004, 2005 Metaparadigm Pte Ltd

## Maintenance

If `Vendor/RNPBridge/VERSION.json` changes, update this file together with the
vendored bridge so the recorded component versions and license references stay
accurate. Run `scripts/check-rnp-bridge-security-metadata.sh` after any bridge
metadata or binary update.
