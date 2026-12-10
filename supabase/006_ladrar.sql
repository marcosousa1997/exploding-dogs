-- Exploding Dogs — Fase B: Ladrar Não com janela de 6 segundos
-- Jogar uma carta (ou par/trio) abre uma janela; o efeito só acontece quando a janela fecha.
-- Resultados privados (Farejar, roubo, trio) ficam em ed_privado.notes, lidos só pelo próprio via ed_estado.

alter table public.ed_privado add column if not exists notes jsonb not null default '{}';

-- Aplica o efeito da ação pendente (sem Não, ou com nº par de Nãos)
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

  if kind = 'par' or kind = 'trio' then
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

-- Fecha a janela: nº ímpar de Nãos cancela, par aplica
create or replace function public.ed_fechar(c text, s jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare pv public.ed_privado;
begin
  if ((s->'pending'->>'nopes')::int) % 2 = 1 then
    select * into pv from public.ed_privado where room_code = c for update;
    s := public.ed_addlog(s || jsonb_build_object('pending', null),
      'A jogada de ' || public.ed_pname(c, (s->'pending'->'action'->>'by')::uuid) || ' foi cancelada');
    perform public.ed_save(c, s, pv.deck, pv.hands, pv.discard);
  else
    perform public.ed_efeito(c, s);
  end if;
end $$;

-- Abre a janela do Ladrar Não depois de jogar
create or replace function public.ed_abrir(c text, s jsonb, a jsonb, msg text) returns jsonb
language sql stable set search_path = '' as $$
  select public.ed_addlog(s || jsonb_build_object(
    'pending', jsonb_build_object('type', 'nao', 'action', a, 'nopes', 0, 'last', a->'by', 'passes', '[]'::jsonb,
                                  'deadline', now() + interval '6 seconds'),
    'last', jsonb_build_object('card', a->'cards'->>0, 'by', a->'by', 'at', now(), 'n', jsonb_array_length(a->'cards'))), msg);
$$;

create or replace function public.ed_jogar(p_code text, p_cards jsonb, p_alvo uuid default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; pv public.ed_privado; s jsonb; cur uuid; h jsonb;
  c1 text; c2 text; myname text; tname text; msg text;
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
    if c1 <> c2 or c1 not in ('r1','r2','r3','r4','r5') then raise exception 'só podes jogar pares de raças iguais'; end if;
    if p_alvo is null then raise exception 'escolhe a quem roubar'; end if;
    h := public.ed_rm(public.ed_rm(h, c1), c2);
    pv.discard := pv.discard || jsonb_build_array(c1, c2);
    msg := myname || ' jogou um par de ' || public.ed_nome(c1) || ' para roubar a ' || tname;
    s := public.ed_abrir(p_code, s, jsonb_build_object('kind', 'par', 'cards', p_cards, 'by', me, 'alvo', p_alvo), msg);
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
declare me uuid := public.ed_uid(); r public.ed_salas; pv public.ed_privado; s jsonb; cur uuid; h jsonb; myname text; tname text;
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
  if p_raca not in ('r1','r2','r3','r4','r5') then raise exception 'o trio tem de ser de raças iguais'; end if;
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
         myname || ' jogou um trio e pede ' || public.ed_nome(p_pedido) || ' a ' || tname);
  perform public.ed_save(p_code, s, pv.deck, pv.hands, pv.discard);
  return '{}'::jsonb;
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
  s := jsonb_set(s, '{pending}', (s->'pending') || jsonb_build_object('nopes', n, 'last', me, 'passes', '[]'::jsonb,
         'deadline', now() + interval '6 seconds'));
  s := public.ed_addlog(s, public.ed_pname(p_code, me) || case when n = 1 then ' ladrou: Não!' else ' ladrou outra vez: Não ao Não!' end);
  perform public.ed_save(p_code, s, pv.deck, pv.hands, pv.discard);
end $$;

create or replace function public.ed_passar(p_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; pv public.ed_privado; s jsonb; faltam int;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found then raise exception 'sala não existe'; end if;
  s := r.state;
  if s->'pending'->>'type' is distinct from 'nao' then return; end if;
  if (s->'pending'->'passes') ? (me::text) or (s->'pending'->>'last')::uuid = me then return; end if;
  s := jsonb_set(s, '{pending,passes}', (s->'pending'->'passes') || jsonb_build_array(me::text));
  select count(*) into faltam from public.ed_jogadores j where j.room_code = p_code and j.alive
    and j.uid <> (s->'pending'->>'last')::uuid and not ((s->'pending'->'passes') ? (j.uid::text));
  if faltam = 0 then
    perform public.ed_fechar(p_code, s);
  else
    select * into pv from public.ed_privado where room_code = p_code;
    perform public.ed_save(p_code, s, pv.deck, pv.hands, pv.discard);
  end if;
end $$;

create or replace function public.ed_resolver(p_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.ed_salas;
begin
  p_code := upper(btrim(p_code));
  if not public.ed_is_member(p_code) then raise exception 'não estás nesta sala'; end if;
  select * into r from public.ed_salas where code = p_code for update;
  if not found then return; end if;
  if r.state->'pending'->>'type' = 'nao' and now() >= (r.state->'pending'->>'deadline')::timestamptz then
    perform public.ed_fechar(p_code, r.state);
  end if;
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
    'now', now(),
    'players', (select coalesce(jsonb_agg(jsonb_build_object('uid', uid, 'name', name, 'color', color, 'seat', seat, 'alive', alive, 'cards', cards)
                 order by seat nulls last, joined_at), '[]'::jsonb) from public.ed_jogadores where room_code = p_code),
    'hand', coalesce(pv.hands->(me::text), '[]'::jsonb),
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
  d := public.ed_shuffle(d);  -- Ossos extra só entram depois de dar as cartas: todos começam com 1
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

revoke execute on function public.ed_efeito(text, jsonb), public.ed_fechar(text, jsonb), public.ed_abrir(text, jsonb, jsonb, text)
  from public, anon, authenticated;
revoke execute on function public.ed_ladrar(text), public.ed_passar(text), public.ed_resolver(text) from public, anon;
grant execute on function public.ed_ladrar(text), public.ed_passar(text), public.ed_resolver(text) to authenticated;
