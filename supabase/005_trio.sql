-- Exploding Dogs: trio de raças iguais (nomeias uma carta; se o alvo a tiver, dá-ta)

create or replace function public.ed_trio(p_code text, p_raca text, p_alvo uuid, p_pedido text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; pv public.ed_privado; s jsonb; cur uuid; h jsonb; th jsonb;
  res jsonb := '{}'; myname text; tname text;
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
  th := coalesce(pv.hands->(p_alvo::text), '[]'::jsonb);
  if th ? p_pedido then
    th := public.ed_rm(th, p_pedido); h := h || jsonb_build_array(p_pedido);
    pv.hands := jsonb_set(pv.hands, array[p_alvo::text], th);
    res := jsonb_build_object('recebeu', p_pedido);
    s := public.ed_addlog(s, myname || ' jogou um trio e pediu ' || public.ed_nome(p_pedido) || ' a ' || tname || '. Recebeu!');
  else
    res := jsonb_build_object('recebeu', null);
    s := public.ed_addlog(s, myname || ' jogou um trio e pediu ' || public.ed_nome(p_pedido) || ' a ' || tname || ', mas não tinha');
  end if;
  pv.hands := jsonb_set(pv.hands, array[me::text], h);
  s := s || jsonb_build_object('last', jsonb_build_object('card', p_raca, 'by', me, 'at', now(), 'n', 3));
  perform public.ed_save(p_code, s, pv.deck, pv.hands, pv.discard);
  return res;
end $$;

revoke execute on function public.ed_trio(text, text, uuid, text) from public, anon;
grant execute on function public.ed_trio(text, text, uuid, text) to authenticated;
