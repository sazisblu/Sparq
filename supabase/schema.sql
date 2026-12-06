create extension if not exists pgcrypto;

create table if not exists public.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade,
  endpoint text not null unique,
  subscription jsonb not null,
  user_agent text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.push_subscriptions enable row level security;

drop policy if exists "Users can manage own push subscriptions" on public.push_subscriptions;
create policy "Users can manage own push subscriptions"
  on public.push_subscriptions for all
  to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

create table if not exists public.arena_members (
  user_id uuid references auth.users on delete cascade primary key,
  joined_at timestamptz not null default now()
);

create table if not exists public.profiles (
  id uuid references auth.users on delete cascade primary key,
  username text unique not null,
  avatar_url text,
  color_hex text not null default '#57D393',
  current_streak integer not null default 0,
  created_at timestamptz not null default now()
);

create table if not exists public.action_templates (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  icon text not null,
  points integer not null,
  category text not null check (category in ('mindful', 'physical', 'productivity', 'zombie')),
  is_archived boolean not null default false,
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now()
);

create table if not exists public.action_template_deletion_requests (
  id uuid primary key default gen_random_uuid(),
  action_template_id uuid not null references public.action_templates(id) on delete cascade,
  requested_by uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  responded_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  responded_at timestamptz
);

create unique index if not exists action_template_one_pending_deletion_idx
  on public.action_template_deletion_requests (action_template_id)
  where status = 'pending';

create table if not exists public.activity_logs (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references public.profiles(id) on delete cascade not null,
  template_id uuid references public.action_templates(id) on delete set null,
  custom_title text not null,
  icon text not null,
  points integer not null,
  note text,
  proof_image_path text,
  opponent_reaction text check (opponent_reaction in ('respect', 'proof', 'rip')),
  logged_at timestamptz not null default now()
);

create table if not exists public.activity_reactions (
  activity_id uuid references public.activity_logs(id) on delete cascade not null,
  user_id uuid references public.profiles(id) on delete cascade not null,
  reaction text not null check (reaction in ('respect', 'proof', 'rip')),
  created_at timestamptz not null default now(),
  primary key (activity_id, user_id)
);

create table if not exists public.activity_comments (
  id uuid primary key default gen_random_uuid(),
  activity_id uuid references public.activity_logs(id) on delete cascade not null,
  user_id uuid references public.profiles(id) on delete cascade not null,
  body text not null check (char_length(trim(body)) between 1 and 280),
  created_at timestamptz not null default now()
);

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  recipient_user_id uuid references public.profiles(id) on delete cascade not null,
  actor_user_id uuid references public.profiles(id) on delete cascade not null,
  type text not null check (type in ('ping', 'log', 'comment', 'reaction')),
  title text not null,
  body text not null,
  icon_url text,
  activity_id uuid references public.activity_logs(id) on delete cascade,
  read_at timestamptz,
  created_at timestamptz not null default now()
);

alter table public.notifications add column if not exists icon_url text;

create index if not exists notifications_recipient_created_at_idx
  on public.notifications (recipient_user_id, created_at desc);

create table if not exists public.weekly_battles (
  id uuid primary key default gen_random_uuid(),
  week_start date not null unique,
  stake_description text not null,
  winner_id uuid references public.profiles(id) on delete set null,
  is_active boolean not null default true
);

create table if not exists public.weekly_duel_bonuses (
  week_start date primary key,
  source_week_start date not null,
  winner_id uuid not null references public.profiles(id) on delete cascade,
  points integer not null default 50 check (points = 50),
  created_at timestamptz not null default now(),
  check (source_week_start = week_start - 7)
);

do $$
begin
  if not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'activity_logs'
  ) then
    alter publication supabase_realtime add table public.activity_logs;
  end if;
end
$$;

do $$
begin
  if not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'notifications'
  ) then
    alter publication supabase_realtime add table public.notifications;
  end if;
end
$$;

do $$
begin
  if not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'action_template_deletion_requests'
  ) then
    alter publication supabase_realtime add table public.action_template_deletion_requests;
  end if;
end
$$;

create index if not exists activity_logs_logged_at_idx
  on public.activity_logs (logged_at desc);

create index if not exists activity_logs_user_id_idx
  on public.activity_logs (user_id);

create or replace function public.is_arena_member(candidate uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.arena_members
    where user_id = candidate
  );
$$;

create or replace function public.award_weekly_duel_bonus(
  p_week_start date,
  p_week_start_at timestamptz,
  p_previous_week_start date,
  p_previous_week_start_at timestamptz,
  p_week_start_offset_minutes integer,
  p_previous_week_start_offset_minutes integer
)
returns table (winner_id uuid, points integer)
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  local_now timestamp without time zone;
  local_week_start timestamp without time zone;
  local_previous_week_start timestamp without time zone;
  member_count integer;
  member_ids uuid[];
  totals bigint[];
  existing_bonus public.weekly_duel_bonuses%rowtype;
begin
  if auth.uid() is null or not public.is_arena_member(auth.uid()) then
    raise exception 'Only arena members can calculate weekly bonuses';
  end if;
  if p_week_start_offset_minutes not between -840 and 840
     or p_previous_week_start_offset_minutes not between -840 and 840 then
    raise exception 'Invalid timezone offset';
  end if;

  local_now := (now() at time zone 'UTC') - make_interval(mins => p_week_start_offset_minutes);
  local_week_start := (p_week_start_at at time zone 'UTC') - make_interval(mins => p_week_start_offset_minutes);
  local_previous_week_start := (p_previous_week_start_at at time zone 'UTC') - make_interval(mins => p_previous_week_start_offset_minutes);
  if p_week_start <> date_trunc('week', local_now)::date
     or local_week_start::date <> p_week_start
     or local_week_start::time <> time '00:00'
     or p_previous_week_start <> p_week_start - 7
     or local_previous_week_start::date <> p_previous_week_start
     or local_previous_week_start::time <> time '00:00' then
    raise exception 'Bonus can only be calculated for the current and previous weeks';
  end if;

  select * into existing_bonus
  from public.weekly_duel_bonuses
  where week_start = p_week_start;
  if found then
    return query select existing_bonus.winner_id, existing_bonus.points;
    return;
  end if;

  select count(*) into member_count from public.arena_members;
  if member_count <> 2 then
    raise exception 'Weekly bonuses require exactly two arena members';
  end if;

  select
    array_agg(scored.user_id order by scored.total_points desc, scored.user_id),
    array_agg(scored.total_points order by scored.total_points desc, scored.user_id)
    into member_ids, totals
  from (
    select
      members.user_id,
      coalesce(sum(logs.points), 0)::bigint + coalesce(max(bonuses.points), 0)::bigint as total_points
    from public.arena_members as members
    left join public.activity_logs as logs
      on logs.user_id = members.user_id
      and logs.logged_at >= p_previous_week_start_at
      and logs.logged_at < p_week_start_at
    left join public.weekly_duel_bonuses as bonuses
      on bonuses.week_start = p_previous_week_start
      and bonuses.winner_id = members.user_id
    group by members.user_id
  ) as scored;

  if totals[1] = totals[2] then
    return;
  end if;

  insert into public.weekly_duel_bonuses (week_start, source_week_start, winner_id, points)
  values (p_week_start, p_previous_week_start, member_ids[1], 50)
  on conflict (week_start) do nothing;

  return query
    select bonuses.winner_id, bonuses.points
    from public.weekly_duel_bonuses as bonuses
    where bonuses.week_start = p_week_start;
end;
$$;

revoke all on function public.award_weekly_duel_bonus(date, timestamptz, date, timestamptz, integer, integer) from public;
grant execute on function public.award_weekly_duel_bonus(date, timestamptz, date, timestamptz, integer, integer) to authenticated;

create or replace function public.respond_to_action_template_deletion(request_id uuid, approve boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  deletion_request public.action_template_deletion_requests%rowtype;
begin
  if auth.uid() is null or not public.is_arena_member(auth.uid()) then
    raise exception 'Only arena members can respond to deletion requests';
  end if;

  select *
    into deletion_request
    from public.action_template_deletion_requests
    where id = request_id
    for update;

  if not found then
    raise exception 'Deletion request not found';
  end if;
  if deletion_request.status <> 'pending' then
    raise exception 'Deletion request has already been resolved';
  end if;
  if deletion_request.requested_by = auth.uid() then
    raise exception 'The requester cannot approve their own deletion request';
  end if;

  if approve then
    update public.action_templates
      set is_archived = true
      where id = deletion_request.action_template_id
        and is_archived = false;
    if not found then
      raise exception 'Custom action is already archived';
    end if;
  end if;

  update public.action_template_deletion_requests
    set status = case when approve then 'approved' else 'rejected' end,
        responded_by = auth.uid(),
        responded_at = now()
    where id = deletion_request.id;
end;
$$;

revoke all on function public.respond_to_action_template_deletion(uuid, boolean) from public;
grant execute on function public.respond_to_action_template_deletion(uuid, boolean) to authenticated;

alter table public.arena_members enable row level security;
alter table public.profiles enable row level security;
alter table public.action_templates enable row level security;
alter table public.action_template_deletion_requests enable row level security;
alter table public.activity_logs enable row level security;
alter table public.activity_reactions enable row level security;
alter table public.activity_comments enable row level security;
alter table public.notifications enable row level security;
alter table public.weekly_battles enable row level security;
alter table public.weekly_duel_bonuses enable row level security;

drop policy if exists "Members can read profiles" on public.profiles;
create policy "Members can read profiles"
  on public.profiles for select
  to authenticated
  using (public.is_arena_member(auth.uid()));

drop policy if exists "Users can create own profile" on public.profiles;
create policy "Users can create own profile"
  on public.profiles for insert
  to authenticated
  with check (id = auth.uid() and public.is_arena_member(auth.uid()));

drop policy if exists "Users can update own profile" on public.profiles;
create policy "Users can update own profile"
  on public.profiles for update
  to authenticated
  using (id = auth.uid() and public.is_arena_member(auth.uid()))
  with check (id = auth.uid() and public.is_arena_member(auth.uid()));

drop policy if exists "Members can read templates" on public.action_templates;
create policy "Members can read templates"
  on public.action_templates for select
  to authenticated
  using (public.is_arena_member(auth.uid()) and (is_archived = false or created_by = auth.uid()));

drop policy if exists "Members can create templates" on public.action_templates;
create policy "Members can create templates"
  on public.action_templates for insert
  to authenticated
  with check (public.is_arena_member(auth.uid()) and created_by = auth.uid());

drop policy if exists "Members can read custom action deletion requests" on public.action_template_deletion_requests;
create policy "Members can read custom action deletion requests"
  on public.action_template_deletion_requests for select
  to authenticated
  using (public.is_arena_member(auth.uid()));

drop policy if exists "Members can request custom action deletion" on public.action_template_deletion_requests;
create policy "Members can request custom action deletion"
  on public.action_template_deletion_requests for insert
  to authenticated
  with check (
    requested_by = auth.uid()
    and public.is_arena_member(auth.uid())
    and exists (
      select 1 from public.action_templates
      where id = action_template_id and is_archived = false
    )
  );

drop policy if exists "Members can read activity" on public.activity_logs;
create policy "Members can read activity"
  on public.activity_logs for select
  to authenticated
  using (public.is_arena_member(auth.uid()));

drop policy if exists "Members can create own activity" on public.activity_logs;
create policy "Members can create own activity"
  on public.activity_logs for insert
  to authenticated
  with check (public.is_arena_member(auth.uid()) and user_id = auth.uid());

drop policy if exists "Members can update own activity" on public.activity_logs;
create policy "Members can update own activity"
  on public.activity_logs for update
  to authenticated
  using (
    public.is_arena_member(auth.uid())
    and user_id = auth.uid()
    and logged_at >= now() - interval '15 minutes'
  )
  with check (
    public.is_arena_member(auth.uid())
    and user_id = auth.uid()
    and logged_at >= now() - interval '15 minutes'
  );

revoke update on table public.activity_logs from public, anon, authenticated;
grant update (note, proof_image_path) on table public.activity_logs to authenticated;

drop policy if exists "Members can delete own activity" on public.activity_logs;
create policy "Members can delete own activity"
  on public.activity_logs for delete
  to authenticated
  using (public.is_arena_member(auth.uid()) and user_id = auth.uid());

drop policy if exists "Members can read reactions" on public.activity_reactions;
create policy "Members can read reactions"
  on public.activity_reactions for select
  to authenticated
  using (public.is_arena_member(auth.uid()));

drop policy if exists "Members can react to opponent activity" on public.activity_reactions;
create policy "Members can react to opponent activity"
  on public.activity_reactions for insert
  to authenticated
  with check (
    public.is_arena_member(auth.uid())
    and user_id = auth.uid()
    and exists (
      select 1 from public.activity_logs
      where id = activity_id and user_id <> auth.uid()
    )
  );

drop policy if exists "Members can update own reaction" on public.activity_reactions;
create policy "Members can update own reaction"
  on public.activity_reactions for update
  to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

drop policy if exists "Members can delete own reaction" on public.activity_reactions;
create policy "Members can delete own reaction"
  on public.activity_reactions for delete
  to authenticated
  using (user_id = auth.uid());

drop policy if exists "Members can read activity comments" on public.activity_comments;
create policy "Members can read activity comments"
  on public.activity_comments for select
  to authenticated
  using (public.is_arena_member(auth.uid()));

drop policy if exists "Members can comment on activity" on public.activity_comments;
drop policy if exists "Members can comment on opponent activity" on public.activity_comments;
create policy "Members can comment on activity"
  on public.activity_comments for insert
  to authenticated
  with check (
    public.is_arena_member(auth.uid())
    and user_id = auth.uid()
    and exists (select 1 from public.activity_logs where id = activity_id)
  );

drop policy if exists "Users can read own notifications" on public.notifications;
create policy "Users can read own notifications"
  on public.notifications for select
  to authenticated
  using (recipient_user_id = auth.uid());

drop policy if exists "Users can create notifications for arena members" on public.notifications;
create policy "Users can create notifications for arena members"
  on public.notifications for insert
  to authenticated
  with check (
    actor_user_id = auth.uid()
    and recipient_user_id <> auth.uid()
    and public.is_arena_member(auth.uid())
    and public.is_arena_member(recipient_user_id)
  );

drop policy if exists "Users can mark own notifications read" on public.notifications;
create policy "Users can mark own notifications read"
  on public.notifications for update
  to authenticated
  using (recipient_user_id = auth.uid())
  with check (recipient_user_id = auth.uid());

drop policy if exists "Members can read battles" on public.weekly_battles;
create policy "Members can read battles"
  on public.weekly_battles for select
  to authenticated
  using (public.is_arena_member(auth.uid()));

drop policy if exists "Members can create battles" on public.weekly_battles;
create policy "Members can create battles"
  on public.weekly_battles for insert
  to authenticated
  with check (public.is_arena_member(auth.uid()));

drop policy if exists "Members can update battles" on public.weekly_battles;
create policy "Members can update battles"
  on public.weekly_battles for update
  to authenticated
  using (public.is_arena_member(auth.uid()))
  with check (public.is_arena_member(auth.uid()));

drop policy if exists "Members can read weekly duel bonuses" on public.weekly_duel_bonuses;
create policy "Members can read weekly duel bonuses"
  on public.weekly_duel_bonuses for select
  to authenticated
  using (public.is_arena_member(auth.uid()));

grant select on public.weekly_duel_bonuses to authenticated;
revoke insert, update, delete on public.weekly_duel_bonuses from public, anon, authenticated;

insert into storage.buckets (id, name, public)
values ('proofs', 'proofs', false)
on conflict (id) do update set public = false;

insert into storage.buckets (id, name, public)
values ('avatars', 'avatars', false)
on conflict (id) do update set public = false;

drop policy if exists "Members can read proof files" on storage.objects;
create policy "Members can read proof files"
  on storage.objects for select
  to authenticated
  using (bucket_id = 'proofs' and public.is_arena_member(auth.uid()));

drop policy if exists "Members can upload proof files" on storage.objects;
create policy "Members can upload proof files"
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'proofs'
    and public.is_arena_member(auth.uid())
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists "Members can delete own proof files" on storage.objects;
create policy "Members can delete own proof files"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'proofs'
    and public.is_arena_member(auth.uid())
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists "Members can read arena avatars" on storage.objects;
create policy "Members can read arena avatars"
  on storage.objects for select
  to authenticated
  using (bucket_id = 'avatars' and public.is_arena_member(auth.uid()));

drop policy if exists "Members can upload own avatar" on storage.objects;
create policy "Members can upload own avatar"
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'avatars'
    and public.is_arena_member(auth.uid())
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists "Members can delete own avatar" on storage.objects;
create policy "Members can delete own avatar"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'avatars'
    and public.is_arena_member(auth.uid())
    and (storage.foldername(name))[1] = auth.uid()::text
  );
