-- Dificuldade dos bots (fácil / normal / difícil) guardada nas opções da sala.
create or replace function public.ed_opcoes(p_code text, p_settings jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.ed_uid(); r public.ed_salas; t int; b text;
begin
  p_code := upper(btrim(p_code));
  select * into r from public.ed_salas where code = p_code for update;
  if not found then raise exception 'sala não existe'; end if;
  if r.host <> me then raise exception 'só o anfitrião muda as opções'; end if;
  if r.phase = 'jogo' then raise exception 'não podes mudar as opções a meio do jogo'; end if;
  t := coalesce((p_settings->>'tempo')::int, 0);
  if t not in (0, 30, 60) then t := 0; end if;
  b := coalesce(p_settings->>'bots', 'normal');
  if b not in ('facil', 'normal', 'dificil') then b := 'normal'; end if;
  update public.ed_salas set settings = jsonb_build_object(
      'especiais', coalesce((p_settings->>'especiais')::boolean, false),
      'tempo', t,
      'rapido', coalesce((p_settings->>'rapido')::boolean, false),
      'bots', b),
    version = version + 1, updated_at = now() where code = p_code;
end $$;
