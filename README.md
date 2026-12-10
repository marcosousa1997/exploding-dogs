# Exploding Dogs

Jogo de cartas online para 2 a 8 jogadores, cada um no seu telemóvel. Baseado nas regras do Exploding Kittens, para jogar em casa com amigos.

- PWA estática (GitHub Pages) + Supabase (login anónimo, Realtime, funções RPC com prefixo `ed_`).
- O baralho e as mãos ficam só no servidor (`ed_privado`, sem acesso direto); cada telemóvel recebe o estado público e a sua mão via `ed_estado`.
- SQL das funções em `supabase/`.

Fase A (jogo base): salas, Bola Explosiva, Osso, Ataque, Passeio, Pedir Patinha, Abanar o Canil, Farejar e pares de raças. O Ladrar Não chega na Fase B.
