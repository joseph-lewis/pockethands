# Third-Party Software Notices and Licenses — PocketHands

PocketHands is a commercial product built by JelTech Solutions. It includes
open-source software that is governed by separate license terms.

This document is the authoritative attribution source for **all** third-party
software bundled with the PocketHands Flutter mobile client and the
PocketHands server overlay. Each component is listed below with:

- A short description of what it is and how PocketHands uses it.
- Its upstream homepage / source repository.
- The license under which we redistribute it.
- The full text of the license.

The Flutter app surfaces a user-facing version of this information through
**Settings → About → Open-source Licenses**, which opens Flutter's built-in
`LicensePage` (populated by the entries we register at startup via
`LicenseRegistry.addLicense`). The text in this file is the master copy; the
in-app text is intentionally kept identical so users can verify it both on
the device and in the source.

---

## 1. OpenHands (formerly OpenDevin) — MIT License

**What it is.** OpenHands is an open-source AI software-development agent
maintained by All Hands AI and a wider community. PocketHands embeds the
OpenHands agent server as the conversation / agent runtime behind the
PocketHands mobile UI; the PocketHands Flutter app talks to a self-hosted
OpenHands deployment over HTTPS.

**How we use it.** We bundle OpenHands as a server-side dependency, layered
under our own overlay patches in `.pockethands-patches/v0/`. We do not modify
upstream OpenHands files in place — every change we ship to the OpenHands
codebase is delivered as an overlay file that the rebuild script copies on
top of a pinned upstream checkout. None of the bundled files originate from
the upstream `enterprise/` directory (which is governed by a separate
commercial-use license — see §1.1 below); only files licensed under MIT are
redistributed by PocketHands.

**Source.** <https://github.com/OpenHands/OpenHands> (transferred from the
former `All-Hands-AI/OpenHands` org in late 2025).

**Pinned version.** See the comment block at the top of the rebuild script
in `.pockethands-patches/v0/server/scripts/` for the exact upstream commit
SHA pinned in the current PocketHands release.

**License.** MIT.

### 1.1 Why none of the OpenHands `enterprise/` directory is bundled

OpenHands' repository carries a dual license: code outside `enterprise/` is
MIT-licensed, while code inside `enterprise/` is governed by the
[PolyForm Free Trial License 1.0.0](https://polyformproject.org/licenses/free-trial/1.0.0/),
which restricts commercial redistribution and limits use to 30 days per
calendar year without a paid commercial license.

PocketHands **does not** include, modify, derive from, or otherwise
redistribute any code from `OpenHands/enterprise/`. This was verified by:

1. A repository-wide grep for `enterprise/` path references inside
   `.pockethands-patches/v0/` (zero matches that derive from the upstream
   enterprise tree — the only hits are documentation strings naming the
   `AuthType.ENTERPRISE_SSO` enum value, which lives in the MIT-licensed
   portion of OpenHands, and one doc comment mentioning GitHub Enterprise
   as out-of-scope per the PRD).
2. A manual audit of `.pockethands-patches/v0/openhands/` to confirm every
   file is either authored by PocketHands or copied from a non-enterprise
   path of upstream OpenHands.
3. A grep for any Python import path beginning with `openhands.enterprise`,
   which returns zero results across the whole PocketHands repository.

The audit script lives at `docs/COMMERCIALIZATION_CHECKLIST.md` (see "Audit
A — enterprise/ tree isolation").

### 1.2 OpenHands MIT license text

```
The MIT License (MIT)

Copyright © 2025 OpenHands contributors (formerly All Hands AI)

Permission is hereby granted, free of charge, to any person
obtaining a copy of this software and associated documentation
files (the "Software"), to deal in the Software without
restriction, including without limitation the rights to use,
copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following
conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES
OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
OTHER DEALINGS IN THE SOFTWARE.
```

---

## 2. Flutter SDK dependencies (Dart packages)

The PocketHands Flutter client depends on a number of Dart/Flutter packages
listed in `pockethands/pubspec.yaml`. Each of those packages carries its own
license, the great majority of which are permissive (BSD-3-Clause, MIT, or
Apache-2.0). Flutter's `LicensePage` enumerates all of them automatically
at runtime by walking the `pubspec.lock` graph — open
**Settings → About → Open-source Licenses** in the running app to see the
authoritative per-package list and license text for the build you are
running.

This document does not duplicate that list because it is build-specific (it
changes any time `flutter pub upgrade` resolves a different package
version), and the in-app `LicensePage` is the canonical source for it.

---

## 3. Python server-overlay dependencies

The PocketHands server overlay (`.pockethands-patches/v0/`) layers on top of
the OpenHands server, which in turn declares its own Python dependencies in
its `pyproject.toml`. Those upstream Python dependencies — FastAPI, Pydantic,
SQLAlchemy, Alembic, httpx, etc. — are the responsibility of the OpenHands
project and ship under their own (mostly MIT / BSD / Apache-2.0) licenses,
as resolved by the OpenHands `poetry.lock` at the pinned upstream commit.

PocketHands does not add net-new Python dependencies in the overlay; the
overlay reuses only the libraries already declared by upstream OpenHands.

For a build-specific bill of materials, generate it on the server with:

```bash
pip-licenses --from=mixed --format=markdown --output-file=/tmp/pockethands-server-bom.md
```

against the deployed virtualenv. We do not check the BOM into source
control because it changes any time upstream OpenHands bumps a dep.

---

## 4. Sentinel, MemPalace, and other JelTech-authored components

`pockethands/sentinel-core`, `sentinel_proxy`, `mempalace_bridge`,
`windows_bridge`, and everything outside `.pockethands-patches/v0/openhands/`
that does not carry an explicit third-party license header is original work
by JelTech Solutions and is NOT open-source. These components are bundled
with PocketHands under the PocketHands commercial license; redistribution
or reuse outside a properly-licensed PocketHands deployment is not
permitted.

---

## 5. Trademarks and naming

- "OpenHands" and the 👐 logo are trademarks of the OpenHands project /
  All Hands AI. PocketHands uses the name "OpenHands" descriptively (e.g.
  "self-hosted OpenHands server", "OpenHands docs") to refer to the
  upstream project as required by the MIT attribution clause. PocketHands
  does not use the 👐 logo, the OpenHands wordmark in branding, or any
  variation that would imply official affiliation, endorsement, or
  partnership with All Hands AI.
- "PocketHands" is the trademark of JelTech Solutions. No relationship,
  endorsement, or sponsorship by All Hands AI is claimed or implied.

---

## 6. Reporting attribution errors

If you believe a component is missing from this notice, attributed to the
wrong upstream, or carrying the wrong license text, please open an issue at
the PocketHands repository (or contact JelTech Solutions support) and we'll
correct it on the next release.

---

_This file is maintained by hand and reviewed on every release. Last
reviewed: 2026-05-28._
