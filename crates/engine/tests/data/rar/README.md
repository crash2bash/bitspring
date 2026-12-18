# RAR test archives

Three archives from libarchive's test suite (libarchive/test/*.rar.uu in libarchive 3.8.11,
decoded from uuencoding, names unchanged), as the `rar-reader` crate carries them in
`tests/fixtures/libarchive`. They are part of libarchive and are distributed under its
2-clause BSD license (the text and the copyright notices are in NOTICE at the top of this
repository); copyright the libarchive contributors who made them.

| File | What it is |
| --- | --- |
| `test_read_format_rar_compress_normal.rar` | RAR 4, compressed (LZSS) |
| `test_read_format_rar5_compressed.rar` | RAR 5, compressed |
| `test_read_format_rar5_solid.rar` | RAR 5, solid |

`archive.rs` checks with them that a compressed entry read through the engine's spool is what
the reader unpacks. No program that makes RAR archives is used anywhere in this repository:
the tests with audio in a RAR write a stored RAR 5 archive themselves.
