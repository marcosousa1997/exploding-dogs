-- Exploding Dogs — Fase A: ações do jogo (jogar, tirar, desarmar, dar carta)

create or replace function public.ed_jogar(p_code text, p_cards jsonb, p_alvo uuid default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; pv public.ed_privado; s jsonb; cur uuid; h jsonb; th jsonb;
  c1 text; c2 text; nt int; res jsonb := '{}'; k int; stolen text; myname text; tname text;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found then raise exception 'sala não existe'; end if;
  select * into pv from public.ed_privado where room_code = p_code for update;
  if r.phase <> 'jogo' then raise exception 'o jogo não está a decorrer'; end if;
  s := r.state;
  cur := (s->'order'->>((s->>'turn')::int))::uuid;
  if cur <> me then raise exception 'não é a tua vez'; end if;
  if coalesce(jsonb_typeof(s->'pending'), 'null') <> 'null' then raise exception 'há uma ação por terminar'; end if;
  if jsonb_typeof(p_cards) <> 'array' or jsonb_array_length(p_cards) not in (1, 2) then raise exception 'jogada inválida'; end if;
  h := coalesce(pv.hands->(me::text), '[]'::jsonb);
  c1 := p_cards->>0; c2 := p_cards->>1;
  myname := public.ed_pname(p_code, me);
  if p_alvo is not null then
    if p_alvo = me or not exists (select 1 from public.ed_jogadores where room_code = p_code and uid = p_alvo and alive) then
      raise exception 'alvo inválido';
    end if;
    tname := public.ed_pname(p_code, p_alvo);
  end if;

  if c2 is not null then
    -- par de raças iguais: rouba uma carta ao acaso
    if c1 <> c2 or c1 not in ('r1','r2','r3','r4','r5') then raise exception 'só podes jogar pares de raças iguais'; end if;
    if p_alvo is null then raise exception 'escolhe a quem roubar'; end if;
    h := public.ed_rm(public.ed_rm(h, c1), c2);
    pv.discard := pv.discard || jsonb_build_array(c1, c2);
    th := coalesce(pv.hands->(p_alvo::text), '[]'::jsonb);
    if jsonb_array_length(th) = 0 then
      s := public.ed_addlog(s, myname || ' jogou um par de ' || public.ed_nome(c1) || ', mas ' || tname || ' não tinha cartas');
    else
      k := floor(random() * jsonb_array_length(th))::int;
      stolen := th->>k; th := th - k; h := h || jsonb_build_array(stolen);
      pv.hands := jsonb_set(pv.hands, array[p_alvo::text], th);
      res := jsonb_build_object('roubou', stolen);
      s := public.ed_addlog(s, myname || ' jogou um par de ' || public.ed_nome(c1) || ' e roubou uma carta a ' || tname);
    end if;
    pv.hands := jsonb_set(pv.hands, array[me::text], h);
    s := s || jsonb_build_object('last', jsonb_build_object('card', c1, 'by', me, 'at', now(), 'n', 2));
  else
    if c1 in ('bomba','osso','nao','r1','r2','r3','r4','r5') then raise exception 'essa carta não se joga sozinha'; end if;
    h := public.ed_rm(h, c1);
    pv.discard := pv.discard || jsonb_build_array(c1);
    pv.hands := jsonb_set(pv.hands, array[me::text], h);
    s := s || jsonb_build_object('last', jsonb_build_object('card', c1, 'by', me, 'at', now(), 'n', 1));
    if c1 = 'ataque' then
      nt := case when coalesce((s->>'turns')::int, 1) > 1 then (s->>'turns')::int + 2 else 2 end;
      s := public.ed_next(p_code, s) || jsonb_build_object('turns', nt);
      s := public.ed_addlog(s, myname || ' atacou! ' ||
        public.ed_pname(p_code, (s->'order'->>((s->>'turn')::int))::uuid) || ' tem de jogar ' || nt || ' turnos');
    elsif c1 = 'passeio' then
      s := public.ed_addlog(s, myname || ' foi dar um passeio e saltou o turno');
      s := public.ed_endturn(p_code, s);
    elsif c1 = 'abanar' then
      pv.deck := public.ed_shuffle(pv.deck);
      s := public.ed_addlog(s, myname || ' abanou o canil e baralhou o monte');
    elsif c1 = 'farejar' then
      res := jsonb_build_object('farejar', public.ed_top(pv.deck, 3));
      s := public.ed_addlog(s, myname || ' farejou as cartas de cima');
    elsif c1 = 'patinha' then
      if p_alvo is null then raise exception 'escolhe a quem pedir'; end if;
      if jsonb_array_length(coalesce(pv.hands->(p_alvo::text), '[]'::jsonb)) = 0 then
        s := public.ed_addlog(s, myname || ' pediu patinha a ' || tname || ', mas não tinha cartas');
      else
        s := s || jsonb_build_object('pending', jsonb_build_object('type', 'patinha', 'from', me, 'to', p_alvo));
        s := public.ed_addlog(s, myname || ' pediu patinha a ' || tname);
      end if;
    else
      raise exception 'carta desconhecida';
    end if;
  end if;
  perform public.ed_save(p_code, s, pv.deck, pv.hands, pv.discard);
  return res;
end $$;

create or replace function public.ed_tirar(p_code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; pv public.ed_privado; s jsonb; cur uuid; h jsonb;
  card text; myname text; alive_n int; w uuid;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found then raise exception 'sala não existe'; end if;
  select * into pv from public.ed_privado where room_code = p_code for update;
  if r.phase <> 'jogo' then raise exception 'o jogo não está a decorrer'; end if;
  s := r.state;
  cur := (s->'order'->>((s->>'turn')::int))::uuid;
  if cur <> me then raise exception 'não é a tua vez'; end if;
  if coalesce(jsonb_typeof(s->'pending'), 'null') <> 'null' then raise exception 'há uma ação por terminar'; end if;
  if jsonb_array_length(pv.deck) = 0 then raise exception 'o baralho acabou'; end if;
  card := pv.deck->>0; pv.deck := pv.deck - 0;
  h := coalesce(pv.hands->(me::text), '[]'::jsonb);
  myname := public.ed_pname(p_code, me);

  if card = 'bomba' then
    if h ? 'osso' then
      h := public.ed_rm(h, 'osso');
      pv.discard := pv.discard || '["osso"]'::jsonb;
      pv.hands := jsonb_set(pv.hands, array[me::text], h);
      s := s || jsonb_build_object('pending', jsonb_build_object('type', 'osso', 'who', me),
                                   'boom', jsonb_build_object('who', me, 'at', now(), 'saved', true));
      s := public.ed_addlog(s, myname || ' tirou uma Bola Explosiva e desarmou-a com um Osso!');
      perform public.ed_save(p_code, s, pv.deck, pv.hands, pv.discard);
      return jsonb_build_object('tirou', 'bomba', 'desarmou', true);
    end if;
    pv.discard := pv.discard || h || '["bomba"]'::jsonb;
    pv.hands := jsonb_set(pv.hands, array[me::text], '[]'::jsonb);
    update public.ed_jogadores set alive = false where room_code = p_code and uid = me;
    s := s || jsonb_build_object('boom', jsonb_build_object('who', me, 'at', now(), 'saved', false));
    s := public.ed_addlog(s, myname || ' explodiu!');
    select count(*) into alive_n from public.ed_jogadores where room_code = p_code and alive;
    if alive_n <= 1 then
      select uid into w from public.ed_jogadores where room_code = p_code and alive limit 1;
      s := s || jsonb_build_object('winner', w, 'turns', 0);
      s := public.ed_addlog(s, coalesce(public.ed_pname(p_code, w), '?') || ' ganhou!');
      update public.ed_salas set phase = 'fim' where code = p_code;
    else
      s := public.ed_next(p_code, s);
    end if;
    perform public.ed_save(p_code, s, pv.deck, pv.hands, pv.discard);
    return jsonb_build_object('tirou', 'bomba', 'explodiu', true);
  end if;

  h := h || jsonb_build_array(card);
  pv.hands := jsonb_set(pv.hands, array[me::text], h);
  s := public.ed_addlog(s, myname || ' tirou uma carta');
  s := public.ed_endturn(p_code, s);
  perform public.ed_save(p_code, s, pv.deck, pv.hands, pv.discard);
  return jsonb_build_object('tirou', card);
end $$;

create or replace function public.ed_desarmar(p_code text, p_pos int) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; pv public.ed_privado; s jsonb; n int; d jsonb;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found then raise exception 'sala não existe'; end if;
  select * into pv from public.ed_privado where room_code = p_code for update;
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
  s := public.ed_addlog(s, public.ed_pname(p_code, me) || ' escondeu a Bola Explosiva no baralho');
  s := public.ed_endturn(p_code, s);
  perform public.ed_save(p_code, s, d, pv.hands, pv.discard);
end $$;

create or replace function public.ed_dar(p_code text, p_card text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; pv public.ed_privado; s jsonb; fromu uuid;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found then raise exception 'sala não existe'; end if;
  select * into pv from public.ed_privado where room_code = p_code for update;
  s := r.state;
  if s->'pending'->>'type' is distinct from 'patinha' or (s->'pending'->>'to')::uuid <> me then
    raise exception 'ninguém te pediu uma carta';
  end if;
  fromu := (s->'pending'->>'from')::uuid;
  pv.hands := jsonb_set(pv.hands, array[me::text], public.ed_rm(coalesce(pv.hands->(me::text), '[]'::jsonb), p_card));
  pv.hands := jsonb_set(pv.hands, array[fromu::text], coalesce(pv.hands->(fromu::text), '[]'::jsonb) || jsonb_build_array(p_card));
  s := s || jsonb_build_object('pending', null);
  s := public.ed_addlog(s, public.ed_pname(p_code, me) || ' deu uma carta a ' || public.ed_pname(p_code, fromu));
  perform public.ed_save(p_code, s, pv.deck, pv.hands, pv.discard);
end $$;

revoke execute on function public.ed_jogar(text, jsonb, uuid), public.ed_tirar(text), public.ed_desarmar(text, int), public.ed_dar(text, text) from public, anon;
grant execute on function public.ed_jogar(text, jsonb, uuid), public.ed_tirar(text), public.ed_desarmar(text, int), public.ed_dar(text, text) to authenticated;
