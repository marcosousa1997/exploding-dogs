create or replace function public.ed_efeito(c text, s jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare pv public.ed_privado; a jsonb := s->'pending'->'action'; me uuid; alvo uuid; card text; kind text;
  h jsonb; th jsonb; k int; stolen text; nt int; myname text; tname text; pedido text; note jsonb := null;
begin
  select * into pv from public.ed_privado where room_code = c for update;
  s := s || jsonb_build_object('pending', null);
  kind := a->>'kind'; me := (a->>'by')::uuid; alvo := (a->>'alvo')::uuid; card := a->'cards'->>0;
  myname := public.ed_pname(c, me); tname := public.ed_pname(c, alvo);
  h := coalesce(pv.hands->(me::text), '[]'::jsonb);

  if kind = 'cinco' then
    if exists (select 1 from jsonb_array_elements_text(pv.discard) with ordinality t(x, o) where o <= (a->>'base')::int and x <> 'bomba') then
      s := s || jsonb_build_object('pending', jsonb_build_object('type', 'descarte', 'who', me, 'base', (a->>'base')::int));
    else
      s := public.ed_addlog(s, 'A descarte não tinha nada para ir buscar');
    end if;
  elsif kind = 'par' or kind = 'trio' then
    th := coalesce(pv.hands->(alvo::text), '[]'::jsonb);
    if kind = 'par' then
      if jsonb_array_length(th) = 0 then
        s := public.ed_addlog(s, tname || ' não tinha cartas para roubar');
        note := jsonb_build_object('tipo', 'roubou', 'carta', null, 'alvo', alvo);
      else
        -- quem roubou escolhe uma das cartas viradas para baixo
        s := s || jsonb_build_object('pending', jsonb_build_object('type', 'roubar', 'who', me, 'alvo', alvo, 'n', jsonb_array_length(th)));
      end if;
    else
      pedido := a->>'pedido';
      if th ? pedido then
        th := public.ed_rm(th, pedido); h := h || jsonb_build_array(pedido);
        s := public.ed_addlog(s, tname || ' tinha ' || public.ed_nome(pedido) || ' e teve de o dar a ' || myname);
        note := jsonb_build_object('tipo', 'trio', 'carta', pedido, 'alvo', alvo);
      else
        s := public.ed_addlog(s, tname || ' não tinha ' || public.ed_nome(pedido));
        note := jsonb_build_object('tipo', 'trio', 'carta', null, 'pedido', pedido, 'alvo', alvo);
      end if;
    end if;
    pv.hands := jsonb_set(pv.hands, array[alvo::text], th);
    pv.hands := jsonb_set(pv.hands, array[me::text], h);
  elsif card = 'ataque' then
    nt := case when coalesce((s->>'turns')::int, 1) > 1 then (s->>'turns')::int + 2 else 2 end;
    s := public.ed_next(c, s) || jsonb_build_object('turns', nt);
    s := public.ed_addlog(s, public.ed_pname(c, (s->'order'->>((s->>'turn')::int))::uuid) || ' tem de jogar ' || nt || ' turnos');
  elsif card = 'passeio' then
    s := public.ed_addlog(s, myname || ' saltou o turno');
    s := public.ed_endturn(c, s);
  elsif card = 'abanar' then
    pv.deck := public.ed_shuffle(pv.deck);
    s := public.ed_addlog(s, 'O monte foi baralhado');
  elsif card = 'farejar' then
    note := jsonb_build_object('tipo', 'farejar', 'cartas', public.ed_top(pv.deck, 3));
  elsif card = 'patinha' then
    if jsonb_array_length(coalesce(pv.hands->(alvo::text), '[]'::jsonb)) = 0 then
      s := public.ed_addlog(s, tname || ' não tinha cartas para dar');
    else
      s := s || jsonb_build_object('pending', jsonb_build_object('type', 'patinha', 'from', me, 'to', alvo));
    end if;
  end if;

  if note is not null then
    update public.ed_privado set notes = jsonb_set(notes, array[me::text], note || jsonb_build_object('id', gen_random_uuid()))
      where room_code = c;
  end if;
  perform public.ed_save(c, s, pv.deck, pv.hands, pv.discard);
end $$;

-- escolher a carta (virada para baixo) a roubar
create or replace function public.ed_roubar_int(c text, me uuid, p_pos int, auto boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.ed_salas; pv public.ed_privado; s jsonb; alvo uuid; th jsonb; h jsonb; k int; stolen text; myname text; tname text;
begin
  select * into r from public.ed_salas where code = c for update;
  if not found then raise exception 'sala não existe'; end if;
  select * into pv from public.ed_privado where room_code = c for update;
  s := r.state;
  if s->'pending'->>'type' is distinct from 'roubar' or (s->'pending'->>'who')::uuid <> me then
    raise exception 'não há nada para roubar';
  end if;
  alvo := (s->'pending'->>'alvo')::uuid;
  myname := public.ed_pname(c, me); tname := public.ed_pname(c, alvo);
  -- as cartas do alvo estão viradas para baixo e baralhadas: a posição não revela nada
  th := public.ed_shuffle(coalesce(pv.hands->(alvo::text), '[]'::jsonb));
  h := coalesce(pv.hands->(me::text), '[]'::jsonb);
  s := s || jsonb_build_object('pending', null);
  if jsonb_array_length(th) = 0 then
    s := public.ed_addlog(s, tname || ' já não tinha cartas para roubar');
  else
    k := greatest(0, least(coalesce(p_pos, 0), jsonb_array_length(th) - 1));
    stolen := th->>k; th := th - k; h := h || jsonb_build_array(stolen);
    pv.hands := jsonb_set(pv.hands, array[alvo::text], th);
    pv.hands := jsonb_set(pv.hands, array[me::text], h);
    s := public.ed_addlog(s, myname || ' roubou uma carta a ' || tname || case when auto then ' (ao acaso, tempo esgotado)' else '' end);
    update public.ed_privado set notes = notes
      || jsonb_build_object(me::text, jsonb_build_object('tipo', 'roubou', 'carta', stolen, 'alvo', alvo, 'id', gen_random_uuid()))
      where room_code = c;
  end if;
  perform public.ed_save(c, s, pv.deck, pv.hands, pv.discard);
end $$;

create or replace function public.ed_roubar(p_code text, p_pos int) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.ed_roubar_int(upper(btrim(p_code)), public.ed_uid(), p_pos, false);
end $$;

revoke execute on function public.ed_roubar_int(text, uuid, int, boolean) from public, anon, authenticated;
revoke execute on function public.ed_efeito(text, jsonb) from public, anon, authenticated;
revoke execute on function public.ed_roubar(text, int) from public, anon;
grant execute on function public.ed_roubar(text, int) to authenticated;

-- tempo esgotado também escolhe a carta a roubar
create or replace function public.ed_tempo(p_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.ed_salas; pv public.ed_privado; s jsonb; t int; p jsonb; card text; cur uuid; base int;
begin
  p_code := upper(btrim(p_code));
  if not public.ed_is_member(p_code) then raise exception 'não estás nesta sala'; end if;
  select * into r from public.ed_salas where code = p_code for update;
  if not found or r.phase <> 'jogo' then return; end if;
  t := coalesce((r.settings->>'tempo')::int, 0);
  if t <= 0 then return; end if;
  s := r.state; p := s->'pending';
  if now() < (s->>'turn_at')::timestamptz + make_interval(secs => t) then return; end if;
  select * into pv from public.ed_privado where room_code = p_code;
  if p->>'type' = 'nao' then
    return;
  elsif p->>'type' = 'osso' then
    perform public.ed_desarmar_int(p_code, (p->>'who')::uuid, -1, true);
  elsif p->>'type' = 'patinha' then
    select x into card from jsonb_array_elements_text(pv.hands->(p->>'to')) x order by random() limit 1;
    if card is not null then perform public.ed_dar_int(p_code, (p->>'to')::uuid, card, true); end if;
  elsif p->>'type' = 'roubar' then
    perform public.ed_roubar_int(p_code, (p->>'who')::uuid, 0, true);
  elsif p->>'type' = 'descarte' then
    base := least((p->>'base')::int, jsonb_array_length(pv.discard));
    select x into card from jsonb_array_elements_text(pv.discard) with ordinality t(x, o) where o <= base and x <> 'bomba' order by random() limit 1;
    perform public.ed_escolher_int(p_code, (p->>'who')::uuid, card, true);
  else
    cur := (s->'order'->>((s->>'turn')::int))::uuid;
    perform public.ed_tirar_int(p_code, cur, true);
  end if;
end $$;
