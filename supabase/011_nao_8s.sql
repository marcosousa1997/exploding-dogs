-- Janela do Ladrar Não passa de 6 para 8 segundos
create or replace function public.ed_abrir(c text, s jsonb, a jsonb, msg text) returns jsonb
language sql stable set search_path = '' as $$
  select public.ed_addlog(s || jsonb_build_object(
    'pending', jsonb_build_object('type', 'nao', 'action', a, 'nopes', 0, 'last', a->'by', 'passes', '[]'::jsonb,
                                  'deadline', now() + interval '8 seconds'),
    'last', jsonb_build_object('card', a->'cards'->>0, 'by', a->'by', 'at', now(), 'n', jsonb_array_length(a->'cards'))), msg);
$$;

create or replace function public.ed_ladrar(p_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; pv public.ed_privado; s jsonb; h jsonb; n int;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found then raise exception 'sala não existe'; end if;
  select * into pv from public.ed_privado where room_code = p_code for update;
  s := r.state;
  if s->'pending'->>'type' is distinct from 'nao' then raise exception 'não há nada para cancelar'; end if;
  if now() >= (s->'pending'->>'deadline')::timestamptz then raise exception 'já passou o tempo'; end if;
  if not exists (select 1 from public.ed_jogadores where room_code = p_code and uid = me and alive) then raise exception 'já explodiste'; end if;
  if (s->'pending'->>'last')::uuid = me then raise exception 'não podes ladrar ao teu próprio Não'; end if;
  h := public.ed_rm(coalesce(pv.hands->(me::text), '[]'::jsonb), 'nao');
  pv.hands := jsonb_set(pv.hands, array[me::text], h);
  pv.discard := pv.discard || '["nao"]'::jsonb;
  n := (s->'pending'->>'nopes')::int + 1;
  s := s || jsonb_build_object('st_naos', coalesce((s->>'st_naos')::int, 0) + 1);
  s := jsonb_set(s, '{pending}', (s->'pending') || jsonb_build_object('nopes', n, 'last', me, 'passes', '[]'::jsonb,
         'deadline', now() + interval '8 seconds'));
  s := public.ed_addlog(s, public.ed_pname(p_code, me) || case when n = 1 then ' ladrou: Não!' else ' ladrou outra vez: Não ao Não!' end);
  perform public.ed_save(p_code, s, pv.deck, pv.hands, pv.discard);
end $$;
