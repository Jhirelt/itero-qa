-- Evaluators (not only the admin) can rename and remove agents and manage the
-- agent roles list. The shared backup account can't.
alter policy "Admin can update agents" on public.agents
  using (public.is_admin() or (public.is_staff() and not public.is_shared_account()))
  with check (public.is_admin() or (public.is_staff() and not public.is_shared_account()));
alter policy "Admin can delete agents" on public.agents
  using (public.is_admin() or (public.is_staff() and not public.is_shared_account()));

create or replace function public.save_shared_rubrics(patch jsonb)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  allowed jsonb;
begin
  if not public.is_staff() then
    raise exception 'Only QA profiles can change the rubrics' using errcode = '42501';
  end if;
  select coalesce(jsonb_object_agg(key, value), '{}'::jsonb) into allowed
    from jsonb_each(coalesce(patch, '{}'::jsonb))
   where key in ('items', 'order', 'focusPoints', 'criteriaSeed', 'taskActions', 'taskPeople', 'monthlyTargets')
      or (key = 'roles' and jsonb_typeof(value) = 'array' and not public.is_shared_account());
  insert into public.app_config (id, data, updated_by, updated_at)
  values (1, allowed, auth.uid(), now())
  on conflict (id) do update
    set data = coalesce(public.app_config.data, '{}'::jsonb) || excluded.data,
        updated_by = excluded.updated_by,
        updated_at = excluded.updated_at;
end;
$function$;
