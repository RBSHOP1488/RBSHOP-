-- RBSHOP: профиль, баннеры, достижения и Roblox-ссылка
-- Запусти этот файл ОДИН РАЗ в Supabase -> SQL Editor -> New query -> Run.

alter table public.seller_profiles
  add column if not exists roblox_user_id text,
  add column if not exists banner_style text not null default 'violet';

alter table public.seller_profiles
  drop constraint if exists seller_profiles_banner_style_check;
alter table public.seller_profiles
  add constraint seller_profiles_banner_style_check
  check (banner_style in ('violet','gold','ice','emerald'));

alter table public.orders
  add column if not exists user_id uuid references auth.users(id) on delete set null;

-- Подтянуть Roblox ID из уже существующих данных авторизации.
update public.seller_profiles sp
set roblox_user_id = u.raw_user_meta_data->>'roblox_user_id'
from auth.users u
where u.id = sp.user_id
  and coalesce(sp.roblox_user_id,'') = ''
  and coalesce(u.raw_user_meta_data->>'roblox_user_id','') ~ '^[0-9]+$';

-- Для старых заявок связать заказ с аккаунтом по проверенному Roblox-нику.
update public.orders o
set user_id = sp.user_id
from public.seller_profiles sp
where o.user_id is null
  and lower(trim(o.roblox_username)) = lower(trim(sp.roblox_username))
  and coalesce(sp.roblox_username,'') <> '';

create table if not exists public.user_achievements (
  user_id uuid not null references auth.users(id) on delete cascade,
  achievement_key text not null,
  awarded_at timestamptz not null default now(),
  display_number integer,
  primary key (user_id, achievement_key),
  unique (display_number),
  constraint user_achievements_key_check check (
    achievement_key in (
      'first_step','critic','collector','veteran','active_member',
      'first_buyer','loyal_client','legend','founder','beta_tester','og'
    )
  ),
  constraint user_achievements_og_number_check check (
    (achievement_key = 'og' and display_number between 1 and 150)
    or (achievement_key <> 'og' and display_number is null)
  )
);

alter table public.user_achievements enable row level security;
drop policy if exists "Achievements are publicly readable" on public.user_achievements;
create policy "Achievements are publicly readable"
  on public.user_achievements for select to anon, authenticated using (true);

drop policy if exists "Admins can award achievements" on public.user_achievements;
create policy "Admins can award achievements"
  on public.user_achievements for insert to authenticated
  with check (exists (
    select 1 from public.admins a where a.user_id = auth.uid()
  ));

drop policy if exists "Admins can revoke achievements" on public.user_achievements;
create policy "Admins can revoke achievements"
  on public.user_achievements for delete to authenticated
  using (exists (
    select 1 from public.admins a where a.user_id = auth.uid()
  ));

grant select on public.user_achievements to anon, authenticated;
grant insert, delete on public.user_achievements to authenticated;

-- Первые 150 аккаунтов получают OG по фактической дате регистрации.
insert into public.user_achievements(user_id, achievement_key)
select id, 'first_step' from auth.users
on conflict (user_id, achievement_key) do nothing;

with ranked_users as (
  select id, row_number() over (order by created_at asc, id asc) as rn
  from auth.users
)
insert into public.user_achievements(user_id, achievement_key, display_number)
select id, 'og', rn::integer
from ranked_users
where rn <= 150
on conflict do nothing;

insert into public.user_achievements(user_id, achievement_key)
values ('359cd4a3-933f-4535-a088-9f110ed47f1f', 'founder')
on conflict (user_id, achievement_key) do nothing;

-- Автоматические награды новым аккаунтам. Блокировка не даст выдать более 150 OG.
create or replace function public.rbshop_on_auth_user_created()
returns trigger
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  next_og integer;
begin
  insert into public.user_achievements(user_id, achievement_key)
  values (new.id, 'first_step')
  on conflict (user_id, achievement_key) do nothing;

  if new.id = '359cd4a3-933f-4535-a088-9f110ed47f1f'::uuid then
    insert into public.user_achievements(user_id, achievement_key)
    values (new.id, 'founder')
    on conflict (user_id, achievement_key) do nothing;
  end if;

  perform pg_advisory_xact_lock(741852963);
  select count(*) + 1 into next_og
  from public.user_achievements
  where achievement_key = 'og';

  if next_og <= 150 then
    insert into public.user_achievements(user_id, achievement_key, display_number)
    values (new.id, 'og', next_og)
    on conflict do nothing;
  end if;

  return new;
end;
$$;

drop trigger if exists rbshop_auth_user_created on auth.users;
create trigger rbshop_auth_user_created
after insert on auth.users
for each row execute function public.rbshop_on_auth_user_created();

-- Отзыв считается только после одобрения.
create or replace function public.rbshop_award_review_achievements()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  approved_count integer;
begin
  if new.user_id is null or coalesce(new.status,'') <> 'approved' then
    return new;
  end if;

  insert into public.user_achievements(user_id, achievement_key)
  values (new.user_id, 'critic')
  on conflict (user_id, achievement_key) do nothing;

  select count(*) into approved_count
  from public.reviews
  where user_id = new.user_id and status = 'approved';

  if approved_count >= 10 then
    insert into public.user_achievements(user_id, achievement_key)
    values (new.user_id, 'active_member')
    on conflict (user_id, achievement_key) do nothing;
  end if;

  return new;
end;
$$;

drop trigger if exists rbshop_review_achievements on public.reviews;
create trigger rbshop_review_achievements
after insert or update of status on public.reviews
for each row execute function public.rbshop_award_review_achievements();

-- user_id заказа берётся из авторизованной сессии, а не из данных браузера.
create or replace function public.rbshop_set_order_owner()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  new.user_id := auth.uid();

  if new.user_id is null and coalesce(new.roblox_username,'') <> '' then
    select sp.user_id into new.user_id
    from public.seller_profiles sp
    where lower(trim(sp.roblox_username)) = lower(trim(new.roblox_username))
    limit 1;
  end if;

  return new;
end;
$$;

drop trigger if exists rbshop_order_owner on public.orders;
create trigger rbshop_order_owner
before insert on public.orders
for each row execute function public.rbshop_set_order_owner();

create or replace function public.rbshop_award_order_achievements()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  completed_count integer;
begin
  if new.user_id is null or coalesce(new.status,'new') <> 'completed' then
    return new;
  end if;

  insert into public.user_achievements(user_id, achievement_key)
  values (new.user_id, 'first_buyer')
  on conflict (user_id, achievement_key) do nothing;

  select count(*) into completed_count
  from public.orders
  where user_id = new.user_id and status = 'completed';

  if completed_count >= 5 then
    insert into public.user_achievements(user_id, achievement_key)
    values (new.user_id, 'loyal_client')
    on conflict (user_id, achievement_key) do nothing;
  end if;

  return new;
end;
$$;

drop trigger if exists rbshop_order_achievements on public.orders;
create trigger rbshop_order_achievements
after insert or update of status on public.orders
for each row execute function public.rbshop_award_order_achievements();

-- Достижения, зависящие от даты регистрации и количества уже полученных наград.
create or replace function public.sync_profile_achievements(target_user_id uuid)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  created_on timestamptz;
  earned_count integer;
begin
  select created_at into created_on
  from auth.users where id = target_user_id;

  if created_on is null then
    return;
  end if;

  if created_on <= now() - interval '90 days' then
    insert into public.user_achievements(user_id, achievement_key)
    values (target_user_id, 'veteran')
    on conflict (user_id, achievement_key) do nothing;
  end if;

  select count(*) into earned_count
  from public.user_achievements
  where user_id = target_user_id and achievement_key <> 'collector';

  if earned_count >= 5 then
    insert into public.user_achievements(user_id, achievement_key)
    values (target_user_id, 'collector')
    on conflict (user_id, achievement_key) do nothing;
  end if;
end;
$$;

grant execute on function public.sync_profile_achievements(uuid) to anon, authenticated;

-- Подтянуть награды за отзывы и уже завершённые заказы.
insert into public.user_achievements(user_id, achievement_key)
select distinct user_id, 'critic'
from public.reviews
where user_id is not null and status = 'approved'
on conflict (user_id, achievement_key) do nothing;

insert into public.user_achievements(user_id, achievement_key)
select user_id, 'active_member'
from public.reviews
where user_id is not null and status = 'approved'
group by user_id
having count(*) >= 10
on conflict (user_id, achievement_key) do nothing;

insert into public.user_achievements(user_id, achievement_key)
select distinct user_id, 'first_buyer'
from public.orders
where user_id is not null and status = 'completed'
on conflict (user_id, achievement_key) do nothing;

insert into public.user_achievements(user_id, achievement_key)
select user_id, 'loyal_client'
from public.orders
where user_id is not null and status = 'completed'
group by user_id
having count(*) >= 5
on conflict (user_id, achievement_key) do nothing;

-- Инициализировать достижения по времени/коллекции для существующих аккаунтов.
do $$
declare u record;
begin
  for u in select id from auth.users loop
    perform public.sync_profile_achievements(u.id);
  end loop;
end;
$$;
