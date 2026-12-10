-- Exploding Dogs — Fase C: opções da sala, combos especiais, tempo por turno, modo rápido
-- settings: {"especiais": bool, "tempo": 0|30|60, "rapido": bool}

-- ed_save passa a marcar a hora da última mudança (para o tempo por turno)
create or replace function public.ed_save(c text, s jsonb, d jsonb, h jsonb, di jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  s := s || jsonb_build_object('deck_count', jsonb_array_length(d), 'discard_count', jsonb_array_length(di),
                               'discard_top', di->-1, 'turn_at', now());
  update public.ed_privado set deck = d, hands = h, discard = di where room_code = c;
  update public.ed_jogadores j set cards = coalesce(jsonb_array_length(h->(j.uid::text)), 0) where room_code = c;
  update public.ed_salas set state = s, version = version + 1, updated_at = now() where code = c;
end $$;

create or replace function public.ed_opcoes(p_code text, p_settings jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; t int;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found then raise exception 'sala não existe'; end if;
  if r.host <> me then raise exception 'só o anfitrião muda as opções'; end if;
  if r.phase = 'jogo' then raise exception 'não podes mudar as opções a meio do jogo'; end if;
  t := coalesce((p_settings->>'tempo')::int, 0);
  if t not in (0, 30, 60) then t := 0; end if;
  update public.ed_salas set settings = jsonb_build_object(
      'especiais', coalesce((p_settings->>'especiais')::boolean, false),
      'tempo', t,
      'rapido', coalesce((p_settings->>'rapido')::boolean, false)),
    version = version + 1, updated_at = now() where code = p_code;
end $$;

-- ---------- ações internas (usadas pelo jogador e pelo tempo esgotado) ----------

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
                                   'boom', jsonb_build_object('who', me, 'at', now(), 'saved', true));
      s := public.ed_addlog(s, myname || ' tirou uma Bola Explosiva e desarmou-a com um Osso!' || sfx);
      perform public.ed_save(c, s, pv.deck, pv.hands, pv.discard);
      return jsonb_build_object('tirou', 'bomba', 'desarmou', true);
    end if;
    pv.discard := pv.discard || h || '["bomba"]'::jsonb;
    pv.hands := jsonb_set(pv.hands, array[me::text], '[]'::jsonb);
    update public.ed_jogadores set alive = false where room_code = c and uid = me;
    s := s || jsonb_build_object('boom', jsonb_build_object('who', me, 'at', now(), 'saved', false));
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

create or replace function public.ed_desarmar_int(c text, me uuid, p_pos int, auto boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.ed_salas; pv public.ed_privado; s jsonb; n int; d jsonb;
begin
  select * into r from public.ed_salas where code = c for update;
  if not found then raise exception 'sala não existe'; end if;
  select * into pv from public.ed_privado where room_code = c for update;
  s := r.state;
  if s->'pending'->>'type' is distinct from 'osso' or (s->'pending'->>'who')::uuid <> me then
    raise exception 'não tens nenhuma bola para esconder';
  end if;
  n := jsonb_array_length(pv.deck);
  if p_pos is null or p_pos < 0 then p_pos := floor(random() * (n + 1))::int; end if;
  if p_pos > n then p_pos := n; end if;
  select coalesce(jsonb_agg(x order by o), '[]'::jsonb) into d from (
    select x, o::numeric as o from jsonb_array_elements(pv.deck) with ordinality t(x, o)
    union all select '"bomba"'::jsonb, p_pos + 0.5) q;
  s := s || jsonb_build_object('pending', null);
  s := public.ed_addlog(s, public.ed_pname(c, me) || ' escondeu a Bola Explosiva no baralho'
                           || case when auto then ' ao acaso (tempo esgotado)' else '' end);
  s := public.ed_endturn(c, s);
  perform public.ed_save(c, s, d, pv.hands, pv.discard);
end $$;

create or replace function public.ed_dar_int(c text, me uuid, p_card text, auto boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.ed_salas; pv public.ed_privado; s jsonb; fromu uuid;
begin
  select * into r from public.ed_salas where code = c for update;
  if not found then raise exception 'sala não existe'; end if;
  select * into pv from public.ed_privado where room_code = c for update;
  s := r.state;
  if s->'pending'->>'type' is distinct from 'patinha' or (s->'pending'->>'to')::uuid <> me then
    raise exception 'ninguém te pediu uma carta';
  end if;
  fromu := (s->'pending'->>'from')::uuid;
  pv.hands := jsonb_set(pv.hands, array[me::text], public.ed_rm(coalesce(pv.hands->(me::text), '[]'::jsonb), p_card));
  pv.hands := jsonb_set(pv.hands, array[fromu::text], coalesce(pv.hands->(fromu::text), '[]'::jsonb) || jsonb_build_array(p_card));
  s := s || jsonb_build_object('pending', null);
  s := public.ed_addlog(s, public.ed_pname(c, me) || ' deu uma carta a ' || public.ed_pname(c, fromu)
                           || case when auto then ' (ao acaso, tempo esgotado)' else '' end);
  perform public.ed_save(c, s, pv.deck, pv.hands, pv.discard);
end $$;

create or replace function public.ed_escolher_int(c text, me uuid, p_card text, auto boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.ed_salas; pv public.ed_privado; s jsonb; base int; i int; idx int := null;
begin
  select * into r from public.ed_salas where code = c for update;
  if not found then raise exception 'sala não existe'; end if;
  select * into pv from public.ed_privado where room_code = c for update;
  s := r.state;
  if s->'pending'->>'type' is distinct from 'descarte' or (s->'pending'->>'who')::uuid <> me then
    raise exception 'não tens nada para escolher';
  end if;
  base := least((s->'pending'->>'base')::int, jsonb_array_length(pv.discard));
  for i in reverse base - 1..0 loop
    if pv.discard->>i = p_card then idx := i; exit; end if;
  end loop;
  if idx is null or p_card = 'bomba' then raise exception 'essa carta não está na descarte'; end if;
  pv.discard := pv.discard - idx;
  pv.hands := jsonb_set(pv.hands, array[me::text], coalesce(pv.hands->(me::text), '[]'::jsonb) || jsonb_build_array(p_card));
  s := s || jsonb_build_object('pending', null);
  s := public.ed_addlog(s, public.ed_pname(c, me) || ' foi buscar ' || public.ed_nome(p_card) || ' à descarte'
                           || case when auto then ' (tempo esgotado)' else '' end);
  perform public.ed_save(c, s, pv.deck, pv.hands, pv.discard);
end $$;

-- ---------- ações chamadas pela app ----------

create or replace function public.ed_tirar(p_code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin return public.ed_tirar_int(upper(btrim(p_code)), public.ed_uid(), false); end $$;

create or replace function public.ed_desarmar(p_code text, p_pos int) returns void
language plpgsql security definer set search_path = '' as $$
begin perform public.ed_desarmar_int(upper(btrim(p_code)), public.ed_uid(), p_pos, false); end $$;

create or replace function public.ed_dar(p_code text, p_card text) returns void
language plpgsql security definer set search_path = '' as $$
begin perform public.ed_dar_int(upper(btrim(p_code)), public.ed_uid(), p_card, false); end $$;

create or replace function public.ed_escolher(p_code text, p_card text) returns void
language plpgsql security definer set search_path = '' as $$
begin perform public.ed_escolher_int(upper(btrim(p_code)), public.ed_uid(), p_card, false); end $$;

-- Tempo esgotado: qualquer telemóvel da sala pode chamar; o servidor confirma a hora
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
  elsif p->>'type' = 'descarte' then
    base := least((p->>'base')::int, jsonb_array_length(pv.discard));
    select x into card from jsonb_array_elements_text(pv.discard) with ordinality t(x, o) where o <= base and x <> 'bomba' order by random() limit 1;
    perform public.ed_escolher_int(p_code, (p->>'who')::uuid, card, true);
  else
    cur := (s->'order'->>((s->>'turn')::int))::uuid;
    perform public.ed_tirar_int(p_code, cur, true);
  end if;
end $$;

-- ---------- jogar com combos especiais ----------

create or replace function public.ed_jogar(p_code text, p_cards jsonb, p_alvo uuid default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; pv public.ed_privado; s jsonb; cur uuid; h jsonb;
  c1 text; c2 text; myname text; tname text; msg text; esp boolean; n int; x text; base int;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found then raise exception 'sala não existe'; end if;
  select * into pv from public.ed_privado where room_code = p_code for update;
  if r.phase <> 'jogo' then raise exception 'o jogo não está a decorrer'; end if;
  esp := coalesce((r.settings->>'especiais')::boolean, false);
  s := r.state;
  cur := (s->'order'->>((s->>'turn')::int))::uuid;
  if cur <> me then raise exception 'não é a tua vez'; end if;
  if coalesce(jsonb_typeof(s->'pending'), 'null') <> 'null' then raise exception 'há uma ação por terminar'; end if;
  if jsonb_typeof(p_cards) <> 'array' then raise exception 'jogada inválida'; end if;
  n := jsonb_array_length(p_cards);
  if n not in (1, 2, 5) then raise exception 'jogada inválida'; end if;
  h := coalesce(pv.hands->(me::text), '[]'::jsonb);
  c1 := p_cards->>0; c2 := p_cards->>1;
  myname := public.ed_pname(p_code, me);
  if p_alvo is not null then
    if p_alvo = me or not exists (select 1 from public.ed_jogadores where room_code = p_code and uid = p_alvo and alive) then
      raise exception 'alvo inválido';
    end if;
    tname := public.ed_pname(p_code, p_alvo);
  end if;

  if n = 5 then
    if not esp then raise exception 'o combo de 5 cartas diferentes só existe com os combos especiais'; end if;
    if (select count(distinct v) from jsonb_array_elements_text(p_cards) v) <> 5 then raise exception 'as 5 cartas têm de ser todas diferentes'; end if;
    if p_cards ? 'bomba' then raise exception 'jogada inválida'; end if;
    base := jsonb_array_length(pv.discard);
    for x in select v from jsonb_array_elements_text(p_cards) v loop h := public.ed_rm(h, x); end loop;
    pv.discard := pv.discard || p_cards;
    s := public.ed_abrir(p_code, s, jsonb_build_object('kind', 'cinco', 'cards', p_cards, 'by', me, 'base', base),
           myname || ' jogou 5 cartas diferentes para ir buscar uma à descarte');
  elsif n = 2 then
    if c1 <> c2 then raise exception 'os pares têm de ser de cartas iguais'; end if;
    if c1 = 'bomba' then raise exception 'jogada inválida'; end if;
    if not esp and c1 not in ('r1','r2','r3','r4','r5') then raise exception 'só podes jogar pares de raças (ou liga os combos especiais)'; end if;
    if p_alvo is null then raise exception 'escolhe a quem roubar'; end if;
    h := public.ed_rm(public.ed_rm(h, c1), c2);
    pv.discard := pv.discard || jsonb_build_array(c1, c2);
    s := public.ed_abrir(p_code, s, jsonb_build_object('kind', 'par', 'cards', p_cards, 'by', me, 'alvo', p_alvo),
           myname || ' jogou um par de ' || public.ed_nome(c1) || ' para roubar a ' || tname);
  else
    if c1 in ('bomba','osso','nao','r1','r2','r3','r4','r5') then raise exception 'essa carta não se joga sozinha'; end if;
    if c1 not in ('ataque','passeio','abanar','farejar','patinha') then raise exception 'carta desconhecida'; end if;
    if c1 = 'patinha' and p_alvo is null then raise exception 'escolhe a quem pedir'; end if;
    h := public.ed_rm(h, c1);
    pv.discard := pv.discard || jsonb_build_array(c1);
    msg := myname || ' jogou ' || public.ed_nome(c1) || case when c1 = 'patinha' then ' a ' || tname else '' end;
    s := public.ed_abrir(p_code, s, jsonb_build_object('kind', 'carta', 'cards', p_cards, 'by', me,
                                                      'alvo', case when c1 = 'patinha' then p_alvo end), msg);
  end if;
  pv.hands := jsonb_set(pv.hands, array[me::text], h);
  perform public.ed_save(p_code, s, pv.deck, pv.hands, pv.discard);
  return '{}'::jsonb;
end $$;

create or replace function public.ed_trio(p_code text, p_raca text, p_alvo uuid, p_pedido text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; pv public.ed_privado; s jsonb; cur uuid; h jsonb; myname text; tname text; esp boolean;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found then raise exception 'sala não existe'; end if;
  select * into pv from public.ed_privado where room_code = p_code for update;
  if r.phase <> 'jogo' then raise exception 'o jogo não está a decorrer'; end if;
  esp := coalesce((r.settings->>'especiais')::boolean, false);
  s := r.state;
  cur := (s->'order'->>((s->>'turn')::int))::uuid;
  if cur <> me then raise exception 'não é a tua vez'; end if;
  if coalesce(jsonb_typeof(s->'pending'), 'null') <> 'null' then raise exception 'há uma ação por terminar'; end if;
  if p_raca = 'bomba' or (not esp and p_raca not in ('r1','r2','r3','r4','r5')) then
    raise exception 'o trio tem de ser de raças iguais (ou liga os combos especiais)';
  end if;
  if p_pedido not in ('bomba','osso','ataque','passeio','patinha','abanar','farejar','nao','r1','r2','r3','r4','r5') then
    raise exception 'carta pedida inválida';
  end if;
  if p_alvo is null or p_alvo = me or not exists (select 1 from public.ed_jogadores where room_code = p_code and uid = p_alvo and alive) then
    raise exception 'alvo inválido';
  end if;
  myname := public.ed_pname(p_code, me); tname := public.ed_pname(p_code, p_alvo);
  h := public.ed_rm(public.ed_rm(public.ed_rm(coalesce(pv.hands->(me::text), '[]'::jsonb), p_raca), p_raca), p_raca);
  pv.discard := pv.discard || jsonb_build_array(p_raca, p_raca, p_raca);
  pv.hands := jsonb_set(pv.hands, array[me::text], h);
  s := public.ed_abrir(p_code, s, jsonb_build_object('kind', 'trio', 'cards', jsonb_build_array(p_raca, p_raca, p_raca),
         'by', me, 'alvo', p_alvo, 'pedido', p_pedido),
         myname || ' jogou um trio de ' || public.ed_nome(p_raca) || ' e pede ' || public.ed_nome(p_pedido) || ' a ' || tname);
  perform public.ed_save(p_code, s, pv.deck, pv.hands, pv.discard);
  return '{}'::jsonb;
end $$;

-- efeito: acrescenta o combo de 5 cartas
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
        k := floor(random() * jsonb_array_length(th))::int;
        stolen := th->>k; th := th - k; h := h || jsonb_build_array(stolen);
        s := public.ed_addlog(s, myname || ' roubou uma carta a ' || tname);
        note := jsonb_build_object('tipo', 'roubou', 'carta', stolen, 'alvo', alvo);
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

create or replace function public.ed_estado(p_code text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; pv public.ed_privado;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code;
  if not found then raise exception 'sala não existe' using errcode = 'P0002'; end if;
  if not public.ed_is_member(p_code) then raise exception 'não estás nesta sala'; end if;
  select * into pv from public.ed_privado where room_code = p_code;
  return jsonb_build_object('code', r.code, 'host', r.host, 'phase', r.phase, 'version', r.version, 'state', r.state, 'me', me,
    'now', now(), 'settings', r.settings,
    'players', (select coalesce(jsonb_agg(jsonb_build_object('uid', uid, 'name', name, 'color', color, 'seat', seat, 'alive', alive, 'cards', cards)
                 order by seat nulls last, joined_at), '[]'::jsonb) from public.ed_jogadores where room_code = p_code),
    'hand', coalesce(pv.hands->(me::text), '[]'::jsonb),
    'discard', coalesce(pv.discard, '[]'::jsonb),
    'note', pv.notes->(me::text));
end $$;

create or replace function public.ed_comecar(p_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; n int; ord jsonb; d jsonb := '[]'; hs jsonb := '{}'; total int; i int; k int; u text; h jsonb; b text; m int;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found then raise exception 'sala não existe'; end if;
  if r.host <> me then raise exception 'só o anfitrião pode começar'; end if;
  if r.phase = 'jogo' then raise exception 'o jogo já está a decorrer'; end if;
  select count(*) into n from public.ed_jogadores where room_code = p_code;
  if n < 2 or n > 8 then raise exception 'são precisos 2 a 8 jogadores'; end if;
  if n = 2 then
    foreach b in array array['ataque','passeio','patinha','farejar','nao'] loop d := d || public.ed_rep(b, 3); end loop;
    d := d || public.ed_rep('abanar', 2);
    foreach b in array array['r1','r2','r3','r4','r5'] loop d := d || public.ed_rep(b, 3); end loop;
    total := 3;
  else
    m := case when n >= 6 then 2 else 0 end;
    foreach b in array array['ataque','passeio','patinha','abanar'] loop d := d || public.ed_rep(b, 4 + m); end loop;
    d := d || public.ed_rep('farejar', 5 + m) || public.ed_rep('nao', 5 + m);
    foreach b in array array['r1','r2','r3','r4','r5'] loop d := d || public.ed_rep(b, 4 + m); end loop;
    total := case when n <= 3 then n + 2 when n <= 5 then 6 else n + 2 end;
  end if;
  d := public.ed_shuffle(d);
  -- modo rápido (2 a 3 jogadores): tira-se um terço do baralho
  if n <= 3 and coalesce((r.settings->>'rapido')::boolean, false) then
    d := public.ed_top(d, jsonb_array_length(d) - jsonb_array_length(d) / 3);
  end if;
  select jsonb_agg(to_jsonb(uid::text) order by random()) into ord from public.ed_jogadores where room_code = p_code;
  for i in 0..n - 1 loop
    u := ord->>i; h := '["osso"]'::jsonb;
    for k in 1..7 loop h := h || jsonb_build_array(d->0); d := d - 0; end loop;
    hs := hs || jsonb_build_object(u, h);
    update public.ed_jogadores set seat = i, alive = true where room_code = p_code and uid = u::uuid;
  end loop;
  d := public.ed_shuffle(d || public.ed_rep('osso', total - n) || public.ed_rep('bomba', n - 1));
  insert into public.ed_privado(room_code) values (p_code) on conflict (room_code) do nothing;
  update public.ed_privado set notes = '{}'::jsonb where room_code = p_code;
  update public.ed_salas set phase = 'jogo' where code = p_code;
  perform public.ed_save(p_code, jsonb_build_object('order', ord, 'turn', floor(random() * n)::int, 'turns', 1,
    'pending', null, 'winner', null, 'boom', null, 'last', null,
    'game', coalesce((r.state->>'game')::int, 0) + 1,
    'log', jsonb_build_array('O jogo começou! Boa sorte.')), d, hs, '[]'::jsonb);
end $$;

revoke execute on function public.ed_tirar_int(text, uuid, boolean), public.ed_desarmar_int(text, uuid, int, boolean),
  public.ed_dar_int(text, uuid, text, boolean), public.ed_escolher_int(text, uuid, text, boolean)
  from public, anon, authenticated;
revoke execute on function public.ed_opcoes(text, jsonb), public.ed_escolher(text, text), public.ed_tempo(text) from public, anon;
grant execute on function public.ed_opcoes(text, jsonb), public.ed_escolher(text, text), public.ed_tempo(text) to authenticated;
