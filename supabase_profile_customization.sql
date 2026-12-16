-- RBSHOP: пользовательский фон профиля и витрина достижений
-- Запусти один раз в Supabase -> SQL Editor -> New query -> Run.

alter table public.seller_profiles
  add column if not exists profile_background_url text,
  add column if not exists profile_background_type text;

alter table public.seller_profiles
  drop constraint if exists seller_profiles_profile_background_type_check;
alter table public.seller_profiles
  add constraint seller_profiles_profile_background_type_check
  check (profile_background_type is null or profile_background_type in ('image','video'));

-- Публичное чтение файлов профиля; загружать/заменять/удалять может только владелец папки.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'profile-backgrounds',
  'profile-backgrounds',
  true,
  26214400,
  array['image/jpeg','image/png','image/webp','image/gif','video/mp4','video/webm','video/quicktime']
)
on conflict (id) do update
set public = true,
    file_size_limit = 26214400,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Profile backgrounds are publicly readable" on storage.objects;
create policy "Profile backgrounds are publicly readable"
on storage.objects for select to anon, authenticated
using (bucket_id = 'profile-backgrounds');

drop policy if exists "Users upload their own profile backgrounds" on storage.objects;
create policy "Users upload their own profile backgrounds"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'profile-backgrounds'
  and (storage.foldername(name))[1] = auth.uid()::text
);

drop policy if exists "Users update their own profile backgrounds" on storage.objects;
create policy "Users update their own profile backgrounds"
on storage.objects for update to authenticated
using (
  bucket_id = 'profile-backgrounds'
  and (storage.foldername(name))[1] = auth.uid()::text
)
with check (
  bucket_id = 'profile-backgrounds'
  and (storage.foldername(name))[1] = auth.uid()::text
);

drop policy if exists "Users delete their own profile backgrounds" on storage.objects;
create policy "Users delete their own profile backgrounds"
on storage.objects for delete to authenticated
using (
  bucket_id = 'profile-backgrounds'
  and (storage.foldername(name))[1] = auth.uid()::text
);

-- Пользователь выбирает, какие уже полученные достижения показывать в профиле.
create table if not exists public.user_achievement_showcase (
  user_id uuid not null references auth.users(id) on delete cascade,
  achievement_key text not null,
  position integer not null default 0 check (position between 0 and 10),
  created_at timestamptz not null default now(),
  primary key (user_id, achievement_key),
  foreign key (user_id, achievement_key)
    references public.user_achievements(user_id, achievement_key)
    on delete cascade
);

alter table public.user_achievement_showcase enable row level security;

drop policy if exists "Achievement showcase is publicly readable" on public.user_achievement_showcase;
create policy "Achievement showcase is publicly readable"
on public.user_achievement_showcase for select to anon, authenticated
using (true);

drop policy if exists "Users manage their own achievement showcase" on public.user_achievement_showcase;
create policy "Users manage their own achievement showcase"
on public.user_achievement_showcase for insert to authenticated
with check (
  auth.uid() = user_id
  and exists (
    select 1 from public.user_achievements a
    where a.user_id = user_achievement_showcase.user_id
      and a.achievement_key = user_achievement_showcase.achievement_key
  )
);

drop policy if exists "Users update their own achievement showcase" on public.user_achievement_showcase;
create policy "Users update their own achievement showcase"
on public.user_achievement_showcase for update to authenticated
using (auth.uid() = user_id)
with check (auth.uid() = user_id);

drop policy if exists "Users delete their own achievement showcase" on public.user_achievement_showcase;
create policy "Users delete their own achievement showcase"
on public.user_achievement_showcase for delete to authenticated
using (auth.uid() = user_id);

grant select on public.user_achievement_showcase to anon, authenticated;
grant insert, update, delete on public.user_achievement_showcase to authenticated;

-- По просьбе владельца: выдать его аккаунту все достижения, кроме OG.
-- OG намеренно не выдаётся вручную и остаётся наградой за дату регистрации.
insert into public.user_achievements (user_id, achievement_key)
select '359cd4a3-933f-4535-a088-9f110ed47f1f'::uuid, achievement_key
from unnest(array[
  'first_step','critic','collector','veteran','active_member',
  'first_buyer','loyal_client','legend','founder','beta_tester'
]) as achievement_key
on conflict (user_id, achievement_key) do nothing;
