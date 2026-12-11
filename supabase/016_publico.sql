-- Preparação para publicar:
--  * bots continuam a jogar se o anfitrião sair (o "condutor" passa para outro humano ligado)
--  * relatos de problemas, limite de salas por hora e filtro de nomes ofensivos

-- quem está ligado (fora da publicação realtime: o batimento não acorda os outros telemóveis)
create table if not exists public.ed_vivo (
  room_code text not null references public.ed_salas(code) on delete cascade,
  uid uuid not null,
  seen timestamptz not null default now(),
  primary key (room_code, uid)
);
alter table public.ed_vivo enable row level security;

-- quem corre os bots: o anfitrião se estiver ligado; senão o primeiro humano ligado na mesa
create or replace function public.ed_condutor(p_code text) returns uuid
language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select r.host from public.ed_salas r join public.ed_vivo v on v.room_code = r.code and v.uid = r.host
       where r.code = p_code and v.seen > now() - interval '25 seconds'),
    (select j.uid from public.ed_jogadores j join public.ed_vivo v on v.room_code = j.room_code and v.uid = j.uid
       where j.room_code = p_code and not j.is_bot and v.seen > now() - interval '25 seconds'
       order by j.seat nulls last, j.joined_at limit 1),
    (select host from public.ed_salas where code = p_code));
$$;

-- batimento: cada telemóvel diz que está ligado e fica a saber quem corre os bots
create or replace function public.ed_ping(p_code text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid();
begin
  p_code := upper(btrim(p_code));
  if not exists (select 1 from public.ed_jogadores where room_code = p_code and uid = me) then return null; end if;
  insert into public.ed_vivo(room_code, uid, seen) values (p_code, me, now())
    on conflict (room_code, uid) do update set seen = now();
  return public.ed_condutor(p_code);
end $$;

-- nomes: sem palavrões (também apanha l33t e acentos)
create or replace function public.ed_nome_ok(p_name text) returns boolean
language sql immutable set search_path = '' as $$
  select not (translate(lower(coalesce(p_name, '')), '01345@$!áàâãéêíóôõúç', 'oleasasiaaaaeeiooouc')
    ~ '\m(caralh\w*|fod[aeio]\w*|merd\w*|puta\w*|cona|pica|pila|broche\w*|paneleir\w*|maricas|cabrao|fdp|crl|pqp|porra|cu|rabeta|fuck\w*|shit|shits|shitty|bitch\w*|cunt|dick|nigg\w*|fag\w*|whore|slut|nazi\w*|hitler\w*)\M');
$$;

create or replace function public.ed_criar(p_name text, p_color integer) returns text
language plpgsql security definer set search_path = '' as $$
declare u uuid := public.ed_uid(); c text; alpha text := 'ABCDEFGHJKMNPQRSTUVWXYZ'; i int;
begin
  p_name := left(btrim(coalesce(p_name, '')), 20);
  if p_name = '' then raise exception 'nome em falta'; end if;
  if not public.ed_nome_ok(p_name) then raise exception 'escolhe outro nome'; end if;
  if (select count(*) from public.ed_salas where host = u and created_at > now() - interval '1 hour') >= 10 then
    raise exception 'criaste muitas salas seguidas; espera um pouco';
  end if;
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

create or replace function public.ed_entrar(p_code text, p_name text, p_color integer) returns text
language plpgsql security definer set search_path = '' as $$
declare u uuid := public.ed_uid(); r public.ed_salas; cnt int; cor int;
begin
  p_code := upper(btrim(p_code)); p_name := left(btrim(coalesce(p_name, '')), 20);
  select * into r from public.ed_salas where code = p_code for update;
  if not found then raise exception 'sala não existe' using errcode = 'P0002'; end if;
  if exists (select 1 from public.ed_jogadores where room_code = p_code and uid = u) then
    update public.ed_jogadores set last_seen = now() where room_code = p_code and uid = u;
    return p_code;
  end if;
  if p_name = '' then raise exception 'nome em falta'; end if;
  if not public.ed_nome_ok(p_name) then raise exception 'escolhe outro nome'; end if;
  if r.phase = 'jogo' then raise exception 'o jogo já começou; espera pelo fim da partida'; end if;
  select count(*) into cnt from public.ed_jogadores where room_code = p_code;
  if cnt >= 8 then raise exception 'sala cheia (máximo 8)'; end if;
  if exists (select 1 from public.ed_jogadores where room_code = p_code and lower(name) = lower(p_name)) then
    p_name := p_name || ' ' || (cnt + 1);
  end if;
  cor := coalesce(p_color, 0);
  if cor < 0 or cor > 9 or exists (select 1 from public.ed_jogadores where room_code = p_code and color = cor) then
    select c into cor from generate_series(0, 9) c
      where not exists (select 1 from public.ed_jogadores j where j.room_code = p_code and j.color = c) order by c limit 1;
  end if;
  insert into public.ed_jogadores(room_code, uid, name, color) values (p_code, u, p_name, coalesce(cor, cnt % 8));
  update public.ed_salas set version = version + 1, updated_at = now() where code = p_code;
  return p_code;
end $$;

-- bots: no jogo comanda o condutor; tirar um bot na sala de espera continua a ser só do anfitrião
create or replace function public.ed_bot(p_code text, p_bot uuid, p_fn text, p_args jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare caller uuid := public.ed_uid(); r public.ed_salas; res jsonb := null;
  old_claims text := current_setting('request.jwt.claims', true); old_sub text := current_setting('request.jwt.claim.sub', true);
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code;
  if not found then raise exception 'sala não existe'; end if;
  if p_fn = 'sair' and r.phase <> 'jogo' then
    if r.host <> caller then raise exception 'só o anfitrião tira bots'; end if;
  elsif caller is distinct from public.ed_condutor(p_code) then
    raise exception 'outro telemóvel está a comandar os bots';
  end if;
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

-- relatos de problemas (só se escrevem; leem-se no painel do Supabase)
create table if not exists public.ed_relatos (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  uid uuid,
  versao text,
  aparelho text,
  texto text not null,
  sala text,
  jogadas jsonb
);
alter table public.ed_relatos enable row level security;

create or replace function public.ed_reportar(p_texto text, p_versao text, p_aparelho text, p_sala text, p_jogadas jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare u uuid := public.ed_uid();
begin
  p_texto := left(btrim(coalesce(p_texto, '')), 2000);
  if length(p_texto) < 3 then raise exception 'escreve o que aconteceu'; end if;
  if (select count(*) from public.ed_relatos where uid = u and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'já enviaste vários relatos; obrigado! tenta mais tarde';
  end if;
  insert into public.ed_relatos(uid, versao, aparelho, texto, sala, jogadas)
  values (u, left(p_versao, 20), left(p_aparelho, 300), p_texto, left(p_sala, 8),
          case when jsonb_typeof(p_jogadas) = 'array' then (select jsonb_agg(left(x, 300)) from (select jsonb_array_elements_text(p_jogadas) x limit 30) s) end);
end $$;

grant execute on function public.ed_ping(text), public.ed_reportar(text, text, text, text, jsonb) to authenticated;
revoke execute on function public.ed_condutor(text) from public, anon;
