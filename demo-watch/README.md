# demo-watch

A sample watch folder for the FortiBackup desktop agent. Point the agent at
this directory and click **Back up now**: ten files sail through, five are
stopped at the door.

Regenerate at any time with:

```bash
python tool/gen_demo_files.py
```

## The 10 good files

Ordinary business documents - CSV, JSON, XML, Markdown, plain text. Real
prose and tabular data are highly redundant, so they score **4.3-5.2
bits/byte**, far below the 7.5 threshold. Every one is chunked, encrypted,
deduplicated and uploaded normally.

| File | Bytes | Entropy |
|---|---:|---:|
| `finance/q3-budget.csv` | 2,921 | 4.760 |
| `finance/invoice-register.csv` | 19,529 | 4.702 |
| `reports/quarterly-review.md` | 2,793 | 4.574 |
| `reports/incident-log.txt` | 14,083 | 5.155 |
| `contracts/msa-acme.txt` | 4,329 | 4.462 |
| `contracts/nda-template.txt` | 4,333 | 4.478 |
| `data/customers.json` | 57,511 | 4.376 |
| `data/inventory.json` | 41,682 | 4.518 |
| `data/config.xml` | 1,047 | 4.802 |
| `data/changelog.md` | 3,410 | 4.590 |

## The 5 threat files

Files carrying the double extension ransomware leaves behind after
encrypting a document in place. They score **≈7.999 bits/byte**, trip
`EntropyService.anomalyThreshold`, and are quarantined at the first block -
before anything is encrypted or uploaded. `BlockSplitterService` then
abandons that file and moves on, so the run still completes and the ten good
files are still protected; the snapshot is marked `flagged`, the five paths
land in `quarantined_paths`, and a row appears in `quarantine_alerts` for
each one.

| File | Bytes | Entropy |
|---|---:|---:|
| `finance/payroll-2026.xlsx.locked` | 96,000 | 7.998 |
| `reports/board-deck.pptx.crypted` | 412,000 | 8.000 |
| `contracts/master-agreement.pdf.enc` | 168,000 | 7.999 |
| `data/customer-db.sql.wcry` | 640,000 | 8.000 |
| `data/archive-2025.zip.locky` | 244,000 | 7.999 |

They sit in the same folders as the good files on purpose: ransomware
encrypts documents where it finds them, so a realistic run has both kinds
mixed together rather than neatly separated.

**These files are not malware.** Each one is nothing but random bytes from
`os.urandom` - no code, no payload, nothing that executes. They contain no
encrypted data and no key exists, because there was never any plaintext.
Their only property is being statistically indistinguishable from an
encrypted file, which is precisely what the detector measures. The
extensions are cosmetic.

## Why entropy separates the two

Shannon entropy measures how unpredictable each byte is, in bits per byte,
with 8.0 as the ceiling for 8-bit symbols. Authored content is repetitive -
English prose reuses `e` and `the` constantly, JSON reuses its punctuation
and key names - so a frequency table over it is lopsided and the score
lands near 4-5. Encrypted output is designed to be indistinguishable from
noise, so every byte value appears about equally often and the score pins
near 8.0. The gap between roughly 5 and roughly 8 is wide, stable, and needs
no signatures or file-type knowledge to exploit.

Each file here is under the agent's 4 MB block size, so one file produces
exactly one block - one row in the console, one entropy score, one verdict.

## Clearing a threat

In the console's **Threats** tab, *Allow* records an operator approval keyed
on the block's hash, so the next run uploads that exact content instead of
re-flagging it (`_wasApprovedByOperator` in `BlockSplitterService`). *Delete*
removes the index row and its ciphertext. Leaving a file in place unresolved
means it gets re-flagged on every scheduled run, which is the behaviour the
seeded `flagged` snapshots in `supabase/seed/demo_data.sql` imitate.
