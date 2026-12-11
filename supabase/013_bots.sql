-- Bots: jogadores "a fingir" comandados pelo telemóvel do anfitrião.
alter table public.ed_jogadores add column if not exists is_bot boolean not null default false;

-- ed_estado passa a dizer quem é bot
do $$
declare d text;
begin
  d := pg_get_functiondef('public.ed_estado(text)'::regprocedure);
  if position('''bot'', is_bot' in d) = 0 then
    d := replace(d, '''cards'', cards)', '''cards'', cards, ''bot'', is_bot)');
    execute d;
  end if;
end $$;

-- o anfitrião junta um bot à sala (antes de começar)
create or replace function public.ed_add_bot(p_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.ed_salas; cnt int; nm text; cor int;
  nomes text[] := array['Rex', 'Bolinha', 'Pantufa', 'Farrusco', 'Kika', 'Tobias', 'Nina', 'Pipoca'];
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found then raise exception 'sala não existe'; end if;
  if r.host <> public.ed_uid() then raise exception 'só o anfitrião pode juntar bots'; end if;
  if r.phase = 'jogo' then raise exception 'espera pelo fim da partida'; end if;
  select count(*) into cnt from public.ed_jogadores where room_code = p_code;
  if cnt >= 8 then raise exception 'sala cheia (máximo 8)'; end if;
  select n into nm from unnest(nomes) n
    where not exists (select 1 from public.ed_jogadores j where j.room_code = p_code and lower(j.name) in (lower(n), lower('Bot ' || n)))
    limit 1;
  select c into cor from generate_series(0, 7) c
    where not exists (select 1 from public.ed_jogadores j where j.room_code = p_code and j.color = c)
    limit 1;
  insert into public.ed_jogadores(room_code, uid, name, color, is_bot)
    values (p_code, gen_random_uuid(), 'Bot ' || coalesce(nm, (cnt + 1)::text), coalesce(cor, cnt % 8), true);
  update public.ed_salas set version = version + 1, updated_at = now() where code = p_code;
end $$;

-- o anfitrião faz uma ação em nome de um bot (as regras são as mesmas de qualquer jogador)
create or replace function public.ed_bot(p_code text, p_bot uuid, p_fn text, p_args jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare host uuid := public.ed_uid(); r public.ed_salas; res jsonb := null;
  old_claims text := current_setting('request.jwt.claims', true); old_sub text := current_setting('request.jwt.claim.sub', true);
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code;
  if not found then raise exception 'sala não existe'; end if;
  if r.host <> host then raise exception 'só o anfitrião comanda os bots'; end if;
  if not exists (select 1 from public.ed_jogadores where room_code = p_code and uid = p_bot and is_bot) then
    raise exception 'esse jogador não é um bot desta sala';
  end if;
  perform set_config('request.jwt.claims', json_build_object('sub', p_bot, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', p_bot::text, true);
  begin
    if p_fn = 'estado' then res := public.ed_estado(p_code);
    elsif p_fn = 'tirar' then res := public.ed_tirar(p_code);
    elsif p_fn = 'jogar' then res := public.ed_jogar(p_code, p_args->'cards', nullif(p_args->>'alvo', '')::uuid);
    elsif p_fn = 'trio' then res := public.ed_trio(p_code, p_args->>'raca', (p_args->>'alvo')::uuid, p_args->>'pedido');
    elsif p_fn = 'ladrar' then perform public.ed_ladrar(p_code);
    elsif p_fn = 'passar' then perform public.ed_passar(p_code);
    elsif p_fn = 'desarmar' then perform public.ed_desarmar(p_code, (p_args->>'pos')::int);
    elsif p_fn = 'dar' then perform public.ed_dar(p_code, p_args->>'carta');
    elsif p_fn = 'escolher' then perform public.ed_escolher(p_code, p_args->>'carta');
    elsif p_fn = 'roubar' then perform public.ed_roubar(p_code, (p_args->>'pos')::int);
    elsif p_fn = 'sair' then perform public.ed_sair(p_code);
    else raise exception 'ação desconhecida';
    end if;
  exception when others then
    perform set_config('request.jwt.claims', coalesce(old_claims, ''), true);
    perform set_config('request.jwt.claim.sub', coalesce(old_sub, ''), true);
    raise;
  end;
  perform set_config('request.jwt.claims', coalesce(old_claims, ''), true);
  perform set_config('request.jwt.claim.sub', coalesce(old_sub, ''), true);
  return res;
end $$;

revoke execute on function public.ed_add_bot(text) from public, anon;
grant execute on function public.ed_add_bot(text) to authenticated;
revoke execute on function public.ed_bot(text, uuid, text, jsonb) from public, anon;
grant execute on function public.ed_bot(text, uuid, text, jsonb) to authenticated;

-- ao sair, o papel de anfitrião passa primeiro para uma pessoa (e não para um bot)
do $$
declare d text; f text;
begin
  foreach f in array array['public.ed_sair(text)', 'public.ed_desistir(text)'] loop
    d := pg_get_functiondef(f::regprocedure);
    if position('order by joined_at' in d) > 0 then
      d := replace(d, 'order by joined_at', 'order by is_bot, joined_at');
      execute d;
    end if;
  end loop;
end $$;

-- se só ficarem bots na sala, a sala é apagada
do $$
declare d text;
begin
  d := pg_get_functiondef('public.ed_sair(text)'::regprocedure);
  d := replace(d, 'where room_code = p_code order by is_bot, joined_at limit 1', 'where room_code = p_code and not is_bot order by joined_at limit 1');
  execute d;
  d := pg_get_functiondef('public.ed_desistir(text)'::regprocedure);
  d := replace(d, 'if not exists (select 1 from public.ed_jogadores where room_code = p_code) then', 'if not exists (select 1 from public.ed_jogadores where room_code = p_code and not is_bot) then');
  execute d;
end $$;
