-- «خدمات السهله»: a second, fully separate shop in the same project.
-- Own tables (sahla_*), own membership, own storage bucket and backups. Al-Hosseini's tables and
-- policies are untouched; a Sahla user is not in public.members, so is_member() is false for them,
-- and an Al-Hosseini user is not in sahla_members, so sahla_is_member() is false for them.

create table if not exists public.sahla_members(
  uid uuid primary key references auth.users(id) on delete cascade,
  email text, name text default '', role text default 'user', active boolean default false,
  created_at timestamptz default now()
);
create table if not exists public.sahla_docs(
  col text not null, id text not null, data jsonb default '{}'::jsonb,
  updated_at timestamptz default now(), updated_by uuid default auth.uid(),
  primary key (col, id)
);
create index if not exists sahla_docs_updated on public.sahla_docs(updated_at);
create table if not exists public.sahla_backups(
  id bigserial primary key, created_at timestamptz default now(), kind text default 'manual',
  created_by uuid, n_docs int, size int, data jsonb
);
alter table public.sahla_members enable row level security;
alter table public.sahla_docs enable row level security;
alter table public.sahla_backups enable row level security;

create or replace function public.sahla_is_member() returns boolean language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.sahla_members where uid = auth.uid() and active)
$$;
create or replace function public.sahla_is_admin() returns boolean language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.sahla_members where uid = auth.uid() and active and role = 'admin')
$$;

drop trigger if exists sahla_docs_touch on public.sahla_docs;
create trigger sahla_docs_touch before insert or update on public.sahla_docs for each row execute function public.touch_docs();

-- same rules as Al-Hosseini's docs table
drop policy if exists sahla_docs_read on public.sahla_docs;
drop policy if exists sahla_docs_insert on public.sahla_docs;
drop policy if exists sahla_docs_update on public.sahla_docs;
drop policy if exists sahla_docs_delete on public.sahla_docs;
create policy sahla_docs_read on public.sahla_docs for select to authenticated using (public.sahla_is_member());
create policy sahla_docs_insert on public.sahla_docs for insert to authenticated with check (public.sahla_is_member() and (col <> all (array['perms','admin']) or public.sahla_is_admin()) and (col <> 'users' or id = auth.uid()::text or public.sahla_is_admin()));
create policy sahla_docs_update on public.sahla_docs for update to authenticated
  using (public.sahla_is_member() and (col <> all (array['perms','admin']) or public.sahla_is_admin()) and (col <> 'users' or id = auth.uid()::text or public.sahla_is_admin()))
  with check (public.sahla_is_member() and (col <> all (array['perms','admin']) or public.sahla_is_admin()) and (col <> 'users' or id = auth.uid()::text or public.sahla_is_admin()));
create policy sahla_docs_delete on public.sahla_docs for delete to authenticated using (public.sahla_is_member() and (col <> all (array['perms','admin']) or public.sahla_is_admin()) and (col <> 'users' or id = auth.uid()::text or public.sahla_is_admin()));

drop policy if exists sahla_members_read on public.sahla_members;
drop policy if exists sahla_members_admin_update on public.sahla_members;
drop policy if exists sahla_members_admin_delete on public.sahla_members;
drop policy if exists sahla_members_self_name on public.sahla_members;
create policy sahla_members_read on public.sahla_members for select to authenticated using (uid = auth.uid() or public.sahla_is_member());
create policy sahla_members_admin_update on public.sahla_members for update to authenticated using (public.sahla_is_admin()) with check (public.sahla_is_admin());
create policy sahla_members_admin_delete on public.sahla_members for delete to authenticated using (public.sahla_is_admin() and uid <> auth.uid());
create policy sahla_members_self_name on public.sahla_members for update to authenticated using (uid = auth.uid())
  with check (uid = auth.uid() and role = (select m.role from public.sahla_members m where m.uid = auth.uid()) and active = (select m.active from public.sahla_members m where m.uid = auth.uid()));

drop policy if exists sahla_backups_admin_read on public.sahla_backups;
create policy sahla_backups_admin_read on public.sahla_backups for select to authenticated using (public.sahla_is_admin());

-- edit locks (shared locks table, names prefixed so the shops never collide)
create or replace function public.sahla_acquire_lock(p_name text, p_holder text, p_ttl_ms integer) returns boolean language plpgsql security definer set search_path = public as $$
declare ok boolean := false;
begin
  if not public.sahla_is_member() then return false; end if;
  insert into public.locks(name, holder, expires_at) values ('sahla:'||p_name, p_holder, now() + make_interval(secs => greatest(p_ttl_ms,1000)/1000.0))
  on conflict (name) do update set holder = excluded.holder, expires_at = excluded.expires_at
    where public.locks.expires_at < now() or public.locks.holder = excluded.holder
  returning true into ok;
  return coalesce(ok,false);
end $$;
create or replace function public.sahla_release_lock(p_name text, p_holder text) returns void language sql security definer set search_path = public as $$
  delete from public.locks where name = 'sahla:'||p_name and holder = p_holder and public.sahla_is_member();
$$;

-- backups (same file format as Al-Hosseini, so the app's backup screens work unchanged)
create or replace function public.sahla_make_backup(p_kind text default 'manual') returns bigint language plpgsql security definer set search_path = public as $$
declare v jsonb; nid bigint; n int;
begin
  if auth.uid() is not null and not public.sahla_is_admin() then raise exception 'only admins can create backups'; end if;
  select count(*) into n from public.sahla_docs;
  v := jsonb_build_object('format','alhosseini-backup-v1','shop','sahla',
    'exportedAt', to_char(now() at time zone 'utc','YYYY-MM-DD"T"HH24:MI:SS"Z"'), 'kind', coalesce(p_kind,'manual'),
    'docs', coalesce((select jsonb_agg(jsonb_build_object('col',col,'id',id,'data',data,'updated_at',updated_at) order by col,id) from public.sahla_docs),'[]'::jsonb),
    'members', coalesce((select jsonb_agg(jsonb_build_object('uid',uid,'email',email,'name',name,'role',role,'active',active)) from public.sahla_members),'[]'::jsonb));
  insert into public.sahla_backups(kind,created_by,n_docs,size,data) values(coalesce(p_kind,'manual'),auth.uid(),n,octet_length(v::text),v) returning id into nid;
  delete from public.sahla_backups where kind='auto' and id not in (select id from public.sahla_backups where kind='auto' order by created_at desc limit 30);
  delete from public.sahla_backups where kind<>'auto' and id not in (select id from public.sahla_backups where kind<>'auto' order by created_at desc limit 20);
  return nid;
end $$;
create or replace function public.sahla_restore_backup(p jsonb, p_mode text default 'merge') returns jsonb language plpgsql security definer set search_path = public as $$
declare pre bigint; up int; del int := 0;
begin
  if not public.sahla_is_admin() then raise exception 'only admins can restore'; end if;
  if p->>'format' is distinct from 'alhosseini-backup-v1' or jsonb_typeof(p->'docs')<>'array' then raise exception 'invalid backup file'; end if;
  pre := public.sahla_make_backup('pre-restore');
  insert into public.sahla_docs(col,id,data)
    select e->>'col', e->>'id', e->'data' from jsonb_array_elements(p->'docs') e
    where e->>'col' is not null and e->>'id' is not null and e->>'col'<>'users'
  on conflict (col,id) do update set data=excluded.data;
  get diagnostics up = row_count;
  if p_mode='replace' then
    delete from public.sahla_docs d where d.col<>'users' and not exists (select 1 from jsonb_array_elements(p->'docs') e where e->>'col'=d.col and e->>'id'=d.id);
    get diagnostics del = row_count;
  end if;
  return jsonb_build_object('upserted',up,'deleted',del,'preRestoreBackup',pre);
end $$;
revoke all on function public.sahla_make_backup(text), public.sahla_restore_backup(jsonb,text) from public, anon;
grant execute on function public.sahla_make_backup(text), public.sahla_restore_backup(jsonb,text) to authenticated;
revoke all on function public.sahla_acquire_lock(text,text,integer), public.sahla_release_lock(text,text) from public, anon;
grant execute on function public.sahla_acquire_lock(text,text,integer), public.sahla_release_lock(text,text) to authenticated;

-- live updates
do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='sahla_docs') then
    alter publication supabase_realtime add table public.sahla_docs;
  end if;
end $$;

-- attachments / logo: own private bucket
insert into storage.buckets(id, name, public) values ('sahla-files','sahla-files',false) on conflict (id) do nothing;
drop policy if exists sahla_files_read on storage.objects;
drop policy if exists sahla_files_insert on storage.objects;
drop policy if exists sahla_files_delete on storage.objects;
create policy sahla_files_read on storage.objects for select to authenticated using (bucket_id = 'sahla-files' and public.sahla_is_member());
create policy sahla_files_insert on storage.objects for insert to authenticated with check (bucket_id = 'sahla-files' and public.sahla_is_member());
create policy sahla_files_delete on storage.objects for delete to authenticated using (bucket_id = 'sahla-files' and public.sahla_is_member());

-- logins created for Sahla must not appear (even inactive) in Al-Hosseini's member list
create or replace function public.handle_new_user() returns trigger language plpgsql security definer set search_path = public as $$
declare owner boolean := lower(new.email) = 'smr.co.ir@gmail.com';
begin
  if coalesce(new.raw_user_meta_data->>'tenant','') = 'sahla' then return new; end if;
  insert into public.members(uid,email,name,role,active)
  values (new.id, new.email, coalesce(new.raw_user_meta_data->>'name',''), case when owner then 'admin' else 'user' end, owner)
  on conflict (uid) do nothing;
  return new;
end $$;

-- nightly backup 00:45 Baghdad
select cron.schedule('sahla-daily-backup', '45 21 * * *', $$select public.sahla_make_backup('auto')$$);
