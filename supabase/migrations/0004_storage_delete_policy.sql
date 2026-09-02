-- Lets a signed-in operator delete block ciphertext from the `blocks`
-- bucket.
--
-- 0001_init.sql granted select/insert/update but not delete, which meant the
-- console's "Delete" action on a quarantined file removed the index row while
-- the encrypted object stayed behind forever - and once the row was gone,
-- `cleanup-orphaned-blocks` could no longer find the object either, since
-- that sweep scans backup_blocks for ref_count <= 0. The blob leaked
-- silently.
--
-- DashboardProvider.purgeBlock now deletes the object first and the row
-- second, so the invariant holds: no storage object outlives its index row.

drop policy if exists "authenticated delete blocks" on storage.objects;
create policy "authenticated delete blocks" on storage.objects
  for delete to authenticated using (bucket_id = 'blocks');
