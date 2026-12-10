-- O anfitrião pode avançar a vez de um jogador parado (só sem tempo por turno e após 20 s sem jogadas)
create or replace function public.ed_avancar(p_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.ed_salas; pv public.ed_privado; s jsonb; p jsonb; card text; cur uuid; base int;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found or r.phase <> 'jogo' then return; end if;
  if r.host <> public.ed_uid() then raise exception 'só o anfitrião pode avançar'; end if;
  if coalesce((r.settings->>'tempo')::int, 0) > 0 then raise exception 'esta sala já tem tempo por turno'; end if;
  s := r.state; p := s->'pending';
  if now() < (s->>'turn_at')::timestamptz + interval '20 seconds' then raise exception 'espera mais um pouco'; end if;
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

revoke execute on function public.ed_avancar(text) from public, anon;
grant execute on function public.ed_avancar(text) to authenticated;
