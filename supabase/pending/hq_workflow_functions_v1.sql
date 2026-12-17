-- AI Headquarters workflow RPCs v1
-- PENDING: reviewed and syntax-checked as a source artifact only.
-- Do not run against the primary project. Apply only to an explicitly approved
-- Supabase development branch after cost review and branch provisioning.
-- All functions are SECURITY INVOKER: existing RLS policies remain authoritative.

create or replace function public.hq_review_idea(
  p_idea_id uuid,
  p_next_status text,
  p_score smallint,
  p_score_breakdown jsonb,
  p_estimated_value text default null
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_current text;
  v_score_sum integer;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_next_status not in ('researching','scored','approved','rejected','parked') then
    raise exception 'invalid_idea_status' using errcode = '22023';
  end if;
  if p_score is not null and (p_score < 0 or p_score > 100) then
    raise exception 'score_out_of_range' using errcode = '22023';
  end if;
  if p_next_status in ('scored','approved') and p_score is null then
    raise exception 'score_required' using errcode = '22023';
  end if;
  if p_score_breakdown is not null and pg_catalog.jsonb_typeof(p_score_breakdown) <> 'object' then
    raise exception 'score_breakdown_must_be_object' using errcode = '22023';
  end if;
  if p_next_status in ('scored','approved') then
    if p_score is null or p_score_breakdown is null then
      raise exception 'score_and_breakdown_required' using errcode = '22023';
    end if;
    if coalesce(p_score_breakdown->>'novelty','') !~ '^(0|[1-9]|1[0-9]|20)
    into v_org, v_current
    from public.ideas as i
   where i.id = p_idea_id
   for update;

  if not found then
    raise exception 'idea_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'inbox' and p_next_status in ('researching','scored','rejected','parked')) or
    (v_current = 'researching' and p_next_status in ('scored','rejected','parked')) or
    (v_current = 'scored' and p_next_status in ('approved','rejected','parked')) or
    (v_current = 'approved' and p_next_status in ('rejected','parked'))
  ) then
    raise exception 'invalid_idea_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  update public.ideas
     set status = p_next_status,
         score = p_score,
         score_breakdown = coalesce(p_score_breakdown, '{}'::jsonb),
         estimated_value = nullif(pg_catalog.btrim(p_estimated_value), ''),
         reviewed_at = pg_catalog.now()
   where id = p_idea_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'idea.reviewed', 'idea', p_idea_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status, 'score', p_score));

  return p_idea_id;
end;
$function$;

create or replace function public.hq_convert_idea_to_project(
  p_idea_id uuid,
  p_name text,
  p_slug text,
  p_summary text default null,
  p_priority text default 'medium',
  p_owner_agent_id uuid default null
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_status text;
  v_project uuid;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if pg_catalog.length(pg_catalog.btrim(p_name)) < 2 or pg_catalog.length(pg_catalog.btrim(p_name)) > 160 then
    raise exception 'invalid_project_name' using errcode = '22023';
  end if;
  if p_slug !~ '^[a-z0-9][a-z0-9-]{1,62}$' then
    raise exception 'invalid_project_slug' using errcode = '22023';
  end if;
  if p_priority not in ('low','medium','high','critical') then
    raise exception 'invalid_project_priority' using errcode = '22023';
  end if;

  select i.organization_id, i.status
    into v_org, v_status
    from public.ideas as i
   where i.id = p_idea_id
   for update;

  if not found then
    raise exception 'idea_not_found_or_not_visible' using errcode = 'P0002';
  end if;
  if v_status <> 'approved' then
    raise exception 'only_approved_ideas_can_be_converted' using errcode = '22023';
  end if;

  insert into public.projects
    (organization_id, name, slug, summary, priority, owner_agent_id, status, environment, created_by)
  values
    (v_org, pg_catalog.btrim(p_name), p_slug, nullif(pg_catalog.btrim(p_summary), ''),
     p_priority, p_owner_agent_id, 'backlog', 'demo', auth.uid())
  returning id into v_project;

  update public.ideas
     set status = 'converted',
         project_id = v_project,
         reviewed_at = coalesce(reviewed_at, pg_catalog.now())
   where id = p_idea_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'idea.converted', 'idea', p_idea_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('project_id', v_project, 'project_name', p_name));

  return v_project;
end;
$function$;

create or replace function public.hq_transition_project(
  p_project_id uuid,
  p_next_status text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_current text;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_next_status not in ('backlog','active','on_hold','waiting_approval','completed','archived') then
    raise exception 'invalid_project_status' using errcode = '22023';
  end if;

  select p.organization_id, p.status
    into v_org, v_current
    from public.projects as p
   where p.id = p_project_id
   for update;

  if not found then
    raise exception 'project_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'backlog' and p_next_status in ('active','on_hold','archived')) or
    (v_current = 'active' and p_next_status in ('on_hold','waiting_approval','completed')) or
    (v_current = 'on_hold' and p_next_status in ('active','archived')) or
    (v_current = 'waiting_approval' and p_next_status in ('active','on_hold','completed')) or
    (v_current = 'completed' and p_next_status = 'archived')
  ) then
    raise exception 'invalid_project_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  -- The existing projects_enforce_capacity trigger is the single source of truth.
  -- It serializes activations and enforces organization, department and agent limits.

  update public.projects
     set status = p_next_status,
         started_at = case when p_next_status = 'active' then coalesce(started_at, pg_catalog.now()) else started_at end,
         completed_at = case when p_next_status = 'completed' then pg_catalog.now() else completed_at end
   where id = p_project_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'project.status_changed', 'project', p_project_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status));

  return p_project_id;
end;
$function$;

create or replace function public.hq_assign_mission(
  p_mission_id uuid,
  p_agent_id uuid
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_status text;
  v_agent_status text;
  v_limit integer;
  v_active_count integer;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;

  select m.organization_id, m.status
    into v_org, v_status
    from public.missions as m
   where m.id = p_mission_id
   for update;

  if not found then
    raise exception 'mission_not_found_or_not_visible' using errcode = 'P0002';
  end if;
  if v_status <> 'ready' then
    raise exception 'mission_must_be_ready_before_assignment' using errcode = '22023';
  end if;

  select a.status, a.max_active_missions
    into v_agent_status, v_limit
    from public.agents as a
   where a.id = p_agent_id and a.organization_id = v_org;

  if not found then
    raise exception 'agent_not_found_in_organization' using errcode = '23503';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_agent_id::text, 0));
  if v_agent_status not in ('planned','available') then
    raise exception 'agent_not_available_for_assignment' using errcode = '22023';
  end if;

  select pg_catalog.count(*)::integer into v_active_count
    from public.missions as m
   where m.organization_id = v_org
     and m.assigned_agent_id = p_agent_id
     and m.status in ('assigned','running','review');

  if v_active_count >= coalesce(v_limit, 0) then
    raise exception 'agent_active_mission_capacity_reached' using errcode = '23514';
  end if;

  update public.missions
     set assigned_agent_id = p_agent_id,
         status = 'assigned'
   where id = p_mission_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'mission.assigned', 'mission', p_mission_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('agent_id', p_agent_id));

  return p_mission_id;
end;
$function$;

create or replace function public.hq_transition_mission(
  p_mission_id uuid,
  p_next_status text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_current text;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_next_status in ('running','review','failed') then
    raise exception 'execution_states_are_worker_managed' using errcode = '42501';
  end if;
  if p_next_status not in ('draft','ready','assigned','accepted','closed','blocked','changes_requested','cancelled') then
    raise exception 'invalid_mission_status' using errcode = '22023';
  end if;

  select m.organization_id, m.status
    into v_org, v_current
    from public.missions as m
   where m.id = p_mission_id
   for update;

  if not found then
    raise exception 'mission_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'draft' and p_next_status in ('ready','cancelled')) or
    (v_current = 'ready' and p_next_status in ('blocked','cancelled')) or
    (v_current = 'assigned' and p_next_status in ('ready','blocked','cancelled')) or
    (v_current = 'blocked' and p_next_status in ('ready','cancelled')) or
    (v_current = 'review' and p_next_status in ('accepted','changes_requested')) or
    (v_current = 'changes_requested' and p_next_status in ('ready','cancelled')) or
    (v_current = 'accepted' and p_next_status = 'closed')
  ) then
    raise exception 'invalid_mission_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  update public.missions
     set status = p_next_status,
         assigned_agent_id = case when p_next_status = 'ready' then null else assigned_agent_id end
   where id = p_mission_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'mission.status_changed', 'mission', p_mission_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status));

  return p_mission_id;
end;
$function$;

revoke all on function public.hq_review_idea(uuid,text,smallint,jsonb,text) from PUBLIC, anon, service_role;
revoke all on function public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid) from public, anon;
revoke all on function public.hq_transition_project(uuid,text) from public, anon;
revoke all on function public.hq_assign_mission(uuid,uuid) from public, anon;
revoke all on function public.hq_transition_mission(uuid,text) from public, anon;

grant execute on function public.hq_review_idea(uuid,text,smallint,jsonb,text) to authenticated;
grant execute on function public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid) to authenticated;
grant execute on function public.hq_transition_project(uuid,text) to authenticated;
grant execute on function public.hq_assign_mission(uuid,uuid) to authenticated;
grant execute on function public.hq_transition_mission(uuid,text) to authenticated;

-- Verification after installation (run on the development branch):
-- select to_regprocedure('public.hq_review_idea(uuid,text,smallint,jsonb,text)');
-- select to_regprocedure('public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid)');
-- select to_regprocedure('public.hq_transition_project(uuid,text)');
-- select to_regprocedure('public.hq_assign_mission(uuid,uuid)');
-- select to_regprocedure('public.hq_transition_mission(uuid,text)');

       or coalesce(p_score_breakdown->>'impact','') !~ '^(0|[1-9]|1[0-9]|20)
    into v_org, v_current
    from public.ideas as i
   where i.id = p_idea_id
   for update;

  if not found then
    raise exception 'idea_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'inbox' and p_next_status in ('researching','scored','rejected','parked')) or
    (v_current = 'researching' and p_next_status in ('scored','rejected','parked')) or
    (v_current = 'scored' and p_next_status in ('approved','rejected','parked')) or
    (v_current = 'approved' and p_next_status in ('rejected','parked'))
  ) then
    raise exception 'invalid_idea_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  update public.ideas
     set status = p_next_status,
         score = p_score,
         score_breakdown = coalesce(p_score_breakdown, '{}'::jsonb),
         estimated_value = nullif(pg_catalog.btrim(p_estimated_value), ''),
         reviewed_at = pg_catalog.now()
   where id = p_idea_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'idea.reviewed', 'idea', p_idea_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status, 'score', p_score));

  return p_idea_id;
end;
$function$;

create or replace function public.hq_convert_idea_to_project(
  p_idea_id uuid,
  p_name text,
  p_slug text,
  p_summary text default null,
  p_priority text default 'medium',
  p_owner_agent_id uuid default null
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_status text;
  v_project uuid;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if pg_catalog.length(pg_catalog.btrim(p_name)) < 2 or pg_catalog.length(pg_catalog.btrim(p_name)) > 160 then
    raise exception 'invalid_project_name' using errcode = '22023';
  end if;
  if p_slug !~ '^[a-z0-9][a-z0-9-]{1,62}$' then
    raise exception 'invalid_project_slug' using errcode = '22023';
  end if;
  if p_priority not in ('low','medium','high','critical') then
    raise exception 'invalid_project_priority' using errcode = '22023';
  end if;

  select i.organization_id, i.status
    into v_org, v_status
    from public.ideas as i
   where i.id = p_idea_id
   for update;

  if not found then
    raise exception 'idea_not_found_or_not_visible' using errcode = 'P0002';
  end if;
  if v_status <> 'approved' then
    raise exception 'only_approved_ideas_can_be_converted' using errcode = '22023';
  end if;

  insert into public.projects
    (organization_id, name, slug, summary, priority, owner_agent_id, status, environment, created_by)
  values
    (v_org, pg_catalog.btrim(p_name), p_slug, nullif(pg_catalog.btrim(p_summary), ''),
     p_priority, p_owner_agent_id, 'backlog', 'demo', auth.uid())
  returning id into v_project;

  update public.ideas
     set status = 'converted',
         project_id = v_project,
         reviewed_at = coalesce(reviewed_at, pg_catalog.now())
   where id = p_idea_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'idea.converted', 'idea', p_idea_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('project_id', v_project, 'project_name', p_name));

  return v_project;
end;
$function$;

create or replace function public.hq_transition_project(
  p_project_id uuid,
  p_next_status text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_current text;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_next_status not in ('backlog','active','on_hold','waiting_approval','completed','archived') then
    raise exception 'invalid_project_status' using errcode = '22023';
  end if;

  select p.organization_id, p.status
    into v_org, v_current
    from public.projects as p
   where p.id = p_project_id
   for update;

  if not found then
    raise exception 'project_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'backlog' and p_next_status in ('active','on_hold','archived')) or
    (v_current = 'active' and p_next_status in ('on_hold','waiting_approval','completed')) or
    (v_current = 'on_hold' and p_next_status in ('active','archived')) or
    (v_current = 'waiting_approval' and p_next_status in ('active','on_hold','completed')) or
    (v_current = 'completed' and p_next_status = 'archived')
  ) then
    raise exception 'invalid_project_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  -- The existing projects_enforce_capacity trigger is the single source of truth.
  -- It serializes activations and enforces organization, department and agent limits.

  update public.projects
     set status = p_next_status,
         started_at = case when p_next_status = 'active' then coalesce(started_at, pg_catalog.now()) else started_at end,
         completed_at = case when p_next_status = 'completed' then pg_catalog.now() else completed_at end
   where id = p_project_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'project.status_changed', 'project', p_project_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status));

  return p_project_id;
end;
$function$;

create or replace function public.hq_assign_mission(
  p_mission_id uuid,
  p_agent_id uuid
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_status text;
  v_agent_status text;
  v_limit integer;
  v_active_count integer;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;

  select m.organization_id, m.status
    into v_org, v_status
    from public.missions as m
   where m.id = p_mission_id
   for update;

  if not found then
    raise exception 'mission_not_found_or_not_visible' using errcode = 'P0002';
  end if;
  if v_status <> 'ready' then
    raise exception 'mission_must_be_ready_before_assignment' using errcode = '22023';
  end if;

  select a.status, a.max_active_missions
    into v_agent_status, v_limit
    from public.agents as a
   where a.id = p_agent_id and a.organization_id = v_org;

  if not found then
    raise exception 'agent_not_found_in_organization' using errcode = '23503';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_agent_id::text, 0));
  if v_agent_status not in ('planned','available') then
    raise exception 'agent_not_available_for_assignment' using errcode = '22023';
  end if;

  select pg_catalog.count(*)::integer into v_active_count
    from public.missions as m
   where m.organization_id = v_org
     and m.assigned_agent_id = p_agent_id
     and m.status in ('assigned','running','review');

  if v_active_count >= coalesce(v_limit, 0) then
    raise exception 'agent_active_mission_capacity_reached' using errcode = '23514';
  end if;

  update public.missions
     set assigned_agent_id = p_agent_id,
         status = 'assigned'
   where id = p_mission_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'mission.assigned', 'mission', p_mission_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('agent_id', p_agent_id));

  return p_mission_id;
end;
$function$;

create or replace function public.hq_transition_mission(
  p_mission_id uuid,
  p_next_status text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_current text;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_next_status in ('running','review','failed') then
    raise exception 'execution_states_are_worker_managed' using errcode = '42501';
  end if;
  if p_next_status not in ('draft','ready','assigned','accepted','closed','blocked','changes_requested','cancelled') then
    raise exception 'invalid_mission_status' using errcode = '22023';
  end if;

  select m.organization_id, m.status
    into v_org, v_current
    from public.missions as m
   where m.id = p_mission_id
   for update;

  if not found then
    raise exception 'mission_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'draft' and p_next_status in ('ready','cancelled')) or
    (v_current = 'ready' and p_next_status in ('blocked','cancelled')) or
    (v_current = 'assigned' and p_next_status in ('ready','blocked','cancelled')) or
    (v_current = 'blocked' and p_next_status in ('ready','cancelled')) or
    (v_current = 'review' and p_next_status in ('accepted','changes_requested')) or
    (v_current = 'changes_requested' and p_next_status in ('ready','cancelled')) or
    (v_current = 'accepted' and p_next_status = 'closed')
  ) then
    raise exception 'invalid_mission_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  update public.missions set status = p_next_status where id = p_mission_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'mission.status_changed', 'mission', p_mission_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status));

  return p_mission_id;
end;
$function$;

revoke all on function public.hq_review_idea(uuid,text,smallint,jsonb,text) from public, anon;
revoke all on function public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid) from public, anon;
revoke all on function public.hq_transition_project(uuid,text) from public, anon;
revoke all on function public.hq_assign_mission(uuid,uuid) from public, anon;
revoke all on function public.hq_transition_mission(uuid,text) from public, anon;

grant execute on function public.hq_review_idea(uuid,text,smallint,jsonb,text) to authenticated;
grant execute on function public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid) to authenticated;
grant execute on function public.hq_transition_project(uuid,text) to authenticated;
grant execute on function public.hq_assign_mission(uuid,uuid) to authenticated;
grant execute on function public.hq_transition_mission(uuid,text) to authenticated;

-- Verification after installation (run on the development branch):
-- select to_regprocedure('public.hq_review_idea(uuid,text,smallint,jsonb,text)');
-- select to_regprocedure('public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid)');
-- select to_regprocedure('public.hq_transition_project(uuid,text)');
-- select to_regprocedure('public.hq_assign_mission(uuid,uuid)');
-- select to_regprocedure('public.hq_transition_mission(uuid,text)');

       or coalesce(p_score_breakdown->>'feasibility','') !~ '^(0|[1-9]|1[0-9]|20)
    into v_org, v_current
    from public.ideas as i
   where i.id = p_idea_id
   for update;

  if not found then
    raise exception 'idea_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'inbox' and p_next_status in ('researching','scored','rejected','parked')) or
    (v_current = 'researching' and p_next_status in ('scored','rejected','parked')) or
    (v_current = 'scored' and p_next_status in ('approved','rejected','parked')) or
    (v_current = 'approved' and p_next_status in ('rejected','parked'))
  ) then
    raise exception 'invalid_idea_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  update public.ideas
     set status = p_next_status,
         score = p_score,
         score_breakdown = coalesce(p_score_breakdown, '{}'::jsonb),
         estimated_value = nullif(pg_catalog.btrim(p_estimated_value), ''),
         reviewed_at = pg_catalog.now()
   where id = p_idea_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'idea.reviewed', 'idea', p_idea_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status, 'score', p_score));

  return p_idea_id;
end;
$function$;

create or replace function public.hq_convert_idea_to_project(
  p_idea_id uuid,
  p_name text,
  p_slug text,
  p_summary text default null,
  p_priority text default 'medium',
  p_owner_agent_id uuid default null
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_status text;
  v_project uuid;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if pg_catalog.length(pg_catalog.btrim(p_name)) < 2 or pg_catalog.length(pg_catalog.btrim(p_name)) > 160 then
    raise exception 'invalid_project_name' using errcode = '22023';
  end if;
  if p_slug !~ '^[a-z0-9][a-z0-9-]{1,62}$' then
    raise exception 'invalid_project_slug' using errcode = '22023';
  end if;
  if p_priority not in ('low','medium','high','critical') then
    raise exception 'invalid_project_priority' using errcode = '22023';
  end if;

  select i.organization_id, i.status
    into v_org, v_status
    from public.ideas as i
   where i.id = p_idea_id
   for update;

  if not found then
    raise exception 'idea_not_found_or_not_visible' using errcode = 'P0002';
  end if;
  if v_status <> 'approved' then
    raise exception 'only_approved_ideas_can_be_converted' using errcode = '22023';
  end if;

  insert into public.projects
    (organization_id, name, slug, summary, priority, owner_agent_id, status, environment, created_by)
  values
    (v_org, pg_catalog.btrim(p_name), p_slug, nullif(pg_catalog.btrim(p_summary), ''),
     p_priority, p_owner_agent_id, 'backlog', 'demo', auth.uid())
  returning id into v_project;

  update public.ideas
     set status = 'converted',
         project_id = v_project,
         reviewed_at = coalesce(reviewed_at, pg_catalog.now())
   where id = p_idea_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'idea.converted', 'idea', p_idea_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('project_id', v_project, 'project_name', p_name));

  return v_project;
end;
$function$;

create or replace function public.hq_transition_project(
  p_project_id uuid,
  p_next_status text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_current text;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_next_status not in ('backlog','active','on_hold','waiting_approval','completed','archived') then
    raise exception 'invalid_project_status' using errcode = '22023';
  end if;

  select p.organization_id, p.status
    into v_org, v_current
    from public.projects as p
   where p.id = p_project_id
   for update;

  if not found then
    raise exception 'project_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'backlog' and p_next_status in ('active','on_hold','archived')) or
    (v_current = 'active' and p_next_status in ('on_hold','waiting_approval','completed')) or
    (v_current = 'on_hold' and p_next_status in ('active','archived')) or
    (v_current = 'waiting_approval' and p_next_status in ('active','on_hold','completed')) or
    (v_current = 'completed' and p_next_status = 'archived')
  ) then
    raise exception 'invalid_project_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  -- The existing projects_enforce_capacity trigger is the single source of truth.
  -- It serializes activations and enforces organization, department and agent limits.

  update public.projects
     set status = p_next_status,
         started_at = case when p_next_status = 'active' then coalesce(started_at, pg_catalog.now()) else started_at end,
         completed_at = case when p_next_status = 'completed' then pg_catalog.now() else completed_at end
   where id = p_project_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'project.status_changed', 'project', p_project_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status));

  return p_project_id;
end;
$function$;

create or replace function public.hq_assign_mission(
  p_mission_id uuid,
  p_agent_id uuid
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_status text;
  v_agent_status text;
  v_limit integer;
  v_active_count integer;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;

  select m.organization_id, m.status
    into v_org, v_status
    from public.missions as m
   where m.id = p_mission_id
   for update;

  if not found then
    raise exception 'mission_not_found_or_not_visible' using errcode = 'P0002';
  end if;
  if v_status <> 'ready' then
    raise exception 'mission_must_be_ready_before_assignment' using errcode = '22023';
  end if;

  select a.status, a.max_active_missions
    into v_agent_status, v_limit
    from public.agents as a
   where a.id = p_agent_id and a.organization_id = v_org;

  if not found then
    raise exception 'agent_not_found_in_organization' using errcode = '23503';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_agent_id::text, 0));
  if v_agent_status not in ('planned','available') then
    raise exception 'agent_not_available_for_assignment' using errcode = '22023';
  end if;

  select pg_catalog.count(*)::integer into v_active_count
    from public.missions as m
   where m.organization_id = v_org
     and m.assigned_agent_id = p_agent_id
     and m.status in ('assigned','running','review');

  if v_active_count >= coalesce(v_limit, 0) then
    raise exception 'agent_active_mission_capacity_reached' using errcode = '23514';
  end if;

  update public.missions
     set assigned_agent_id = p_agent_id,
         status = 'assigned'
   where id = p_mission_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'mission.assigned', 'mission', p_mission_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('agent_id', p_agent_id));

  return p_mission_id;
end;
$function$;

create or replace function public.hq_transition_mission(
  p_mission_id uuid,
  p_next_status text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_current text;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_next_status in ('running','review','failed') then
    raise exception 'execution_states_are_worker_managed' using errcode = '42501';
  end if;
  if p_next_status not in ('draft','ready','assigned','accepted','closed','blocked','changes_requested','cancelled') then
    raise exception 'invalid_mission_status' using errcode = '22023';
  end if;

  select m.organization_id, m.status
    into v_org, v_current
    from public.missions as m
   where m.id = p_mission_id
   for update;

  if not found then
    raise exception 'mission_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'draft' and p_next_status in ('ready','cancelled')) or
    (v_current = 'ready' and p_next_status in ('blocked','cancelled')) or
    (v_current = 'assigned' and p_next_status in ('ready','blocked','cancelled')) or
    (v_current = 'blocked' and p_next_status in ('ready','cancelled')) or
    (v_current = 'review' and p_next_status in ('accepted','changes_requested')) or
    (v_current = 'changes_requested' and p_next_status in ('ready','cancelled')) or
    (v_current = 'accepted' and p_next_status = 'closed')
  ) then
    raise exception 'invalid_mission_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  update public.missions set status = p_next_status where id = p_mission_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'mission.status_changed', 'mission', p_mission_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status));

  return p_mission_id;
end;
$function$;

revoke all on function public.hq_review_idea(uuid,text,smallint,jsonb,text) from public, anon;
revoke all on function public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid) from public, anon;
revoke all on function public.hq_transition_project(uuid,text) from public, anon;
revoke all on function public.hq_assign_mission(uuid,uuid) from public, anon;
revoke all on function public.hq_transition_mission(uuid,text) from public, anon;

grant execute on function public.hq_review_idea(uuid,text,smallint,jsonb,text) to authenticated;
grant execute on function public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid) to authenticated;
grant execute on function public.hq_transition_project(uuid,text) to authenticated;
grant execute on function public.hq_assign_mission(uuid,uuid) to authenticated;
grant execute on function public.hq_transition_mission(uuid,text) to authenticated;

-- Verification after installation (run on the development branch):
-- select to_regprocedure('public.hq_review_idea(uuid,text,smallint,jsonb,text)');
-- select to_regprocedure('public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid)');
-- select to_regprocedure('public.hq_transition_project(uuid,text)');
-- select to_regprocedure('public.hq_assign_mission(uuid,uuid)');
-- select to_regprocedure('public.hq_transition_mission(uuid,text)');

       or coalesce(p_score_breakdown->>'strategic_fit','') !~ '^(0|[1-9]|1[0-9]|20)
    into v_org, v_current
    from public.ideas as i
   where i.id = p_idea_id
   for update;

  if not found then
    raise exception 'idea_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'inbox' and p_next_status in ('researching','scored','rejected','parked')) or
    (v_current = 'researching' and p_next_status in ('scored','rejected','parked')) or
    (v_current = 'scored' and p_next_status in ('approved','rejected','parked')) or
    (v_current = 'approved' and p_next_status in ('rejected','parked'))
  ) then
    raise exception 'invalid_idea_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  update public.ideas
     set status = p_next_status,
         score = p_score,
         score_breakdown = coalesce(p_score_breakdown, '{}'::jsonb),
         estimated_value = nullif(pg_catalog.btrim(p_estimated_value), ''),
         reviewed_at = pg_catalog.now()
   where id = p_idea_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'idea.reviewed', 'idea', p_idea_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status, 'score', p_score));

  return p_idea_id;
end;
$function$;

create or replace function public.hq_convert_idea_to_project(
  p_idea_id uuid,
  p_name text,
  p_slug text,
  p_summary text default null,
  p_priority text default 'medium',
  p_owner_agent_id uuid default null
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_status text;
  v_project uuid;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if pg_catalog.length(pg_catalog.btrim(p_name)) < 2 or pg_catalog.length(pg_catalog.btrim(p_name)) > 160 then
    raise exception 'invalid_project_name' using errcode = '22023';
  end if;
  if p_slug !~ '^[a-z0-9][a-z0-9-]{1,62}$' then
    raise exception 'invalid_project_slug' using errcode = '22023';
  end if;
  if p_priority not in ('low','medium','high','critical') then
    raise exception 'invalid_project_priority' using errcode = '22023';
  end if;

  select i.organization_id, i.status
    into v_org, v_status
    from public.ideas as i
   where i.id = p_idea_id
   for update;

  if not found then
    raise exception 'idea_not_found_or_not_visible' using errcode = 'P0002';
  end if;
  if v_status <> 'approved' then
    raise exception 'only_approved_ideas_can_be_converted' using errcode = '22023';
  end if;

  insert into public.projects
    (organization_id, name, slug, summary, priority, owner_agent_id, status, environment, created_by)
  values
    (v_org, pg_catalog.btrim(p_name), p_slug, nullif(pg_catalog.btrim(p_summary), ''),
     p_priority, p_owner_agent_id, 'backlog', 'demo', auth.uid())
  returning id into v_project;

  update public.ideas
     set status = 'converted',
         project_id = v_project,
         reviewed_at = coalesce(reviewed_at, pg_catalog.now())
   where id = p_idea_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'idea.converted', 'idea', p_idea_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('project_id', v_project, 'project_name', p_name));

  return v_project;
end;
$function$;

create or replace function public.hq_transition_project(
  p_project_id uuid,
  p_next_status text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_current text;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_next_status not in ('backlog','active','on_hold','waiting_approval','completed','archived') then
    raise exception 'invalid_project_status' using errcode = '22023';
  end if;

  select p.organization_id, p.status
    into v_org, v_current
    from public.projects as p
   where p.id = p_project_id
   for update;

  if not found then
    raise exception 'project_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'backlog' and p_next_status in ('active','on_hold','archived')) or
    (v_current = 'active' and p_next_status in ('on_hold','waiting_approval','completed')) or
    (v_current = 'on_hold' and p_next_status in ('active','archived')) or
    (v_current = 'waiting_approval' and p_next_status in ('active','on_hold','completed')) or
    (v_current = 'completed' and p_next_status = 'archived')
  ) then
    raise exception 'invalid_project_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  -- The existing projects_enforce_capacity trigger is the single source of truth.
  -- It serializes activations and enforces organization, department and agent limits.

  update public.projects
     set status = p_next_status,
         started_at = case when p_next_status = 'active' then coalesce(started_at, pg_catalog.now()) else started_at end,
         completed_at = case when p_next_status = 'completed' then pg_catalog.now() else completed_at end
   where id = p_project_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'project.status_changed', 'project', p_project_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status));

  return p_project_id;
end;
$function$;

create or replace function public.hq_assign_mission(
  p_mission_id uuid,
  p_agent_id uuid
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_status text;
  v_agent_status text;
  v_limit integer;
  v_active_count integer;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;

  select m.organization_id, m.status
    into v_org, v_status
    from public.missions as m
   where m.id = p_mission_id
   for update;

  if not found then
    raise exception 'mission_not_found_or_not_visible' using errcode = 'P0002';
  end if;
  if v_status <> 'ready' then
    raise exception 'mission_must_be_ready_before_assignment' using errcode = '22023';
  end if;

  select a.status, a.max_active_missions
    into v_agent_status, v_limit
    from public.agents as a
   where a.id = p_agent_id and a.organization_id = v_org;

  if not found then
    raise exception 'agent_not_found_in_organization' using errcode = '23503';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_agent_id::text, 0));
  if v_agent_status not in ('planned','available') then
    raise exception 'agent_not_available_for_assignment' using errcode = '22023';
  end if;

  select pg_catalog.count(*)::integer into v_active_count
    from public.missions as m
   where m.organization_id = v_org
     and m.assigned_agent_id = p_agent_id
     and m.status in ('assigned','running','review');

  if v_active_count >= coalesce(v_limit, 0) then
    raise exception 'agent_active_mission_capacity_reached' using errcode = '23514';
  end if;

  update public.missions
     set assigned_agent_id = p_agent_id,
         status = 'assigned'
   where id = p_mission_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'mission.assigned', 'mission', p_mission_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('agent_id', p_agent_id));

  return p_mission_id;
end;
$function$;

create or replace function public.hq_transition_mission(
  p_mission_id uuid,
  p_next_status text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_current text;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_next_status in ('running','review','failed') then
    raise exception 'execution_states_are_worker_managed' using errcode = '42501';
  end if;
  if p_next_status not in ('draft','ready','assigned','accepted','closed','blocked','changes_requested','cancelled') then
    raise exception 'invalid_mission_status' using errcode = '22023';
  end if;

  select m.organization_id, m.status
    into v_org, v_current
    from public.missions as m
   where m.id = p_mission_id
   for update;

  if not found then
    raise exception 'mission_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'draft' and p_next_status in ('ready','cancelled')) or
    (v_current = 'ready' and p_next_status in ('blocked','cancelled')) or
    (v_current = 'assigned' and p_next_status in ('ready','blocked','cancelled')) or
    (v_current = 'blocked' and p_next_status in ('ready','cancelled')) or
    (v_current = 'review' and p_next_status in ('accepted','changes_requested')) or
    (v_current = 'changes_requested' and p_next_status in ('ready','cancelled')) or
    (v_current = 'accepted' and p_next_status = 'closed')
  ) then
    raise exception 'invalid_mission_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  update public.missions set status = p_next_status where id = p_mission_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'mission.status_changed', 'mission', p_mission_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status));

  return p_mission_id;
end;
$function$;

revoke all on function public.hq_review_idea(uuid,text,smallint,jsonb,text) from public, anon;
revoke all on function public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid) from public, anon;
revoke all on function public.hq_transition_project(uuid,text) from public, anon;
revoke all on function public.hq_assign_mission(uuid,uuid) from public, anon;
revoke all on function public.hq_transition_mission(uuid,text) from public, anon;

grant execute on function public.hq_review_idea(uuid,text,smallint,jsonb,text) to authenticated;
grant execute on function public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid) to authenticated;
grant execute on function public.hq_transition_project(uuid,text) to authenticated;
grant execute on function public.hq_assign_mission(uuid,uuid) to authenticated;
grant execute on function public.hq_transition_mission(uuid,text) to authenticated;

-- Verification after installation (run on the development branch):
-- select to_regprocedure('public.hq_review_idea(uuid,text,smallint,jsonb,text)');
-- select to_regprocedure('public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid)');
-- select to_regprocedure('public.hq_transition_project(uuid,text)');
-- select to_regprocedure('public.hq_assign_mission(uuid,uuid)');
-- select to_regprocedure('public.hq_transition_mission(uuid,text)');

       or coalesce(p_score_breakdown->>'revenue_potential','') !~ '^(0|[1-9]|1[0-9]|20)
    into v_org, v_current
    from public.ideas as i
   where i.id = p_idea_id
   for update;

  if not found then
    raise exception 'idea_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'inbox' and p_next_status in ('researching','scored','rejected','parked')) or
    (v_current = 'researching' and p_next_status in ('scored','rejected','parked')) or
    (v_current = 'scored' and p_next_status in ('approved','rejected','parked')) or
    (v_current = 'approved' and p_next_status in ('rejected','parked'))
  ) then
    raise exception 'invalid_idea_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  update public.ideas
     set status = p_next_status,
         score = p_score,
         score_breakdown = coalesce(p_score_breakdown, '{}'::jsonb),
         estimated_value = nullif(pg_catalog.btrim(p_estimated_value), ''),
         reviewed_at = pg_catalog.now()
   where id = p_idea_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'idea.reviewed', 'idea', p_idea_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status, 'score', p_score));

  return p_idea_id;
end;
$function$;

create or replace function public.hq_convert_idea_to_project(
  p_idea_id uuid,
  p_name text,
  p_slug text,
  p_summary text default null,
  p_priority text default 'medium',
  p_owner_agent_id uuid default null
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_status text;
  v_project uuid;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if pg_catalog.length(pg_catalog.btrim(p_name)) < 2 or pg_catalog.length(pg_catalog.btrim(p_name)) > 160 then
    raise exception 'invalid_project_name' using errcode = '22023';
  end if;
  if p_slug !~ '^[a-z0-9][a-z0-9-]{1,62}$' then
    raise exception 'invalid_project_slug' using errcode = '22023';
  end if;
  if p_priority not in ('low','medium','high','critical') then
    raise exception 'invalid_project_priority' using errcode = '22023';
  end if;

  select i.organization_id, i.status
    into v_org, v_status
    from public.ideas as i
   where i.id = p_idea_id
   for update;

  if not found then
    raise exception 'idea_not_found_or_not_visible' using errcode = 'P0002';
  end if;
  if v_status <> 'approved' then
    raise exception 'only_approved_ideas_can_be_converted' using errcode = '22023';
  end if;

  insert into public.projects
    (organization_id, name, slug, summary, priority, owner_agent_id, status, environment, created_by)
  values
    (v_org, pg_catalog.btrim(p_name), p_slug, nullif(pg_catalog.btrim(p_summary), ''),
     p_priority, p_owner_agent_id, 'backlog', 'demo', auth.uid())
  returning id into v_project;

  update public.ideas
     set status = 'converted',
         project_id = v_project,
         reviewed_at = coalesce(reviewed_at, pg_catalog.now())
   where id = p_idea_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'idea.converted', 'idea', p_idea_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('project_id', v_project, 'project_name', p_name));

  return v_project;
end;
$function$;

create or replace function public.hq_transition_project(
  p_project_id uuid,
  p_next_status text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_current text;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_next_status not in ('backlog','active','on_hold','waiting_approval','completed','archived') then
    raise exception 'invalid_project_status' using errcode = '22023';
  end if;

  select p.organization_id, p.status
    into v_org, v_current
    from public.projects as p
   where p.id = p_project_id
   for update;

  if not found then
    raise exception 'project_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'backlog' and p_next_status in ('active','on_hold','archived')) or
    (v_current = 'active' and p_next_status in ('on_hold','waiting_approval','completed')) or
    (v_current = 'on_hold' and p_next_status in ('active','archived')) or
    (v_current = 'waiting_approval' and p_next_status in ('active','on_hold','completed')) or
    (v_current = 'completed' and p_next_status = 'archived')
  ) then
    raise exception 'invalid_project_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  -- The existing projects_enforce_capacity trigger is the single source of truth.
  -- It serializes activations and enforces organization, department and agent limits.

  update public.projects
     set status = p_next_status,
         started_at = case when p_next_status = 'active' then coalesce(started_at, pg_catalog.now()) else started_at end,
         completed_at = case when p_next_status = 'completed' then pg_catalog.now() else completed_at end
   where id = p_project_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'project.status_changed', 'project', p_project_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status));

  return p_project_id;
end;
$function$;

create or replace function public.hq_assign_mission(
  p_mission_id uuid,
  p_agent_id uuid
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_status text;
  v_agent_status text;
  v_limit integer;
  v_active_count integer;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;

  select m.organization_id, m.status
    into v_org, v_status
    from public.missions as m
   where m.id = p_mission_id
   for update;

  if not found then
    raise exception 'mission_not_found_or_not_visible' using errcode = 'P0002';
  end if;
  if v_status <> 'ready' then
    raise exception 'mission_must_be_ready_before_assignment' using errcode = '22023';
  end if;

  select a.status, a.max_active_missions
    into v_agent_status, v_limit
    from public.agents as a
   where a.id = p_agent_id and a.organization_id = v_org;

  if not found then
    raise exception 'agent_not_found_in_organization' using errcode = '23503';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_agent_id::text, 0));
  if v_agent_status not in ('planned','available') then
    raise exception 'agent_not_available_for_assignment' using errcode = '22023';
  end if;

  select pg_catalog.count(*)::integer into v_active_count
    from public.missions as m
   where m.organization_id = v_org
     and m.assigned_agent_id = p_agent_id
     and m.status in ('assigned','running','review');

  if v_active_count >= coalesce(v_limit, 0) then
    raise exception 'agent_active_mission_capacity_reached' using errcode = '23514';
  end if;

  update public.missions
     set assigned_agent_id = p_agent_id,
         status = 'assigned'
   where id = p_mission_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'mission.assigned', 'mission', p_mission_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('agent_id', p_agent_id));

  return p_mission_id;
end;
$function$;

create or replace function public.hq_transition_mission(
  p_mission_id uuid,
  p_next_status text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_current text;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_next_status in ('running','review','failed') then
    raise exception 'execution_states_are_worker_managed' using errcode = '42501';
  end if;
  if p_next_status not in ('draft','ready','assigned','accepted','closed','blocked','changes_requested','cancelled') then
    raise exception 'invalid_mission_status' using errcode = '22023';
  end if;

  select m.organization_id, m.status
    into v_org, v_current
    from public.missions as m
   where m.id = p_mission_id
   for update;

  if not found then
    raise exception 'mission_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'draft' and p_next_status in ('ready','cancelled')) or
    (v_current = 'ready' and p_next_status in ('blocked','cancelled')) or
    (v_current = 'assigned' and p_next_status in ('ready','blocked','cancelled')) or
    (v_current = 'blocked' and p_next_status in ('ready','cancelled')) or
    (v_current = 'review' and p_next_status in ('accepted','changes_requested')) or
    (v_current = 'changes_requested' and p_next_status in ('ready','cancelled')) or
    (v_current = 'accepted' and p_next_status = 'closed')
  ) then
    raise exception 'invalid_mission_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  update public.missions set status = p_next_status where id = p_mission_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'mission.status_changed', 'mission', p_mission_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status));

  return p_mission_id;
end;
$function$;

revoke all on function public.hq_review_idea(uuid,text,smallint,jsonb,text) from public, anon;
revoke all on function public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid) from public, anon;
revoke all on function public.hq_transition_project(uuid,text) from public, anon;
revoke all on function public.hq_assign_mission(uuid,uuid) from public, anon;
revoke all on function public.hq_transition_mission(uuid,text) from public, anon;

grant execute on function public.hq_review_idea(uuid,text,smallint,jsonb,text) to authenticated;
grant execute on function public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid) to authenticated;
grant execute on function public.hq_transition_project(uuid,text) to authenticated;
grant execute on function public.hq_assign_mission(uuid,uuid) to authenticated;
grant execute on function public.hq_transition_mission(uuid,text) to authenticated;

-- Verification after installation (run on the development branch):
-- select to_regprocedure('public.hq_review_idea(uuid,text,smallint,jsonb,text)');
-- select to_regprocedure('public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid)');
-- select to_regprocedure('public.hq_transition_project(uuid,text)');
-- select to_regprocedure('public.hq_assign_mission(uuid,uuid)');
-- select to_regprocedure('public.hq_transition_mission(uuid,text)');
 then
      raise exception 'each_score_dimension_must_be_0_to_20' using errcode = '22023';
    end if;
    v_score_sum :=
      (p_score_breakdown->>'novelty')::integer +
      (p_score_breakdown->>'impact')::integer +
      (p_score_breakdown->>'feasibility')::integer +
      (p_score_breakdown->>'strategic_fit')::integer +
      (p_score_breakdown->>'revenue_potential')::integer;
    if v_score_sum <> p_score then
      raise exception 'score_must_equal_breakdown_sum' using errcode = '22023';
    end if;
  end if;

  select i.organization_id, i.status
    into v_org, v_current
    from public.ideas as i
   where i.id = p_idea_id
   for update;

  if not found then
    raise exception 'idea_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'inbox' and p_next_status in ('researching','scored','rejected','parked')) or
    (v_current = 'researching' and p_next_status in ('scored','rejected','parked')) or
    (v_current = 'scored' and p_next_status in ('approved','rejected','parked')) or
    (v_current = 'approved' and p_next_status in ('rejected','parked'))
  ) then
    raise exception 'invalid_idea_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  update public.ideas
     set status = p_next_status,
         score = p_score,
         score_breakdown = coalesce(p_score_breakdown, '{}'::jsonb),
         estimated_value = nullif(pg_catalog.btrim(p_estimated_value), ''),
         reviewed_at = pg_catalog.now()
   where id = p_idea_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'idea.reviewed', 'idea', p_idea_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status, 'score', p_score));

  return p_idea_id;
end;
$function$;

create or replace function public.hq_convert_idea_to_project(
  p_idea_id uuid,
  p_name text,
  p_slug text,
  p_summary text default null,
  p_priority text default 'medium',
  p_owner_agent_id uuid default null
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_status text;
  v_project uuid;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if pg_catalog.length(pg_catalog.btrim(p_name)) < 2 or pg_catalog.length(pg_catalog.btrim(p_name)) > 160 then
    raise exception 'invalid_project_name' using errcode = '22023';
  end if;
  if p_slug !~ '^[a-z0-9][a-z0-9-]{1,62}$' then
    raise exception 'invalid_project_slug' using errcode = '22023';
  end if;
  if p_priority not in ('low','medium','high','critical') then
    raise exception 'invalid_project_priority' using errcode = '22023';
  end if;

  select i.organization_id, i.status
    into v_org, v_status
    from public.ideas as i
   where i.id = p_idea_id
   for update;

  if not found then
    raise exception 'idea_not_found_or_not_visible' using errcode = 'P0002';
  end if;
  if v_status <> 'approved' then
    raise exception 'only_approved_ideas_can_be_converted' using errcode = '22023';
  end if;

  insert into public.projects
    (organization_id, name, slug, summary, priority, owner_agent_id, status, environment, created_by)
  values
    (v_org, pg_catalog.btrim(p_name), p_slug, nullif(pg_catalog.btrim(p_summary), ''),
     p_priority, p_owner_agent_id, 'backlog', 'demo', auth.uid())
  returning id into v_project;

  update public.ideas
     set status = 'converted',
         project_id = v_project,
         reviewed_at = coalesce(reviewed_at, pg_catalog.now())
   where id = p_idea_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'idea.converted', 'idea', p_idea_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('project_id', v_project, 'project_name', p_name));

  return v_project;
end;
$function$;

create or replace function public.hq_transition_project(
  p_project_id uuid,
  p_next_status text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_current text;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_next_status not in ('backlog','active','on_hold','waiting_approval','completed','archived') then
    raise exception 'invalid_project_status' using errcode = '22023';
  end if;

  select p.organization_id, p.status
    into v_org, v_current
    from public.projects as p
   where p.id = p_project_id
   for update;

  if not found then
    raise exception 'project_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'backlog' and p_next_status in ('active','on_hold','archived')) or
    (v_current = 'active' and p_next_status in ('on_hold','waiting_approval','completed')) or
    (v_current = 'on_hold' and p_next_status in ('active','archived')) or
    (v_current = 'waiting_approval' and p_next_status in ('active','on_hold','completed')) or
    (v_current = 'completed' and p_next_status = 'archived')
  ) then
    raise exception 'invalid_project_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  -- The existing projects_enforce_capacity trigger is the single source of truth.
  -- It serializes activations and enforces organization, department and agent limits.

  update public.projects
     set status = p_next_status,
         started_at = case when p_next_status = 'active' then coalesce(started_at, pg_catalog.now()) else started_at end,
         completed_at = case when p_next_status = 'completed' then pg_catalog.now() else completed_at end
   where id = p_project_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'project.status_changed', 'project', p_project_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status));

  return p_project_id;
end;
$function$;

create or replace function public.hq_assign_mission(
  p_mission_id uuid,
  p_agent_id uuid
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_status text;
  v_agent_status text;
  v_limit integer;
  v_active_count integer;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;

  select m.organization_id, m.status
    into v_org, v_status
    from public.missions as m
   where m.id = p_mission_id
   for update;

  if not found then
    raise exception 'mission_not_found_or_not_visible' using errcode = 'P0002';
  end if;
  if v_status <> 'ready' then
    raise exception 'mission_must_be_ready_before_assignment' using errcode = '22023';
  end if;

  select a.status, a.max_active_missions
    into v_agent_status, v_limit
    from public.agents as a
   where a.id = p_agent_id and a.organization_id = v_org;

  if not found then
    raise exception 'agent_not_found_in_organization' using errcode = '23503';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_agent_id::text, 0));
  if v_agent_status not in ('planned','available') then
    raise exception 'agent_not_available_for_assignment' using errcode = '22023';
  end if;

  select pg_catalog.count(*)::integer into v_active_count
    from public.missions as m
   where m.organization_id = v_org
     and m.assigned_agent_id = p_agent_id
     and m.status in ('assigned','running','review');

  if v_active_count >= coalesce(v_limit, 0) then
    raise exception 'agent_active_mission_capacity_reached' using errcode = '23514';
  end if;

  update public.missions
     set assigned_agent_id = p_agent_id,
         status = 'assigned'
   where id = p_mission_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'mission.assigned', 'mission', p_mission_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('agent_id', p_agent_id));

  return p_mission_id;
end;
$function$;

create or replace function public.hq_transition_mission(
  p_mission_id uuid,
  p_next_status text
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_org uuid;
  v_current text;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_next_status in ('running','review','failed') then
    raise exception 'execution_states_are_worker_managed' using errcode = '42501';
  end if;
  if p_next_status not in ('draft','ready','assigned','accepted','closed','blocked','changes_requested','cancelled') then
    raise exception 'invalid_mission_status' using errcode = '22023';
  end if;

  select m.organization_id, m.status
    into v_org, v_current
    from public.missions as m
   where m.id = p_mission_id
   for update;

  if not found then
    raise exception 'mission_not_found_or_not_visible' using errcode = 'P0002';
  end if;

  if not (
    (v_current = 'draft' and p_next_status in ('ready','cancelled')) or
    (v_current = 'ready' and p_next_status in ('blocked','cancelled')) or
    (v_current = 'assigned' and p_next_status in ('ready','blocked','cancelled')) or
    (v_current = 'blocked' and p_next_status in ('ready','cancelled')) or
    (v_current = 'review' and p_next_status in ('accepted','changes_requested')) or
    (v_current = 'changes_requested' and p_next_status in ('ready','cancelled')) or
    (v_current = 'accepted' and p_next_status = 'closed')
  ) then
    raise exception 'invalid_mission_transition: % -> %', v_current, p_next_status using errcode = '22023';
  end if;

  update public.missions set status = p_next_status where id = p_mission_id;

  insert into public.audit_events
    (organization_id, actor_user_id, action, entity_type, entity_id, risk_level, outcome, details)
  values
    (v_org, auth.uid(), 'mission.status_changed', 'mission', p_mission_id::text, 'low', 'success',
     pg_catalog.jsonb_build_object('from_status', v_current, 'to_status', p_next_status));

  return p_mission_id;
end;
$function$;

revoke all on function public.hq_review_idea(uuid,text,smallint,jsonb,text) from public, anon;
revoke all on function public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid) from public, anon;
revoke all on function public.hq_transition_project(uuid,text) from public, anon;
revoke all on function public.hq_assign_mission(uuid,uuid) from public, anon;
revoke all on function public.hq_transition_mission(uuid,text) from public, anon;

grant execute on function public.hq_review_idea(uuid,text,smallint,jsonb,text) to authenticated;
grant execute on function public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid) to authenticated;
grant execute on function public.hq_transition_project(uuid,text) to authenticated;
grant execute on function public.hq_assign_mission(uuid,uuid) to authenticated;
grant execute on function public.hq_transition_mission(uuid,text) to authenticated;

-- Verification after installation (run on the development branch):
-- select to_regprocedure('public.hq_review_idea(uuid,text,smallint,jsonb,text)');
-- select to_regprocedure('public.hq_convert_idea_to_project(uuid,text,text,text,text,uuid)');
-- select to_regprocedure('public.hq_transition_project(uuid,text)');
-- select to_regprocedure('public.hq_assign_mission(uuid,uuid)');
-- select to_regprocedure('public.hq_transition_mission(uuid,text)');
