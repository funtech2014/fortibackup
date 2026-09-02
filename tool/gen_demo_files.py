#!/usr/bin/env python3
"""Generates the demo watch folder the agent points at.

Produces two kinds of file:

  * 10 "good" business documents - structured text (CSV/JSON/XML/Markdown).
    Real prose and tabular data are highly redundant, so these land around
    4.3-5.5 bits/byte, comfortably under EntropyService.anomalyThreshold
    (7.5) and never quarantined.

  * 5 "threat" files - cryptographically random bytes carrying the
    double-extension naming ransomware leaves behind (`.locked`, `.crypted`,
    ...). Uniform random data pins near the 8.0 ceiling, so each one trips
    the heuristic in BlockSplitterService and is withheld from cold storage.
    They contain no code and do nothing; they are inert random noise whose
    only purpose is to be statistically indistinguishable from an encrypted
    file, which is exactly what the detector keys on.

Every file is kept under BlockSplitterService.defaultBlockSize (4 MB) so it
splits into exactly one block - one file, one block, one row in the console.

Usage:  python tool/gen_demo_files.py
"""

from __future__ import annotations

import json
import math
import os
import random
from collections import Counter
from datetime import date, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent / "demo-watch"

# Deterministic prose/table content so re-running produces identical good
# files; the threat files use os.urandom and are different every time (which
# is realistic - each encrypted file is unique ciphertext).
RNG = random.Random(20260901)


# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------

def shannon(data: bytes) -> float:
    """Bits per byte, matching lib/services/entropy_service.dart exactly."""
    if not data:
        return 0.0
    total = len(data)
    return -sum(
        (c / total) * math.log2(c / total) for c in Counter(data).values()
    )


def write(relative: str, content: bytes | str) -> Path:
    path = ROOT / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    if isinstance(content, str):
        # newline="" + explicit \n keeps byte counts identical on Windows.
        path.write_text(content, encoding="utf-8", newline="")
    else:
        path.write_bytes(content)
    return path


VENDORS = [
    "Northwind Supply", "Acme Logistics", "Belfry Consulting", "Corvus Media",
    "Delta Print Works", "Eastgate Fuel", "Fairline Legal", "Granite IT",
    "Harbour Catering", "Ironwood Facilities", "Juniper Travel", "Kestrel Ads",
]
DEPARTMENTS = ["Operations", "Marketing", "Engineering", "Facilities",
               "Legal", "Sales", "Support", "Finance"]
CITIES = ["Lagos", "Abuja", "Ibadan", "Port Harcourt", "Kano", "Enugu",
          "Benin City", "Kaduna"]


# ---------------------------------------------------------------------------
# 10 good files
# ---------------------------------------------------------------------------

def q3_budget_csv() -> str:
    lines = ["department,line_item,budget_ngn,spent_ngn,variance_ngn,quarter"]
    for dept in DEPARTMENTS:
        for item in ["Salaries", "Software licences", "Travel", "Utilities",
                     "Training", "Equipment", "Contractors"]:
            budget = RNG.randrange(400_000, 9_000_000, 5_000)
            spent = int(budget * RNG.uniform(0.62, 1.14))
            lines.append(
                f"{dept},{item},{budget},{spent},{budget - spent},2026-Q3"
            )
    return "\n".join(lines) + "\n"


def invoice_register_csv() -> str:
    lines = ["invoice_no,vendor,issued,due,amount_ngn,status,po_reference"]
    day = date(2026, 4, 1)
    for i in range(1, 261):
        issued = day + timedelta(days=RNG.randrange(0, 150))
        amount = RNG.randrange(45_000, 4_800_000, 500)
        status = RNG.choice(
            ["paid", "paid", "paid", "approved", "pending", "disputed"]
        )
        lines.append(
            f"INV-2026-{i:04d},{RNG.choice(VENDORS)},{issued},"
            f"{issued + timedelta(days=30)},{amount},{status},"
            f"PO-{RNG.randrange(10000, 99999)}"
        )
    return "\n".join(lines) + "\n"


def quarterly_review_md() -> str:
    parts = [
        "# Quarterly Business Review - Q3 2026\n",
        "\n## Summary\n\n",
        "Revenue finished the quarter ahead of plan, carried mostly by the "
        "renewal book rather than new logos. Gross margin held steady "
        "despite the increase in infrastructure spend, and headcount "
        "growth stayed inside the approved envelope.\n",
    ]
    for dept in DEPARTMENTS:
        parts.append(f"\n## {dept}\n\n")
        for _ in range(RNG.randrange(3, 6)):
            parts.append(
                f"- {RNG.choice(['Delivered', 'Completed', 'Started', 'Closed out', 'Renegotiated'])} "
                f"{RNG.choice(['the vendor consolidation', 'the regional rollout', 'onboarding for the new team', 'the annual audit response', 'the tooling migration', 'the service review'])} "
                f"in {RNG.choice(CITIES)}, tracking "
                f"{RNG.randrange(2, 19)}% {RNG.choice(['ahead of', 'behind'])} plan.\n"
            )
    parts.append(
        "\n## Risks\n\n"
        "The single-supplier exposure in Facilities remains unresolved and "
        "is now the oldest item on the register. Legal has asked for a "
        "second quote before the November renewal date.\n"
    )
    return "".join(parts)


def incident_log_txt() -> str:
    lines = []
    stamp = date(2026, 6, 1)
    for i in range(180):
        lines.append(
            f"{stamp + timedelta(days=i // 6)} "
            f"{RNG.randrange(0, 24):02d}:{RNG.randrange(0, 60):02d}:{RNG.randrange(0, 60):02d} "
            f"[{RNG.choice(['INFO', 'INFO', 'INFO', 'WARN', 'ERROR'])}] "
            f"{RNG.choice(['scheduler', 'watcher', 'uploader', 'crypto', 'dedup'])} "
            f"- {RNG.choice(['run completed', 'watch folder rescanned', 'block uploaded', 'duplicate skipped', 'retry after timeout', 'connection re-established', 'manifest written'])} "
            f"(run={RNG.randrange(1000, 9999)}, files={RNG.randrange(1, 400)})"
        )
    return "\n".join(lines) + "\n"


def contract_txt(title: str, counterparty: str) -> str:
    clauses = [
        "The parties agree that the services described in Schedule 1 shall "
        "be performed with reasonable skill and care, in accordance with "
        "the timetable set out therein.",
        "Each party shall keep confidential all information disclosed to it "
        "by the other party that is marked confidential or that ought "
        "reasonably to be regarded as confidential.",
        "Neither party shall be liable for any failure or delay in "
        "performing its obligations where such failure or delay results "
        "from circumstances beyond its reasonable control.",
        "This agreement may be terminated by either party on ninety (90) "
        "days written notice, without penalty, provided that all sums then "
        "due remain payable.",
        "Any variation to this agreement shall be in writing and signed by "
        "an authorised representative of each party.",
        "The receiving party shall return or destroy all confidential "
        "material within thirty (30) days of a written request to do so.",
        "This agreement shall be governed by and construed in accordance "
        "with the laws of the Federal Republic of Nigeria.",
    ]
    out = [f"{title}\n", "=" * len(title) + "\n\n",
           f"Between: FortiBackup Systems Limited\n",
           f"And:     {counterparty}\n",
           f"Dated:   {date(2026, RNG.randrange(1, 9), RNG.randrange(1, 28))}\n\n"]
    n = 1
    for _ in range(4):
        for clause in clauses:
            out.append(f"{n}. {clause}\n\n")
            n += 1
    out.append("Signed for and on behalf of the parties above.\n")
    return "".join(out)


def customers_json() -> str:
    rows = []
    for i in range(1, 221):
        rows.append({
            "id": f"CUST-{i:05d}",
            "name": f"{RNG.choice(VENDORS)} ({RNG.choice(CITIES)})",
            "segment": RNG.choice(["enterprise", "mid-market", "smb"]),
            "city": RNG.choice(CITIES),
            "since": str(date(RNG.randrange(2018, 2026), RNG.randrange(1, 13), RNG.randrange(1, 28))),
            "seats": RNG.randrange(3, 900),
            "arr_ngn": RNG.randrange(250_000, 42_000_000, 1000),
            "renewal_risk": RNG.choice(["low", "low", "low", "medium", "high"]),
            "active": RNG.random() > 0.12,
        })
    return json.dumps({"generated": "2026-09-01", "customers": rows}, indent=2) + "\n"


def inventory_json() -> str:
    rows = []
    for i in range(1, 181):
        rows.append({
            "sku": f"SKU-{RNG.randrange(100000, 999999)}",
            "description": f"{RNG.choice(['Laptop dock', 'Monitor arm', 'Network switch', 'UPS unit', 'Access point', 'Label printer', 'Barcode scanner'])} "
                           f"model {RNG.choice('ABCDEFGH')}{RNG.randrange(10, 99)}",
            "warehouse": RNG.choice(CITIES),
            "on_hand": RNG.randrange(0, 500),
            "reorder_level": RNG.randrange(5, 80),
            "unit_cost_ngn": RNG.randrange(4_000, 900_000, 100),
            "last_counted": str(date(2026, RNG.randrange(1, 9), RNG.randrange(1, 28))),
        })
    return json.dumps({"warehouse_snapshot": "2026-09-01", "items": rows}, indent=2) + "\n"


def config_xml() -> str:
    out = ['<?xml version="1.0" encoding="UTF-8"?>\n', "<fortibackup-config>\n",
           "  <agent>\n",
           "    <schedule-interval-hours>4</schedule-interval-hours>\n",
           "    <block-size-bytes>4194304</block-size-bytes>\n",
           "    <entropy-threshold>7.5</entropy-threshold>\n",
           "    <watch-debounce-seconds>30</watch-debounce-seconds>\n",
           "  </agent>\n", "  <exclusions>\n"]
    for pattern in ["*.tmp", "~$*", "Thumbs.db", ".DS_Store", "*.partial",
                    "node_modules/**", ".git/**", "*.lock", "desktop.ini"]:
        out.append(f'    <pattern glob="{pattern}" reason="transient" />\n')
    out.append("  </exclusions>\n  <retention>\n")
    for name, days in [("hourly", 2), ("daily", 30), ("weekly", 180),
                       ("monthly", 1095), ("yearly", 3650)]:
        out.append(f'    <tier name="{name}" keep-days="{days}" />\n')
    out.append("  </retention>\n</fortibackup-config>\n")
    return "".join(out)


def changelog_md() -> str:
    out = ["# Changelog\n\n",
           "All notable changes to the FortiBackup agent.\n"]
    for major, minor in [(1, 4), (1, 3), (1, 2), (1, 1), (1, 0), (0, 9)]:
        for patch in range(3, -1, -1):
            out.append(f"\n## {major}.{minor}.{patch}\n\n")
            for _ in range(RNG.randrange(2, 5)):
                out.append(
                    f"- {RNG.choice(['Fixed', 'Added', 'Changed', 'Removed'])} "
                    f"{RNG.choice(['the retry backoff on upload failure', 'per-file manifest ordering', 'the entropy sample window', 'duplicate detection across runs', 'the tray icon status colours', 'restore progress reporting', 'the watch-folder debounce'])}.\n"
                )
    return "".join(out)


GOOD_FILES = [
    ("finance/q3-budget.csv", q3_budget_csv),
    ("finance/invoice-register.csv", invoice_register_csv),
    ("reports/quarterly-review.md", quarterly_review_md),
    ("reports/incident-log.txt", incident_log_txt),
    ("contracts/msa-acme.txt",
     lambda: contract_txt("MASTER SERVICES AGREEMENT", "Acme Logistics Limited")),
    ("contracts/nda-template.txt",
     lambda: contract_txt("MUTUAL NON-DISCLOSURE AGREEMENT", "[Counterparty]")),
    ("data/customers.json", customers_json),
    ("data/inventory.json", inventory_json),
    ("data/config.xml", config_xml),
    ("data/changelog.md", changelog_md),
]

# ---------------------------------------------------------------------------
# 5 threat files - inert random noise with ransomware-style double extensions
# ---------------------------------------------------------------------------

THREAT_FILES = [
    ("finance/payroll-2026.xlsx.locked", 96_000),
    ("reports/board-deck.pptx.crypted", 412_000),
    ("contracts/master-agreement.pdf.enc", 168_000),
    ("data/customer-db.sql.wcry", 640_000),
    ("data/archive-2025.zip.locky", 244_000),
]


def main() -> None:
    ROOT.mkdir(parents=True, exist_ok=True)
    results = []

    for relative, builder in GOOD_FILES:
        path = write(relative, builder())
        results.append(("good", relative, path.stat().st_size,
                        shannon(path.read_bytes())))

    for relative, size in THREAT_FILES:
        path = write(relative, os.urandom(size))
        results.append(("THREAT", relative, path.stat().st_size,
                        shannon(path.read_bytes())))

    print(f"\n  {ROOT}\n")
    print(f"  {'kind':<7} {'file':<40} {'bytes':>9}  {'H':>6}  verdict")
    print("  " + "-" * 78)
    bad = 0
    for kind, relative, size, h in results:
        flagged = h >= 7.5 and size >= 256
        verdict = "QUARANTINE" if flagged else "backed up"
        if (kind == "THREAT") != flagged:
            verdict += "   <-- WRONG"
            bad += 1
        print(f"  {kind:<7} {relative:<40} {size:>9,}  {h:>6.3f}  {verdict}")

    good_n = sum(1 for r in results if r[0] == "good")
    threat_n = len(results) - good_n
    print(f"\n  {good_n} good + {threat_n} threat files, "
          f"{'all classified correctly' if bad == 0 else f'{bad} MISCLASSIFIED'}\n")


if __name__ == "__main__":
    main()
