# Historical ProMax crypto core for the native client (not activated)

This separate Swift package contains the original C core from the published
ProMax release `v1.3.0+124`, commit
`faa3ee59b7f70279389d962101bd7775dcc1379b`, directory `native/promax_crypto`.
The native target is based on cloud commit `09adde840c1461472661c56e662087f16d279412`.
The legacy ProMax protocol C sources, headers, tests and published synthetic
vectors are byte-identical to that release. The primitive library is updated
to the official Monocypher **4.0.3** release to address the EdDSA signing timing
leak disclosed 2026-06-15. The exact upstream archive was checked against its
published SHA-512. See Vendor/third_party/monocypher/SOURCE for the immutable
release commit and archive/file digests. The upstream C file, header and
dual-license are byte-identical to that verified release archive. The legacy
README/LICENSE dependency-version notes and SOURCE metadata are the only
other vendor changes (34 historical files unchanged). The MIT copyright
and license permissions remain intact. VENDOR-SHA256SUMS and VENDOR-GIT-BLOBS
record the actual package bytes; the latter is no longer a list of exclusively
historical Git blob IDs. Include the MIT and Monocypher notices with any future
binary distribution.

The package has no network dependency or Apple keychain dependency. SwiftPM
builds the same individual C99 source files as the legacy Makefile, with the
upstream-fixed Monocypher implementation. The Swift product exposes a bounded
wire-form classifier only. It is not referenced by project.yml, the running
session, or a send/receive path. The historical C API is available internally
for the next audited adapter; do not call secret state APIs from UI code.

## Evidence (synthetic only)

* The vendored C Makefile regression suite returns `ok`; its deterministic
  generator reproduces the complete checked-in public v3 vector byte-for-byte.
* The original Swift adapter previously passed 8/8 Debug and 8/8 Release
  tests against the historical implementation, decrypting independent Rust
  and v3 fixtures, matching the receiver state and rejecting replay. These
  historical results must be rerun against the updated library before Apple
  integration; the C regression and byte-identical vector tests below cover
  the updated C core only. No authentic accounts were read.
* The original kirillitsa wire representation is preserved; no emoji codec,
  translation, obfuscation, or new cipher/protocol. G1 uses the original
  `PMXG1:` + canonical Base64 envelope shape. Group header/type/length checks
  are classification only and do not authenticate the group or sender.
* Current KometTeam/Komet feature/FullStack at
  `99a80cd9885572934b1c3e76973b2d2f62bd1a78` uses its own KometCrypto APIs
  and pins crypto-core submodule `6e5dc4f97902b506b242a2433ee847060541dac4`.
  The ProMax source's Rust fixture passing is historical interoperability
  evidence, **not** a proof of current Komet/Kolibri or Asteroid E2EE compatibility.
  Actual current product-to-product compatibility still needs offline fixtures
  from that exact other implementation and then authorized device testing.

These are regression and build checks, not a cryptography/security audit.
The maintainer's current [known bugs](https://monocypher.org/bugs) still
describe a compiler-dependent timing leak of the comparison return value in
4.0.3 and below. A review of the ProMax wrappers found no accumulation of
secret comparison results; public-key/digest comparisons and separate
validity checks still need target-binary verification. The Argon2 work-area
wipe bug above 32 GiB is outside this core's capped 256 MiB export path,
which also wipes its work area; do not broaden that cap. The
[signing timing leak](https://monocypher.org/quality-assurance/disclosures)
fix does not substitute for constant-time checks of actual optimized
iOS/Android ARM binaries. No such assembly/ctgrind audit, iPhone/Xcode build,
or live end-to-end test has been done.
Do NOT advertise E2EE support or display a green verified badge on this basis.

## Safe next integration

`ProtectedTransport.classify` returns *candidates*, not authenticated records.
Bounded legacy alphabet parsing uses the original core. The C legacy header
and pairwise envelope shapes may overlap; malformed, unsupported and unknown
strings may still be protected. There is deliberately **no plaintext or boolean
safe-to-forward verdict**. If the record is a candidate, unsupported/malformed,
or its original authenticated provenance is unknown, the ordinary-message
archival/forwarding/cache path must not treat it as eligible based on classification.
A shape cannot grant consent, display a fingerprint, or produce verified state.

Before native E2EE can send anything, wire actual verified account/chat and
peer identity to the legacy signed offer/answer APIs. Explicitly confirm
local user intent; validate peer offer/answer and key ownership using the core
and exact session transcript; never accept from classification alone. Keep
the user-visible safety-number comparison and authenticated peer confirmation
in EncryptionConsentPolicy. Only after durable authenticated state commit and
both verification actions may that policy expose the green verified badge.
Use OS CSPRNG, serialize per account/peer/chat, commit ratchet and replay/tombstone
state atomically *before* sending/acknowledging, and retain deny-on-failure across
restart. No automatic fallback to plaintext and no debug output of state.
Group G1 requires verified member manifests, fresh epoch distribution to
remaining consenting members only, and reliable membership changes; keep disabled
until those are implemented. Do not retain protected/decrypted/disappearing content
in the ordinary offline cache or deleted-message export. This package does not
grant authority to read, archive, send or delete any user data.

Run standalone, with an installed Swift toolchain:
```sh
cd Packages/ProMaxLegacyCrypto
(cd Vendor && sha256sum -c ../VENDOR-SHA256SUMS)
(cd Vendor && make test)
swift test
swift test -c release
```
For macOS, use `shasum -a 256 -c` if sha256sum is not installed.
