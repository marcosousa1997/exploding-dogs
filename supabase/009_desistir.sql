-- Sair a meio de uma partida: o jogador desiste (conta como eliminado) e sai da sala.
create or replace function public.ed_desistir(p_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; pv public.ed_privado; s jsonb; h jsonb;
  j public.ed_jogadores; cur uuid; p jsonb; alive_n int; w uuid; nh uuid;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found then return; end if;
  select * into j from public.ed_jogadores where room_code = p_code and uid = me;
  if not found then return; end if;
  if r.phase <> 'jogo' then
    perform public.ed_sair(p_code);
    return;
  end if;

  select * into pv from public.ed_privado where room_code = p_code for update;
  s := r.state;
  h := coalesce(pv.hands->(me::text), '[]'::jsonb);
  pv.discard := pv.discard || h;
  pv.hands := pv.hands - (me::text);
  s := s || jsonb_build_object('names', coalesce(s->'names', '{}'::jsonb) || jsonb_build_object(me::text, j.name));

  delete from public.ed_jogadores where room_code = p_code and uid = me;
  if not exists (select 1 from public.ed_jogadores where room_code = p_code) then
    delete from public.ed_privado where room_code = p_code;
    delete from public.ed_salas where code = p_code;
    return;
  end if;
  if r.host = me then
    select uid into nh from public.ed_jogadores where room_code = p_code order by joined_at limit 1;
    update public.ed_salas set host = nh where code = p_code;
  end if;

  if j.alive then
    s := s || jsonb_build_object('out', coalesce(s->'out', '[]'::jsonb) || jsonb_build_array(me::text));
    s := public.ed_addlog(s, j.name || ' saiu da partida');
    cur := (s->'order'->>((s->>'turn')::int))::uuid;
    p := s->'pending';
    if cur = me then
      s := s || jsonb_build_object('pending', null);
      s := public.ed_next(p_code, s);
    elsif coalesce(jsonb_typeof(p), 'null') <> 'null' and (
        (p->>'type' = 'patinha' and (p->>'to')::uuid = me) or
        (p->>'type' = 'roubar' and (p->>'alvo')::uuid = me) or
        (p->>'type' = 'nao' and p->'action'->>'alvo' = me::text)) then
      s := s || jsonb_build_object('pending', null);
      s := public.ed_addlog(s, 'A jogada contra ' || j.name || ' ficou sem efeito');
    end if;
    select count(*) into alive_n from public.ed_jogadores where room_code = p_code and alive;
    if alive_n <= 1 then
      select uid into w from public.ed_jogadores where room_code = p_code and alive limit 1;
      s := s || jsonb_build_object('winner', w, 'turns', 0, 'pending', null);
      s := public.ed_addlog(s, coalesce(public.ed_pname(p_code, w), '?') || ' ganhou!');
      update public.ed_salas set phase = 'fim' where code = p_code;
    end if;
  end if;
  perform public.ed_save(p_code, s, pv.deck, pv.hands, pv.discard);
end $$;

revoke execute on function public.ed_desistir(text) from public, anon;
grant execute on function public.ed_desistir(text) to authenticated;
