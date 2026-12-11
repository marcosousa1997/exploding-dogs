// Verificação antes de publicar: corre no GitHub a cada push (e localmente com `node tests/verificar.mjs`).
// 1) o service worker não está vazio e todos os ficheiros que guarda existem
// 2) o JavaScript do index.html não tem erros de sintaxe
// 3) o jogo abre num navegador, desenha o ecrã inicial, uma mesa de jogo e o quadro final sem erros
import { readFileSync, existsSync, writeFileSync, mkdtempSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { createServer } from 'node:http';
import { join, extname } from 'node:path';
import { tmpdir } from 'node:os';

const falhas = [];
const falha = m => { falhas.push(m); console.error('✗ ' + m); };
const ok = m => console.log('✓ ' + m);

// 1) service worker
const sw = readFileSync('sw.js', 'utf8');
const versaoSW = Number((sw.match(/ed-v(\d+)/) || [])[1] || 0);
if (sw.trim().length < 200 || !versaoSW) falha('sw.js está vazio ou sem versão');
else ok('sw.js com versão ' + versaoSW);
const lista = [...sw.matchAll(/'\.\/([^']+)'/g)].map(m => m[1]).filter(Boolean);
const faltam = lista.filter(f => !existsSync(f));
if (faltam.length) falha('o sw.js guarda ficheiros que não existem: ' + faltam.join(', '));
else ok(`${lista.length} ficheiros do sw.js existem`);

// versão do ecrã igual à do sw.js
const html = readFileSync('index.html', 'utf8');
const versaoApp = Number((html.match(/const VERSAO = (\d+)/) || [])[1] || 0);
if (versaoApp !== versaoSW) falha(`versão do jogo (${versaoApp}) diferente da do sw.js (${versaoSW})`);
else ok('versão do jogo igual à do sw.js');
if (!html.includes(`<span id="versao">${versaoApp}</span>`)) falha('o rodapé não mostra a versão ' + versaoApp);

// imagens referidas no código
const imgs = [...new Set([...html.matchAll(/img\/([a-z0-9]+)\.webp/g)].map(m => m[1]))];
const imgsFalta = imgs.filter(n => !existsSync(`img/${n}.webp`));
if (imgsFalta.length) falha('imagens em falta: ' + imgsFalta.join(', '));
else ok(`${imgs.length} imagens fixas existem`);

// 2) sintaxe
const dir = mkdtempSync(join(tmpdir(), 'ed-'));
const js = [...html.matchAll(/<script(?![^>]*src)[^>]*>([\s\S]*?)<\/script>/g)].map(m => m[1]).join('\n');
writeFileSync(join(dir, 'a.mjs'), js);
try { execFileSync(process.execPath, ['--check', join(dir, 'a.mjs')], { stdio: 'pipe' }); execFileSync(process.execPath, ['--check', 'sw.js'], { stdio: 'pipe' }); ok('JavaScript sem erros de sintaxe'); }
catch (e) { falha('erro de sintaxe: ' + String(e.stderr || e.message).slice(0, 400)); }

// 3) navegador
const TIPOS = { '.html': 'text/html', '.js': 'text/javascript', '.webp': 'image/webp', '.png': 'image/png', '.svg': 'image/svg+xml', '.webmanifest': 'application/manifest+json' };
const srv = createServer((q, r) => {
  let p = decodeURIComponent(new URL(q.url, 'http://x').pathname).slice(1) || 'index.html';
  if (!existsSync(p)) { r.writeHead(404); return r.end(); }
  r.writeHead(200, { 'content-type': TIPOS[extname(p)] || 'application/octet-stream' }); r.end(readFileSync(p));
}).listen(0);
const porta = srv.address().port;
const { chromium } = await import('playwright');
const b = await chromium.launch();
try {
  const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, serviceWorkers: 'block' });
  // o Supabase fica de fora: o teste não toca em dados reais
  await ctx.route('**/cdn.jsdelivr.net/**', r => r.fulfill({ contentType: 'text/javascript', body: 'window.supabase={createClient:()=>new Proxy({},{get:()=>()=>new Proxy({},{get:()=>()=>({})})})};' }));
  await ctx.route(u => !u.href.startsWith(`http://127.0.0.1:${porta}`) && !u.href.includes('jsdelivr'), r => r.abort());
  const pg = await ctx.newPage();
  const erros = [];
  pg.on('pageerror', e => erros.push(String(e)));
  pg.on('requestfailed', q => { if (q.url().startsWith(`http://127.0.0.1:${porta}`)) erros.push('falhou ' + q.url()); });
  pg.on('response', r => { if (r.url().startsWith(`http://127.0.0.1:${porta}`) && r.status() >= 400) erros.push(`${r.status()} ${r.url()}`); });
  await pg.goto(`http://127.0.0.1:${porta}/`);
  await pg.waitForTimeout(1200);
  if (!(await pg.isVisible('#bt-criar'))) falha('o ecrã inicial não aparece');
  else ok('ecrã inicial aparece');
  const r = await pg.evaluate(() => {
    me = 'A';
    const P = (u, n, seat, c, cards, alive = true, bot = false) => ({ uid: u, name: n, seat, color: c, cards, alive, bot });
    st = { code: 'TEST', host: 'A', phase: 'jogo', me: 'A', settings: {}, version: 1, now: new Date().toISOString(),
      players: [P('A', 'Ana', 0, 1, 5), P('B', 'Rui', 1, 3, 6), P('C', 'Bot Rex', 2, 5, 0, false, true)],
      state: { order: ['A', 'B', 'C'], turn: 0, turns: 2, deck_count: 18, log: ['Rui tirou uma carta'], discard_top: 'passeio', discard_count: 4 },
      hand: ['osso', 'ataque', 'passeio', 'farejar', 'nao', 'r1', 'r1'], discard: [] };
    renderGame(null); renderHand();
    const mesa = document.querySelectorAll('#seats .seat').length, mao = document.querySelectorAll('#hand .slot').length;
    st = JSON.parse(JSON.stringify(st)); st.phase = 'fim'; st.state.winner = 'A'; st.state.out = ['C', 'B'];
    st.players[1].alive = false; renderGame(null); renderEnd();
    return { mesa, mao };
  });
  await pg.waitForTimeout(1500);
  if (r.mesa !== 3 || r.mao !== 7) falha(`mesa/mão mal desenhadas (${r.mesa} lugares, ${r.mao} cartas)`);
  else ok('mesa, mão e quadro final desenhados');
  const quebradas = await pg.evaluate(() => [...document.images].filter(i => i.complete && i.naturalWidth === 0 && i.src).map(i => i.src));
  if (quebradas.length) falha('imagens partidas: ' + quebradas.join(', '));
  if (erros.length) falha('erros no navegador:\n  ' + erros.join('\n  '));
  else ok('sem erros no navegador');
} finally { await b.close(); srv.close(); }

if (falhas.length) { console.error(`\n${falhas.length} problema(s). Não publiques assim.`); process.exit(1); }
console.log('\nTudo certo.');
