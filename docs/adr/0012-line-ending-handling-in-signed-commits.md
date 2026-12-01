# ADR 12: Line-Ending Handling in `New-GhSignedCommit`

## Status

Accepted — 2026-12-01

## Context

- `New-GhSignedCommit` commits addition content byte-for-byte:
  `LiteralPath` reads raw bytes and `Content` is UTF-8 encoded as given.
  Neither applies git's `core.autocrlf` or `.gitattributes`.
- Issue #40: on Windows, a CRLF working-tree file was committed as CRLF
  into an LF repository (`PS-MCS/gh-org#169`). A two-line change became a
  whole-file diff (+84/-83). The commit was valid and signed, so nothing
  failed; it was caught only in review.
- Raw bytes are documented behavior and keep binary files safe.
- The function is also used to seed new repositories, where no
  `.gitattributes` exists to protect the caller.

Forces:

- The default must not change what existing callers commit.
- Binary content must never be altered unless the caller asks, and even
  then not at all.
- Honoring the target repository's `.gitattributes` would be the most
  git-like behavior, but needs a contents fetch and attribute parsing per
  call.

## Decision

Keep raw bytes as the default and add two things:

1. **Warn.** When an addition's bytes contain `\r\n` and no NUL byte, emit
   `Write-Warning` naming the path. Applies to both `Content` and
   `LiteralPath`.
2. **Opt-in `-NormalizeLineEndings` switch.** Converts each `\r\n` to
   `\n` in text additions (no NUL byte). A lone `\r` is left alone. The
   warning is not emitted when the switch is set.

Supporting choices:

- **NUL byte means binary.** A cheap, deterministic heuristic with no
  extension list. Binary content is exempt from both the warning and
  normalization, even with the switch.
- **Function-wide switch**, not a per-addition key, to keep parameter
  surface small.
- **Byte-level conversion**, no re-encoding, so BOMs and encoding are
  preserved.
- The check runs during addition resolution, before `ShouldProcess`, so
  `-WhatIf` also surfaces the warning.
- `.gitattributes` honoring is rejected as not worth the complexity.

## Consequences

Positive:

- The gh-org#169 failure mode is surfaced instead of silent, and
  correctable with one switch.
- Default output is unchanged for LF and binary content.

Negative:

- Callers who intentionally commit CRLF (for example `.bat` files) get a
  warning they can only silence with `-WarningAction SilentlyContinue`.
- The NUL heuristic can misclassify exotic content (for example UTF-16
  text contains NUL bytes and is treated as binary), so it is neither
  warned about nor normalized.
- Normalization is a blanket CRLF to LF; it does not honor per-path
  `eol` attributes.
