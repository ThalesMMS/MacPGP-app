# Fuzzing

libFuzzer targets for the parsers that read untrusted input (issue #185):

| Target               | Input                                              | Code under test |
| -------------------- | -------------------------------------------------- | --------------- |
| `PacketParserFuzz`   | signatures and armor from files, the clipboard, Finder | `OpenPGPPacketParser`, `PGPArmorDetector` |
| `HKPIndexFuzz`       | keyserver index responses                          | `HKPIndexParser` |
| `BackupEnvelopeFuzz` | backup files chosen for restore                    | `EncryptedBackupEnvelope.validatedHeader(of:)` |

The envelope target stops before key derivation, which is slow by design.
librnp itself is fuzzed upstream through OSS-Fuzz.

## Running

Xcode's toolchain does not ship libFuzzer. Install a toolchain from
[swift.org](https://www.swift.org/install/macos/), then:

```bash
TOOLCHAINS=swift scripts/fuzz.sh            # every target, 60 s each
TOOLCHAINS=swift scripts/fuzz.sh HKPIndexFuzz 600
```

Each target is built with `-sanitize=fuzzer,address` from the app's own source
files, in the app's language mode and default isolation.

- `Corpus/<target>/` holds the seed inputs. libFuzzer grows a working corpus
  under `.build/corpus/<target>/` and never modifies the seeds.
- A crashing input is written to `Crashes/<target>/` (ignored by git). Fix the
  bug and add the input as a regression case to
  `MacPGP/MacPGPTests/MalformedInputMutationTests.swift`.

`scripts/fuzz.sh` lists environment overrides for running on Linux against a
system librnp.
