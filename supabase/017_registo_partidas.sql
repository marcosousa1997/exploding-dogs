-- Registo permanente das partidas (Exploding Puppies e Rabisco Avariado), aplicado no Supabase em 11/12/2026.
-- Tabela public.registo_partidas: jogo, sala, comecou, acabou, jogadores (nomes humanos), bots, vencedor.
-- Preenchida por triggers em ed_salas (fase 'jogo' / 'fim') e rb_rooms (sai de 'lobby' / 'end').
-- Ver a definição completa na migração "registo_partidas" do projeto.

-- 12/12/2026 (migração "registo_partidas_vencedor"): o trigger passa a correr também em mudanças de state,
-- porque o jogo muda a fase para 'fim' antes de gravar o vencedor; o vencedor é preenchido quando chega.
