-- Wholesale orders may only be added to a date that has a pack list. An order was added to
-- a production-day copy (Mon 30 Nov) instead of the pack-list date (Wed 2 Dec), which also
-- stopped that copy mirroring the real plan. Two fixes:
--   1. sim_pack_wholesale_add refuses a date with no pack list.
--   2. A production-day copy is only "its own plan" while it has ACTIVE orders, so removing
--      a misplaced order lets the copy mirror the pack-list date again.
do $patch$
declare v_def text;
begin
  v_def := pg_get_functiondef('public.sim_pack_wholesale_add(date, text, text, text, jsonb, text)'::regprocedure);
  if position('has no pack list' in v_def) = 0 then
    if position(E'  if btrim(coalesce(p_client, '''')) = '''' then\n' in v_def) = 0 then
      raise exception 'expected text not found while patching sim_pack_wholesale_add';
    end if;
    v_def := replace(v_def, E'  if btrim(coalesce(p_client, '''')) = '''' then\n',
      E'  if not exists (select 1 from sim_pack_shifts s join sim_pack_runs r on r.shift_id = s.id where s.shift_date = p_date) then\n    raise exception ''% has no pack list. Wholesale orders go on the pack-list date - open that day with View / prep day, then add the order there.'', to_char(p_date, ''Dy DD Mon'');\n  end if;\n  if btrim(coalesce(p_client, '''')) = '''' then\n');
    execute v_def;
  end if;

  v_def := pg_get_functiondef('public.sim_pack_wholesale_apply_copies(date)'::regprocedure);
  if position('o.cancelled_at is null' in v_def) = 0 then
    if position('where o.plan_date = i.import_date)' in v_def) = 0 then
      raise exception 'expected text not found while patching sim_pack_wholesale_apply_copies';
    end if;
    v_def := replace(v_def, 'where o.plan_date = i.import_date)', 'where o.plan_date = i.import_date and o.cancelled_at is null)');
    execute v_def;
  end if;
end
$patch$;
