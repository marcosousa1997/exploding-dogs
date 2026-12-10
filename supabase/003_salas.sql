-- Exploding Dogs — Fase A: salas (criar, entrar, sair, estado, começar)

create or replace function public.ed_criar(p_name text, p_color int) returns text
language plpgsql security definer set search_path = '' as $$
declare u uuid := public.ed_uid(); c text; alpha text := 'ABCDEFGHJKMNPQRSTUVWXYZ'; i int;
begin
  p_name := left(btrim(coalesce(p_name, '')), 20);
  if p_name = '' then raise exception 'nome em falta'; end if;
  delete from public.ed_salas where updated_at < now() - interval '24 hours';
  loop
    c := '';
    for i in 1..4 loop c := c || substr(alpha, 1 + floor(random() * length(alpha))::int, 1); end loop;
    exit when not exists (select 1 from public.ed_salas where code = c);
  end loop;
  insert into public.ed_salas(code, host) values (c, u);
  insert into public.ed_privado(room_code) values (c);
  insert into public.ed_jogadores(room_code, uid, name, color) values (c, u, p_name, coalesce(p_color, 0));
  return c;
end $$;

create or replace function public.ed_entrar(p_code text, p_name text, p_color int) returns text
language plpgsql security definer set search_path = '' as $$
declare u uuid := public.ed_uid(); r public.ed_salas; cnt int;
begin
  p_code := upper(btrim(p_code)); p_name := left(btrim(coalesce(p_name, '')), 20);
  select * into r from public.ed_salas where code = p_code for update;
  if not found then raise exception 'sala não existe' using errcode = 'P0002'; end if;
  if exists (select 1 from public.ed_jogadores where room_code = p_code and uid = u) then
    update public.ed_jogadores set last_seen = now() where room_code = p_code and uid = u;
    return p_code;
  end if;
  if p_name = '' then raise exception 'nome em falta'; end if;
  if r.phase = 'jogo' then raise exception 'o jogo já começou; espera pelo fim da partida'; end if;
  select count(*) into cnt from public.ed_jogadores where room_code = p_code;
  if cnt >= 8 then raise exception 'sala cheia (máximo 8)'; end if;
  if exists (select 1 from public.ed_jogadores where room_code = p_code and lower(name) = lower(p_name)) then
    p_name := p_name || ' ' || (cnt + 1);
  end if;
  insert into public.ed_jogadores(room_code, uid, name, color) values (p_code, u, p_name, coalesce(p_color, cnt));
  update public.ed_salas set version = version + 1, updated_at = now() where code = p_code;
  return p_code;
end $$;

create or replace function public.ed_sair(p_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare u uuid := public.ed_uid(); r public.ed_salas; nh uuid;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found then return; end if;
  if r.phase = 'jogo' then raise exception 'não podes sair a meio do jogo'; end if;
  delete from public.ed_jogadores where room_code = p_code and uid = u;
  if r.host = u then
    select uid into nh from public.ed_jogadores where room_code = p_code order by joined_at limit 1;
    if nh is null then delete from public.ed_salas where code = p_code; return; end if;
    update public.ed_salas set host = nh where code = p_code;
  end if;
  update public.ed_salas set version = version + 1, updated_at = now() where code = p_code;
end $$;

create or replace function public.ed_estado(p_code text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code;
  if not found then raise exception 'sala não existe' using errcode = 'P0002'; end if;
  if not public.ed_is_member(p_code) then raise exception 'não estás nesta sala'; end if;
  return jsonb_build_object('code', r.code, 'host', r.host, 'phase', r.phase, 'version', r.version, 'state', r.state, 'me', me,
    'players', (select coalesce(jsonb_agg(jsonb_build_object('uid', uid, 'name', name, 'color', color, 'seat', seat, 'alive', alive, 'cards', cards)
                 order by seat nulls last, joined_at), '[]'::jsonb) from public.ed_jogadores where room_code = p_code),
    'hand', coalesce((select hands->(me::text) from public.ed_privado where room_code = p_code), '[]'::jsonb));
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
    -- baralho reduzido para 2 jogadores (partidas mais curtas)
    foreach b in array array['ataque','passeio','patinha','farejar'] loop d := d || public.ed_rep(b, 3); end loop;
    d := d || public.ed_rep('abanar', 2);
    foreach b in array array['r1','r2','r3','r4','r5'] loop d := d || public.ed_rep(b, 3); end loop;
    total := 3;
  else
    m := case when n >= 6 then 2 else 0 end;
    foreach b in array array['ataque','passeio','patinha','abanar'] loop d := d || public.ed_rep(b, 4 + m); end loop;
    d := d || public.ed_rep('farejar', 5 + m);
    foreach b in array array['r1','r2','r3','r4','r5'] loop d := d || public.ed_rep(b, 4 + m); end loop;
    total := case when n <= 3 then n + 2 when n <= 5 then 6 else n + 2 end;
  end if;
  d := public.ed_shuffle(d || public.ed_rep('osso', total - n));
  select jsonb_agg(to_jsonb(uid::text) order by random()) into ord from public.ed_jogadores where room_code = p_code;
  for i in 0..n - 1 loop
    u := ord->>i; h := '["osso"]'::jsonb;
    for k in 1..7 loop h := h || jsonb_build_array(d->0); d := d - 0; end loop;
    hs := hs || jsonb_build_object(u, h);
    update public.ed_jogadores set seat = i, alive = true where room_code = p_code and uid = u::uuid;
  end loop;
  d := public.ed_shuffle(d || public.ed_rep('bomba', n - 1));
  insert into public.ed_privado(room_code) values (p_code) on conflict (room_code) do nothing;
  update public.ed_salas set phase = 'jogo' where code = p_code;
  perform public.ed_save(p_code, jsonb_build_object('order', ord, 'turn', floor(random() * n)::int, 'turns', 1,
    'pending', null, 'winner', null, 'boom', null, 'last', null,
    'game', coalesce((r.state->>'game')::int, 0) + 1,
    'log', jsonb_build_array('O jogo começou! Boa sorte.')), d, hs, '[]'::jsonb);
end $$;

revoke execute on function public.ed_criar(text, int), public.ed_entrar(text, text, int), public.ed_sair(text), public.ed_estado(text), public.ed_comecar(text) from public, anon;
grant execute on function public.ed_criar(text, int), public.ed_entrar(text, text, int), public.ed_sair(text), public.ed_estado(text), public.ed_comecar(text) to authenticated;
