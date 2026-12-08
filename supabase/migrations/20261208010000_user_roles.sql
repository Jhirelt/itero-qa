-- Four roles for QA tool accounts:
--   admin     everything
--   evaluator "QA": evaluates and can edit/remove agents (unchanged)
--   backup    "Backup QA": like QA, but can't edit or remove agents or roles
--   trainer   "Trainer": sees everything, changes nothing
-- Accounts are created by the admin in the app through the manage-users edge function.

alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check
  check (role in ('admin', 'evaluator', 'backup', 'trainer'));
alter table public.staff_invites drop constraint if exists staff_invites_role_check;
alter table public.staff_invites add constraint staff_invites_role_check
  check (role in ('admin', 'evaluator', 'backup', 'trainer'));

create or replace function public.is_trainer() returns boolean
  language sql stable security definer set search_path to 'public'
as $$ select exists (select 1 from profiles where id = auth.uid() and role = 'trainer'); $$;
revoke all on function public.is_trainer() from public, anon;
grant execute on function public.is_trainer() to authenticated;

-- Who may rename or remove agents and change the role list: the admin and QA,
-- not Backup QA, not trainers, not the shared backup account.
create or replace function public.can_manage_agents() returns boolean
  language sql stable security definer set search_path to 'public'
as $$
  select exists (select 1 from profiles where id = auth.uid()
    and (role = 'admin' or (role = 'evaluator' and shared_people is null)));
$$;
revoke all on function public.can_manage_agents() from public, anon;
grant execute on function public.can_manage_agents() to authenticated;

alter policy "Admin can update agents" on public.agents
  using (public.can_manage_agents()) with check (public.can_manage_agents());
alter policy "Admin can delete agents" on public.agents
  using (public.can_manage_agents());

-- Trainers only read: one restrictive rule per change on every table QA staff write.
do $$
declare t text;
begin
  foreach t in array array['agents', 'evaluations', 'evaluation_sections', 'evaluation_deductions',
                           'evaluation_assignments', 'evaluation_presence', 'tasks']
  loop
    execute format('create policy "Trainers cannot add" on public.%I as restrictive for insert to authenticated with check (not (select public.is_trainer()))', t);
    execute format('create policy "Trainers cannot edit" on public.%I as restrictive for update to authenticated using (not (select public.is_trainer())) with check (not (select public.is_trainer()))', t);
    execute format('create policy "Trainers cannot remove" on public.%I as restrictive for delete to authenticated using (not (select public.is_trainer()))', t);
  end loop;
end $$;

-- Shared configuration: trainers can't save it; roles only by those who manage agents.
create or replace function public.save_shared_rubrics(patch jsonb)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  allowed jsonb;
begin
  if not public.is_staff() or public.is_trainer() then
    raise exception 'Only QA profiles can change the rubrics' using errcode = '42501';
  end if;
  select coalesce(jsonb_object_agg(key, value), '{}'::jsonb) into allowed
    from jsonb_each(coalesce(patch, '{}'::jsonb))
   where key in ('items', 'order', 'focusPoints', 'criteriaSeed', 'taskActions', 'taskPeople', 'monthlyTargets')
      or (key = 'roles' and jsonb_typeof(value) = 'array' and public.can_manage_agents());
  insert into public.app_config (id, data, updated_by, updated_at)
  values (1, allowed, auth.uid(), now())
  on conflict (id) do update
    set data = coalesce(public.app_config.data, '{}'::jsonb) || excluded.data,
        updated_by = excluded.updated_by,
        updated_at = excluded.updated_at;
end;
$function$;

-- Taking an assignment is a change too.
create or replace function public.take_assignment(assignment uuid)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
begin
  if auth.uid() is null or not exists (select 1 from profiles where id = auth.uid()) or public.is_trainer() then
    raise exception 'Sign in with a QA profile first.' using errcode = '42501';
  end if;
  update evaluation_assignments set assignee_id = auth.uid() where id = assignment;
end;
$function$;

create or replace function public.take_assignment(assignment uuid, as_name text)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
declare
  people text[];
begin
  if auth.uid() is null or not exists (select 1 from profiles where id = auth.uid()) or public.is_trainer() then
    raise exception 'Sign in with a QA profile first.' using errcode = '42501';
  end if;
  select shared_people into people from profiles where id = auth.uid();
  update evaluation_assignments
     set assignee_id = auth.uid(),
         assignee_name = case when people is not null and as_name = any(people) then as_name end
   where id = assignment;
end;
$function$;
