-- Contador global del drop y solicitudes de aviso por correo.
-- Ejecutar después de supabase-unification.sql y supabase-web-orders.sql.

create table if not exists public.web_drop_settings (
  id text primary key check (id = 'main'),
  drop_id uuid not null default gen_random_uuid() unique,
  drop_name text not null default 'HYPEFRIENDS DROP 002'
    check (length(btrim(drop_name)) between 1 and 100),
  drop_available_at timestamptz,
  drop_image_url text,
  updated_at timestamptz not null default now()
);

alter table public.web_drop_settings
  add column if not exists drop_image_url text;

insert into public.web_drop_settings (id)
values ('main')
on conflict (id) do nothing;

create table if not exists public.web_drop_reminders (
  id uuid primary key default gen_random_uuid(),
  drop_id uuid not null,
  drop_name text not null,
  drop_available_at timestamptz not null,
  email text not null check (email = lower(btrim(email)) and length(email) <= 320),
  status text not null default 'pending'
    check (status in ('pending','processing','sent','failed','cancelled')),
  attempt_count integer not null default 0 check (attempt_count >= 0),
  next_attempt_at timestamptz not null default now(),
  sent_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (drop_id, email)
);

create index if not exists web_drop_reminders_due_idx
  on public.web_drop_reminders (status, next_attempt_at, created_at);
create index if not exists web_drop_reminders_drop_idx
  on public.web_drop_reminders (drop_id, created_at desc);

alter table public.web_drop_settings enable row level security;
alter table public.web_drop_reminders enable row level security;

revoke all on public.web_drop_settings, public.web_drop_reminders from anon, authenticated;
grant select, insert, update on public.web_drop_settings to authenticated;
grant select, update, delete on public.web_drop_reminders to authenticated;
grant select, insert, update on public.web_drop_settings, public.web_drop_reminders to service_role;

drop policy if exists "authenticated users manage drop settings" on public.web_drop_settings;
create policy "authenticated users manage drop settings"
  on public.web_drop_settings for all to authenticated
  using (auth.uid() is not null)
  with check (auth.uid() is not null);

drop policy if exists "authenticated users read drop reminders" on public.web_drop_reminders;
create policy "authenticated users read drop reminders"
  on public.web_drop_reminders for select to authenticated
  using (auth.uid() is not null);

drop policy if exists "authenticated users manage drop reminders" on public.web_drop_reminders;
create policy "authenticated users manage drop reminders"
  on public.web_drop_reminders for update to authenticated
  using (auth.uid() is not null)
  with check (auth.uid() is not null);

drop policy if exists "authenticated users delete drop reminders" on public.web_drop_reminders;
create policy "authenticated users delete drop reminders"
  on public.web_drop_reminders for delete to authenticated
  using (auth.uid() is not null);

create or replace function public.cancel_old_drop_reminders()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if old.drop_id is distinct from new.drop_id then
    update public.web_drop_reminders
    set status='cancelled', updated_at=now()
    where drop_id=old.drop_id and status in ('pending','processing');
  end if;
  new.updated_at:=now();
  return new;
end; $$;

drop trigger if exists trg_cancel_old_drop_reminders on public.web_drop_settings;
create trigger trg_cancel_old_drop_reminders
before update on public.web_drop_settings
for each row execute function public.cancel_old_drop_reminders();

create or replace function public.claim_due_drop_reminders(p_limit integer default 50)
returns table (
  id uuid,
  email text,
  drop_name text,
  drop_available_at timestamptz,
  attempt_count integer
) language plpgsql security definer set search_path='' as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required';
  end if;

  return query
  with due as (
    select reminder.id
    from public.web_drop_reminders reminder
    join public.web_drop_settings settings
      on settings.id='main' and settings.drop_id=reminder.drop_id
    where settings.drop_available_at is not null
      and settings.drop_available_at<=now()
      and reminder.next_attempt_at<=now()
      and (
        reminder.status='pending'
        or (reminder.status='processing' and reminder.updated_at<now()-interval '10 minutes')
      )
    order by reminder.next_attempt_at, reminder.created_at
    limit greatest(1,least(coalesce(p_limit,50),100))
    for update of reminder skip locked
  ),
  claimed as (
    update public.web_drop_reminders reminder
    set status='processing',
        attempt_count=reminder.attempt_count+1,
        updated_at=now()
    from due
    where reminder.id=due.id
    returning reminder.id,reminder.email,reminder.drop_name,reminder.drop_available_at,reminder.attempt_count
  )
  select claimed.id,claimed.email,claimed.drop_name,claimed.drop_available_at,claimed.attempt_count
  from claimed;
end; $$;

revoke all on function public.claim_due_drop_reminders(integer) from public, anon, authenticated;
grant execute on function public.claim_due_drop_reminders(integer) to service_role;

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname='supabase_realtime'
      and schemaname='public'
      and tablename='web_drop_settings'
  ) then
    alter publication supabase_realtime add table public.web_drop_settings;
  end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname='supabase_realtime'
      and schemaname='public'
      and tablename='web_drop_reminders'
  ) then
    alter publication supabase_realtime add table public.web_drop_reminders;
  end if;
end $$;
