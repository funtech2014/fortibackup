// Deletes storage objects for blocks nothing references any more.
//
// When a snapshot is deleted its blocks' `ref_count` is decremented; a block
// that reaches zero is no longer reachable from any restore point, so its
// ciphertext is dead weight. Deduplication means one orphan can be several
// hundred MB, which is why this runs unattended rather than on request.
//
// Ported from the Firebase `cleanOrphanedBlocks` scheduled function. Invoke
// on a schedule via pg_cron (see supabase/migrations/0002_edge_triggers.sql)
// instead of Firebase's `onSchedule`.

import { createClient } from "jsr:@supabase/supabase-js@2";

const BUCKET = "blocks";
const PAGE_SIZE = 300;

interface OrphanRow {
  id: string;
  file_hash: string | null;
  storage_path: string | null;
  size_bytes: number | null;
  is_quarantined: boolean | null;
}

Deno.serve(async (_req) => {
  const supabase = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  );

  const startedAt = Date.now();
  let scanned = 0;
  let deleted = 0;
  let failed = 0;
  let reclaimedBytes = 0;

  // Cursor on `id` (not OFFSET) because quarantined rows are intentionally
  // skipped without being deleted; an OFFSET-based page would see them again
  // forever, while a cursor always moves forward regardless.
  let cursor: string | null = null;

  for (;;) {
    let query = supabase
      .from("backup_blocks")
      .select("id, file_hash, storage_path, size_bytes, is_quarantined")
      .lte("ref_count", 0)
      .order("id")
      .limit(PAGE_SIZE);

    if (cursor) query = query.gt("id", cursor);

    const { data, error } = await query;
    if (error) {
      console.error("cleanOrphanedBlocks: page query failed", error);
      break;
    }

    const rows = (data ?? []) as OrphanRow[];
    if (rows.length === 0) break;

    for (const row of rows) {
      scanned++;
      cursor = row.id;

      // A quarantined block has ref_count 0 by construction and its object
      // was never uploaded. Skipping it keeps the audit trail intact for the
      // console's quarantine view.
      if (row.is_quarantined) continue;

      const hash = row.file_hash || row.id;
      const objectPath = row.storage_path || `${hash}.bin`;
      const sizeBytes = row.size_bytes ?? 0;

      const { error: removeError } = await supabase.storage
        .from(BUCKET)
        .remove([objectPath]);

      if (removeError) {
        failed++;
        console.warn(`Could not delete ${objectPath}`, removeError);
        // Leave the index row alone; the next sweep retries it.
        continue;
      }

      deleted++;
      reclaimedBytes += sizeBytes;

      const { error: deleteRowError } = await supabase
        .from("backup_blocks")
        .delete()
        .eq("id", row.id);

      if (deleteRowError) {
        console.warn(`Deleted object but kept index row ${row.id}`, deleteRowError);
      }
    }

    if (rows.length < PAGE_SIZE) break;
  }

  const durationMs = Date.now() - startedAt;
  console.log("cleanOrphanedBlocks finished", {
    scanned,
    deleted,
    failed,
    reclaimedBytes,
    durationMs,
  });

  const { error: runError } = await supabase.from("maintenance_runs").insert({
    job: "cleanup-orphaned-blocks",
    scanned,
    deleted,
    missing_objects: 0,
    failed,
    reclaimed_bytes: reclaimedBytes,
    duration_ms: durationMs,
  });
  if (runError) console.warn("Could not record maintenance run", runError);

  return new Response(
    JSON.stringify({ scanned, deleted, failed, reclaimedBytes, durationMs }),
    { headers: { "Content-Type": "application/json" } },
  );
});
