-- Exploding Dogs — Fase D: ordem das explosões e estatísticas para o ecrã final

create or replace function public.ed_tirar_int(c text, me uuid, auto boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r public.ed_salas; pv public.ed_privado; s jsonb; cur uuid; h jsonb; card text; myname text; alive_n int; w uuid;
  sfx text := case when auto then ' (tempo esgotado)' else '' end;
begin
  select * into r from public.ed_salas where code = c for update;
  if not found then raise exception 'sala não existe'; end if;
  select * into pv from public.ed_privado where room_code = c for update;
  if r.phase <> 'jogo' then raise exception 'o jogo não está a decorrer'; end if;
  s := r.state;
  cur := (s->'order'->>((s->>'turn')::int))::uuid;
  if cur <> me then raise exception 'não é a tua vez'; end if;
  if coalesce(jsonb_typeof(s->'pending'), 'null') <> 'null' then raise exception 'há uma ação por terminar'; end if;
  if jsonb_array_length(pv.deck) = 0 then raise exception 'o baralho acabou'; end if;
  card := pv.deck->>0; pv.deck := pv.deck - 0;
  h := coalesce(pv.hands->(me::text), '[]'::jsonb);
  myname := public.ed_pname(c, me);
  if card = 'bomba' then
    if h ? 'osso' then
      h := public.ed_rm(h, 'osso');
      pv.discard := pv.discard || '["osso"]'::jsonb;
      pv.hands := jsonb_set(pv.hands, array[me::text], h);
      s := s || jsonb_build_object('pending', jsonb_build_object('type', 'osso', 'who', me),
                                   'boom', jsonb_build_object('who', me, 'at', now(), 'saved', true),
                                   'st_desarmes', coalesce((s->>'st_desarmes')::int, 0) + 1);
      s := public.ed_addlog(s, myname || ' tirou uma Bola Explosiva e desarmou-a com um Osso!' || sfx);
      perform public.ed_save(c, s, pv.deck, pv.hands, pv.discard);
      return jsonb_build_object('tirou', 'bomba', 'desarmou', true);
    end if;
    pv.discard := pv.discard || h || '["bomba"]'::jsonb;
    pv.hands := jsonb_set(pv.hands, array[me::text], '[]'::jsonb);
    update public.ed_jogadores set alive = false where room_code = c and uid = me;
    s := s || jsonb_build_object('boom', jsonb_build_object('who', me, 'at', now(), 'saved', false),
                                 'out', coalesce(s->'out', '[]'::jsonb) || jsonb_build_array(me::text));
    s := public.ed_addlog(s, myname || ' explodiu!' || sfx);
    select count(*) into alive_n from public.ed_jogadores where room_code = c and alive;
    if alive_n <= 1 then
      select uid into w from public.ed_jogadores where room_code = c and alive limit 1;
      s := s || jsonb_build_object('winner', w, 'turns', 0);
      s := public.ed_addlog(s, coalesce(public.ed_pname(c, w), '?') || ' ganhou!');
      update public.ed_salas set phase = 'fim' where code = c;
    else
      s := public.ed_next(c, s);
    end if;
    perform public.ed_save(c, s, pv.deck, pv.hands, pv.discard);
    return jsonb_build_object('tirou', 'bomba', 'explodiu', true);
  end if;
  h := h || jsonb_build_array(card);
  pv.hands := jsonb_set(pv.hands, array[me::text], h);
  s := public.ed_addlog(s, myname || ' tirou uma carta' || sfx);
  s := public.ed_endturn(c, s);
  perform public.ed_save(c, s, pv.deck, pv.hands, pv.discard);
  return jsonb_build_object('tirou', card);
end $$;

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
         'deadline', now() + interval '6 seconds'));
  s := public.ed_addlog(s, public.ed_pname(p_code, me) || case when n = 1 then ' ladrou: Não!' else ' ladrou outra vez: Não ao Não!' end);
  perform public.ed_save(p_code, s, pv.deck, pv.hands, pv.discard);
end $$;
