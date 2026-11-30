-- MANUAL (WHOLESALE) ORDERS ON TOP OF THE WEBSITE PLAN
--
-- James, 30 Nov: wholesale clients (a hospitality group feeding its staff, ordering per
-- venue) order by email. Nothing put those meals into the plan, so every number derived
-- from sim_pack_dish_import -- kitchen requirements, prep, purchasing, the pack list --
-- was short by exactly the wholesale volume.
--
-- Rules agreed with James and the production manager:
--   * Website orders are never touched. Wholesale is ADDED to them.
--   * The meal is the same meal, so kitchen and packing work to the TOTAL.
--   * Website meals are sleeved; wholesale meals go out unsleeved in trays/boxes. So every
--     dish must carry how many of its total are wholesale (unsleeved).
--   * Orders arrive after the Sunday 10:00 lock, so adding one must work on a locked day.
--     That is a deliberate, recorded exception: sim_pack_wholesale_orders is the audit
--     trail (who, when, which client/venue), and nothing else may write to a locked day.
--
-- Model: sim_pack_dish_import.qty and sim_pack_runs.planned_qty stay the TOTAL to make.
-- wholesale_qty (new, default 0) is the part of that total that is wholesale. Website
-- quantity is always qty - wholesale_qty. Every existing reader of qty/planned_qty picks
-- up wholesale volume without being changed.

alter table public.sim_pack_dish_import add column if not exists wholesale_qty integer not null default 0;
alter table public.sim_pack_runs        add column if not exists wholesale_qty integer not null default 0;

comment on column public.sim_pack_dish_import.wholesale_qty is
  'Part of qty that is wholesale (unsleeved). qty is the total to make; website = qty - wholesale_qty. Maintained only by sim_pack_wholesale_apply*().';
comment on column public.sim_pack_runs.wholesale_qty is
  'Part of planned_qty that is wholesale (unsleeved, trays/boxes). Sleeved = planned_qty - wholesale_qty.';

create table if not exists public.sim_pack_wholesale_orders (
  id              uuid primary key default gen_random_uuid(),
  order_id        uuid not null,
  plan_date       date not null,
  client          text not null,
  venue           text,
  reference       text,
  sku             text not null,
  dish_name       text not null,
  qty             integer not null check (qty > 0),
  note            text,
  created_by      uuid,
  created_by_name text,
  created_at      timestamptz not null default now(),
  cancelled_at    timestamptz,
  cancelled_by    uuid,
  cancelled_by_name text
);
comment on table public.sim_pack_wholesale_orders is
  'Manually entered wholesale order lines, added on top of the website plan for plan_date (the pack-list date). One row per dish; order_id groups one emailed order. Never deleted: cancelling stamps cancelled_at. Written only through sim_pack_wholesale_add / sim_pack_wholesale_cancel.';
create index if not exists sim_pack_wholesale_orders_date_idx
  on public.sim_pack_wholesale_orders (plan_date) where cancelled_at is null;

alter table public.sim_pack_wholesale_orders enable row level security;
drop policy if exists sim_pack_wholesale_orders_sel on public.sim_pack_wholesale_orders;
create policy sim_pack_wholesale_orders_sel on public.sim_pack_wholesale_orders
  for select to authenticated using (true);
revoke all on public.sim_pack_wholesale_orders from anon;
revoke insert, update, delete, truncate on public.sim_pack_wholesale_orders from authenticated;

do $$ begin
  alter publication supabase_realtime add table public.sim_pack_wholesale_orders;
exception when duplicate_object then null; end $$;

-- The lock guards step aside ONLY while a wholesale apply is running in this transaction.
create or replace function public.sim_guard_locked_import()
returns trigger language plpgsql security definer set search_path to 'public'
as $function$
begin
  if coalesce(current_setting('sim.wholesale_apply', true), '') = '1' then
    return coalesce(new, old);
  end if;
  perform sim_assert_day_unlocked(coalesce(new.import_date, old.import_date), 'plan');
  return coalesce(new, old);
end;
$function$;

create or replace function public.sim_guard_locked_runs()
returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare v_date date; v_shift uuid;
begin
  if coalesce(current_setting('sim.wholesale_apply', true), '') = '1' then
    return coalesce(new, old);
  end if;
  v_shift := coalesce(new.shift_id, old.shift_id);
  select shift_date into v_date from sim_pack_shifts where id = v_shift;
  if v_date is null then return coalesce(new, old); end if;

  if tg_op = 'UPDATE' then
    if new.planned_qty is distinct from old.planned_qty
       or new.sku is distinct from old.sku
       or new.dish_name is distinct from old.dish_name then
      perform sim_assert_day_unlocked(v_date, 'planned quantity');
    end if;
    return new;
  end if;

  perform sim_assert_day_unlocked(v_date, 'dish list');
  return coalesce(new, old);
end;
$function$;

-- Make the plan rows for p_target carry the active wholesale orders of p_source.
-- Idempotent: website quantity is always recovered as qty - wholesale_qty first.
create or replace function public.sim_pack_wholesale_apply_import(p_target date, p_source date)
returns void language plpgsql security definer set search_path to 'public'
as $function$
declare v_prev text := coalesce(current_setting('sim.wholesale_apply', true), '');
begin
  perform set_config('sim.wholesale_apply', '1', true);

  update sim_pack_dish_import i
  set qty = greatest(coalesce(i.qty, 0) - i.wholesale_qty, 0) + x.w,
      wholesale_qty = x.w
  from (
    select i2.sku, coalesce(w.q, 0) as w
    from sim_pack_dish_import i2
    left join (select sku, sum(qty)::integer as q
               from sim_pack_wholesale_orders
               where plan_date = p_source and cancelled_at is null
               group by sku) w on w.sku = i2.sku
    where i2.import_date = p_target
  ) x
  where i.import_date = p_target and i.sku = x.sku and i.wholesale_qty is distinct from x.w;

  -- A dish only wholesale ordered: give it a plan row. imported_at copies the plan's own
  -- stamp so the "Plan locked Sun 10:00" label does not move.
  insert into sim_pack_dish_import (import_date, sku, dish_name, qty, wholesale_qty, sort_order, imported_at)
  select p_target, w.sku, w.dish_name, w.q, w.q,
         base.m + (row_number() over (order by w.dish_name))::integer,
         coalesce(base.t, now())
  from (select sku, max(dish_name) as dish_name, sum(qty)::integer as q
        from sim_pack_wholesale_orders
        where plan_date = p_source and cancelled_at is null
        group by sku) w
  cross join (select coalesce(max(sort_order), -1) as m, max(imported_at) as t
              from sim_pack_dish_import where import_date = p_target) base
  where not exists (select 1 from sim_pack_dish_import i
                    where i.import_date = p_target and i.sku = w.sku);

  -- A wholesale-only row whose order was cancelled leaves the plan again.
  delete from sim_pack_dish_import i
  where i.import_date = p_target and coalesce(i.qty, 0) = 0 and i.wholesale_qty = 0
    and exists (select 1 from sim_pack_wholesale_orders o
                where o.plan_date = p_source and o.sku = i.sku);

  perform set_config('sim.wholesale_apply', v_prev, true);
end;
$function$;

-- The daily Google-Sheet job stages a copy of the week's plan under the production day's
-- own date (Sun-Tue before the pack date); kitchen "Production needs" opens on that copy.
-- Keep those copies carrying the wholesale volume too. A date with its own pack runs or
-- its own wholesale orders is a real plan, not a copy, and is left alone.
create or replace function public.sim_pack_wholesale_apply_copies(p_date date)
returns integer language plpgsql security definer set search_path to 'public'
as $function$
declare d date; n integer := 0;
begin
  -- Only a date that has (or had) wholesale orders owns copies to maintain.
  if not exists (select 1 from sim_pack_wholesale_orders where plan_date = p_date) then
    return 0;
  end if;
  for d in
    select distinct i.import_date
    from sim_pack_dish_import i
    where i.import_date between p_date - 3 and p_date - 1
      and not exists (select 1 from sim_pack_wholesale_orders o where o.plan_date = i.import_date)
      and not exists (select 1 from sim_pack_shifts s join sim_pack_runs r on r.shift_id = s.id
                      where s.shift_date = i.import_date)
  loop
    perform sim_pack_wholesale_apply_import(d, p_date);
    n := n + 1;
  end loop;
  return n;
end;
$function$;

-- Bring plan rows AND the pack list for p_date in line with the active wholesale orders.
create or replace function public.sim_pack_wholesale_apply(p_date date)
returns void language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_prev text := coalesce(current_setting('sim.wholesale_apply', true), '');
  v_shift uuid; rec record; v_run record; v_delta integer; v_take integer; v_max integer;
begin
  perform set_config('sim.wholesale_apply', '1', true);
  perform sim_pack_wholesale_apply_import(p_date, p_date);
  perform sim_pack_wholesale_apply_copies(p_date);
  perform set_config('sim.wholesale_apply', '1', true);

  select id into v_shift from sim_pack_shifts where shift_date = p_date order by created_at limit 1;
  -- No pack list loaded yet: it will pick wholesale_qty up from the plan rows when it is.
  if v_shift is not null and exists (select 1 from sim_pack_runs where shift_id = v_shift) then
    for rec in
      select coalesce(w.sku, r.sku) as sku, w.dish_name,
             coalesce(w.q, 0) as target, coalesce(r.cur, 0) as cur
      from (select sku, max(dish_name) as dish_name, sum(qty)::integer as q
            from sim_pack_wholesale_orders
            where plan_date = p_date and cancelled_at is null group by sku) w
      full outer join (select sku, sum(wholesale_qty)::integer as cur
                       from sim_pack_runs where shift_id = v_shift group by sku) r on r.sku = w.sku
      where coalesce(w.q, 0) <> coalesce(r.cur, 0)
    loop
      v_delta := rec.target - rec.cur;
      if v_delta > 0 then
        -- Same meal, same run: add to the dish if it has not been started.
        update sim_pack_runs
        set planned_qty = coalesce(planned_qty, 0) + v_delta, wholesale_qty = wholesale_qty + v_delta
        where id = (select id from sim_pack_runs
                    where shift_id = v_shift and sku = rec.sku and status = 'pending'
                    order by sort_order limit 1);
        if not found then
          -- Not on the list, or already started/packed: a new line at the end.
          select coalesce(max(sort_order), -1) + 1 into v_max from sim_pack_runs where shift_id = v_shift;
          insert into sim_pack_runs (shift_id, dish_name, sku, planned_qty, wholesale_qty, sort_order, planned_seq, status)
          values (v_shift,
                  coalesce((select dish_name from sim_pack_dish_import where import_date = p_date and sku = rec.sku), rec.dish_name),
                  rec.sku, v_delta, v_delta, v_max, v_max, 'pending');
        end if;
      else
        v_delta := -v_delta;
        for v_run in
          select id, planned_qty, wholesale_qty from sim_pack_runs
          where shift_id = v_shift and sku = rec.sku and status = 'pending' and wholesale_qty > 0
          order by sort_order desc
        loop
          exit when v_delta = 0;
          v_take := least(v_delta, v_run.wholesale_qty);
          if coalesce(v_run.planned_qty, 0) - v_take <= 0 then
            delete from sim_pack_runs where id = v_run.id;
          else
            update sim_pack_runs
            set planned_qty = planned_qty - v_take, wholesale_qty = wholesale_qty - v_take
            where id = v_run.id;
          end if;
          v_delta := v_delta - v_take;
        end loop;
        if v_delta > 0 then
          raise exception 'SKU % has already been started or packed with its wholesale meals, so they cannot be taken off the plan now.', rec.sku
            using errcode = 'check_violation';
        end if;
      end if;
    end loop;
  end if;

  perform set_config('sim.wholesale_apply', v_prev, true);
end;
$function$;

-- What can be ordered: the live website menu, plus anything already on this day's plan.
create or replace function public.sim_pack_wholesale_menu(p_date date)
returns jsonb language sql stable security definer set search_path to 'public'
as $function$
  with menu as (
    select m.planner_sku as sku, max(m.planner_name) as dish_name
    from d2c_product_map m join d2c_products p on p.id = m.v2_product_id
    where p.is_active group by m.planner_sku
  ),
  plan as (
    select sku, dish_name, coalesce(qty, 0) - wholesale_qty as website_qty, wholesale_qty
    from sim_pack_dish_import where import_date = p_date
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'sku', x.sku, 'dish_name', x.dish_name, 'on_menu', x.on_menu,
      'website_qty', x.website_qty, 'wholesale_qty', x.wholesale_qty)
      order by x.dish_name), '[]'::jsonb)
  from (
    select coalesce(menu.sku, plan.sku) as sku,
           coalesce(plan.dish_name, menu.dish_name) as dish_name,
           menu.sku is not null as on_menu,
           coalesce(plan.website_qty, 0) as website_qty,
           coalesce(plan.wholesale_qty, 0) as wholesale_qty
    from menu full outer join plan on plan.sku = menu.sku
  ) x;
$function$;

create or replace function public.sim_pack_wholesale_add(
  p_date date, p_client text, p_venue text, p_reference text, p_lines jsonb, p_note text default null)
returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v_order uuid := gen_random_uuid(); v_bad text; v_n integer; v_meals integer; v_who text;
begin
  if coalesce(sim_current_role(), '') not in ('manager', 'admin') then
    raise exception 'Only a manager or admin can add wholesale orders';
  end if;
  if p_date is null or p_date < current_date then
    raise exception 'Pick today or a future pack date for a wholesale order';
  end if;
  if btrim(coalesce(p_client, '')) = '' then
    raise exception 'A client name is required';
  end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'Enter a quantity against at least one dish';
  end if;
  if exists (select 1 from jsonb_array_elements(p_lines) e
             where coalesce(e->>'sku', '') = ''
                or coalesce(e->>'qty', '') !~ '^[0-9]{1,5}$'
                or (e->>'qty')::integer <= 0) then
    raise exception 'Every line needs a dish and a whole-number quantity above zero';
  end if;

  select string_agg(l.sku, ', ') into v_bad
  from (select distinct e->>'sku' as sku from jsonb_array_elements(p_lines) e) l
  where not exists (select 1 from d2c_product_map m join d2c_products p on p.id = m.v2_product_id
                    where p.is_active and m.planner_sku = l.sku)
    and not exists (select 1 from sim_pack_dish_import i where i.import_date = p_date and i.sku = l.sku);
  if v_bad is not null then
    raise exception 'Not on the live menu or this day''s plan: SKU %', v_bad;
  end if;

  select full_name into v_who from sim_profiles where id = auth.uid();

  insert into sim_pack_wholesale_orders
    (order_id, plan_date, client, venue, reference, sku, dish_name, qty, note, created_by, created_by_name)
  select v_order, p_date, btrim(p_client), nullif(btrim(coalesce(p_venue, '')), ''),
         nullif(btrim(coalesce(p_reference, '')), ''), l.sku,
         coalesce((select i.dish_name from sim_pack_dish_import i where i.import_date = p_date and i.sku = l.sku),
                  (select max(m.planner_name) from d2c_product_map m where m.planner_sku = l.sku),
                  'SKU ' || l.sku),
         l.qty, nullif(btrim(coalesce(p_note, '')), ''), auth.uid(), v_who
  from (select e->>'sku' as sku, sum((e->>'qty')::integer)::integer as qty
        from jsonb_array_elements(p_lines) e group by 1) l;
  get diagnostics v_n = row_count;

  perform sim_pack_wholesale_apply(p_date);

  select coalesce(sum(qty), 0) into v_meals from sim_pack_wholesale_orders where order_id = v_order;
  return jsonb_build_object('order_id', v_order, 'date', p_date, 'lines', v_n, 'meals', v_meals);
end;
$function$;

create or replace function public.sim_pack_wholesale_cancel(p_order_id uuid, p_line_id uuid default null)
returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v_date date; v_n integer; v_who text;
begin
  if coalesce(sim_current_role(), '') not in ('manager', 'admin') then
    raise exception 'Only a manager or admin can remove wholesale orders';
  end if;
  select full_name into v_who from sim_profiles where id = auth.uid();

  select max(plan_date) into v_date from sim_pack_wholesale_orders
  where order_id = p_order_id and (p_line_id is null or id = p_line_id) and cancelled_at is null;
  if v_date is null then
    raise exception 'That wholesale order was not found, or is already removed';
  end if;

  update sim_pack_wholesale_orders
  set cancelled_at = now(), cancelled_by = auth.uid(), cancelled_by_name = v_who
  where order_id = p_order_id and (p_line_id is null or id = p_line_id) and cancelled_at is null;
  get diagnostics v_n = row_count;

  perform sim_pack_wholesale_apply(v_date);
  return jsonb_build_object('date', v_date, 'lines_removed', v_n);
end;
$function$;

-- Scheduled: re-carry wholesale volume onto the production-day copies after the morning
-- sheet import has replaced them.
create or replace function public.sim_pack_wholesale_reapply_copies()
returns integer language plpgsql security definer set search_path to 'public'
as $function$
declare d date; n integer := 0;
begin
  for d in
    select distinct plan_date from sim_pack_wholesale_orders
    where cancelled_at is null and plan_date between current_date and current_date + 6
  loop
    n := n + sim_pack_wholesale_apply_copies(d);
  end loop;
  return n;
end;
$function$;

revoke all on function public.sim_pack_wholesale_apply_import(date, date) from public, anon, authenticated;
revoke all on function public.sim_pack_wholesale_apply_copies(date)       from public, anon, authenticated;
revoke all on function public.sim_pack_wholesale_apply(date)              from public, anon, authenticated;
revoke all on function public.sim_pack_wholesale_reapply_copies()         from public, anon, authenticated;
revoke all on function public.sim_pack_wholesale_menu(date)               from public, anon;
revoke all on function public.sim_pack_wholesale_add(date, text, text, text, jsonb, text) from public, anon;
revoke all on function public.sim_pack_wholesale_cancel(uuid, uuid)       from public, anon;
grant execute on function public.sim_pack_wholesale_menu(date)            to authenticated;
grant execute on function public.sim_pack_wholesale_add(date, text, text, text, jsonb, text) to authenticated;
grant execute on function public.sim_pack_wholesale_cancel(uuid, uuid)    to authenticated;

-- Existing functions: patched in place from their live definitions (each patch asserts
-- that the text it expects is there, so a drifted definition fails loudly, not silently).
do $patch$
declare
  v_def text;
  procedure_missing constant text := 'expected text not found while patching ';
begin
  -- 1. Nightly website sync: rebuild from the website, then put wholesale back on top.
  v_def := pg_get_functiondef('public.sim_sync_pack_dishes_from_chefly(integer)'::regprocedure);
  if position('sim_pack_wholesale_apply_import' in v_def) = 0 then
    if position(E'    dates_synced := dates_synced + 1;\n' in v_def) = 0
       or position('select spi.dish_name, spi.sku, spi.qty,' in v_def) = 0
       or position('insert into sim_pack_runs (shift_id, dish_name, sku, planned_qty, sort_order, planned_seq, status)' in v_def) = 0
       or position('select v_shift_id, missing.dish_name, missing.sku, missing.qty,' in v_def) = 0
       or position(E'set planned_qty = spi.qty\n' in v_def) = 0
       or position('and r.status = ''pending'' and r.planned_qty is distinct from spi.qty;' in v_def) = 0 then
      raise exception '%sim_sync_pack_dishes_from_chefly', procedure_missing;
    end if;
    v_def := replace(v_def, E'    dates_synced := dates_synced + 1;\n',
      E'    dates_synced := dates_synced + 1;\n\n    -- Wholesale (manual) orders sit on top of the website numbers.\n    perform sim_pack_wholesale_apply_import(d, d);\n');
    v_def := replace(v_def, 'select spi.dish_name, spi.sku, spi.qty,', 'select spi.dish_name, spi.sku, spi.qty, spi.wholesale_qty,');
    v_def := replace(v_def, 'insert into sim_pack_runs (shift_id, dish_name, sku, planned_qty, sort_order, planned_seq, status)',
      'insert into sim_pack_runs (shift_id, dish_name, sku, planned_qty, wholesale_qty, sort_order, planned_seq, status)');
    v_def := replace(v_def, 'select v_shift_id, missing.dish_name, missing.sku, missing.qty,',
      'select v_shift_id, missing.dish_name, missing.sku, missing.qty, missing.wholesale_qty,');
    v_def := replace(v_def, E'set planned_qty = spi.qty\n', E'set planned_qty = spi.qty, wholesale_qty = spi.wholesale_qty\n');
    v_def := replace(v_def, 'and r.status = ''pending'' and r.planned_qty is distinct from spi.qty;',
      'and r.status = ''pending'' and (r.planned_qty is distinct from spi.qty or r.wholesale_qty is distinct from spi.wholesale_qty);');
    execute v_def;
  end if;

  -- 2. Manual sheet staging replaces a date's rows: put wholesale back afterwards.
  v_def := pg_get_functiondef('public.sim_import_pack_dishes(date, jsonb)'::regprocedure);
  if position('sim_pack_wholesale_apply' in v_def) = 0 then
    if position(E'  get diagnostics n = row_count;\n' in v_def) = 0 then
      raise exception '%sim_import_pack_dishes', procedure_missing;
    end if;
    v_def := replace(v_def, E'  get diagnostics n = row_count;\n',
      E'  get diagnostics n = row_count;\n  perform sim_pack_wholesale_apply(p_date);\n');
    execute v_def;
  end if;

  -- 3. "Does the plan match the website?" must compare the WEBSITE part of the plan.
  v_def := pg_get_functiondef('public.sim_pack_reconcile(date)'::regprocedure);
  if position('wholesale_qty' in v_def) = 0 then
    if position('select coalesce(sum(planned_qty),0)::integer as plan_total' in v_def) = 0
       or position(E'select r.sku, r.dish_name, r.planned_qty, r.qty_packed, r.status\n    from sim_pack_runs r\n    where r.shift_id = v_shift_id' in v_def) = 0 then
      raise exception '%sim_pack_reconcile', procedure_missing;
    end if;
    v_def := replace(v_def, 'select coalesce(sum(planned_qty),0)::integer as plan_total',
      'select coalesce(sum(planned_qty - wholesale_qty),0)::integer as plan_total');
    v_def := replace(v_def, E'select r.sku, r.dish_name, r.planned_qty, r.qty_packed, r.status\n    from sim_pack_runs r\n    where r.shift_id = v_shift_id',
      E'select r.sku, r.dish_name, (r.planned_qty - r.wholesale_qty) as planned_qty, r.qty_packed, r.status\n    from sim_pack_runs r\n    where r.shift_id = v_shift_id\n      and not (r.wholesale_qty > 0 and coalesce(r.planned_qty, 0) <= r.wholesale_qty)');
    execute v_def;
  end if;

  -- 4. Drift since the lock is a website question too.
  v_def := pg_get_functiondef('public.sim_pack_lock_drift(date)'::regprocedure);
  if position('wholesale_qty' in v_def) = 0 then
    if position(E'select sku, dish_name, qty from sim_pack_dish_import where import_date = p_date\n' in v_def) = 0 then
      raise exception '%sim_pack_lock_drift', procedure_missing;
    end if;
    v_def := replace(v_def, E'select sku, dish_name, qty from sim_pack_dish_import where import_date = p_date\n',
      E'select sku, dish_name, coalesce(qty, 0) - wholesale_qty as qty from sim_pack_dish_import\n    where import_date = p_date and coalesce(qty, 0) - wholesale_qty > 0\n');
    execute v_def;
  end if;

  -- 5. Pack-line wall screen: tell the line how many of the dish are unsleeved.
  v_def := pg_get_functiondef('public.sim_public_packing(text)'::regprocedure);
  if position('wholesale_qty' in v_def) = 0 then
    if position('''planned_qty'',planned_qty,''line_count'',line_count,''start_time'',start_time,''notes'',notes)' in v_def) = 0
       or position('select jsonb_build_object(''dish_name'',dish_name,''sku'',sku,''planned_qty'',planned_qty)' in v_def) = 0 then
      raise exception '%sim_public_packing', procedure_missing;
    end if;
    v_def := replace(v_def, '''planned_qty'',planned_qty,''line_count'',line_count,''start_time'',start_time,''notes'',notes)',
      '''planned_qty'',planned_qty,''wholesale_qty'',wholesale_qty,''line_count'',line_count,''start_time'',start_time,''notes'',notes)');
    v_def := replace(v_def, 'select jsonb_build_object(''dish_name'',dish_name,''sku'',sku,''planned_qty'',planned_qty)',
      'select jsonb_build_object(''dish_name'',dish_name,''sku'',sku,''planned_qty'',planned_qty,''wholesale_qty'',wholesale_qty)');
    execute v_def;
  end if;
end
$patch$;

-- Every 15 minutes (the sheet import lands ~06:36 UK; a manual re-stage can happen any time).
do $$ begin
  perform cron.unschedule('sim-pack-wholesale-reapply-copies');
exception when others then null; end $$;
select cron.schedule('sim-pack-wholesale-reapply-copies', '*/15 * * * *',
                     $$select public.sim_pack_wholesale_reapply_copies();$$);
